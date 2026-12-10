// Kitchen Memory
// Copyright © 2026 the Kitchen Memory contributors.
// SPDX-License-Identifier: MIT

import Foundation
import KitchenEvidence

struct CookingSessionSnapshotFactory {
  let encoding: any CookingSessionEncoding

  /// One admission boundary for both ordinary Start and atomic Planned Cook handoff.
  @MainActor
  func admitRoot(
    for intention: StartCookingSessionIntention,
    kitchenID: Kitchen.ID,
    revision: RecipeRevision,
    repository: any RecipeRepository
  ) throws -> CookingSessionRootEvidence {
    let choices = intention.componentWorkingRatios ?? []
    guard choices.count <= RecipeComponentResolver.maximumOccurrences
    else { throw CookingSessionLogicError.invalidIntention }
    var ratios: [[RecipeComponentLink.ID]: RationalQuantity] = [:]
    for value in choices {
      guard !value.path.isEmpty, value.path.count <= RecipeComponentResolver.maximumDepth,
            value.multiplier.normalized == value.multiplier,
            value.multiplier.numerator > 0, ratios.updateValue(value.multiplier, forKey: value.path) == nil
      else { throw CookingSessionLogicError.invalidIntention }
    }
    let result = RecipeComponentResolver(kitchenID: kitchenID, repository: repository)
      .resolve(revision, workingRatios: ratios)
    let unresolved = result.issues.compactMap { issue -> [RecipeComponentLink.ID]? in
      if case let .workingScaleRequired(path) = issue { return path }
      return nil
    }
    guard unresolved.count == result.issues.count else { throw RecipeComponentError.invalidGraph(result.issues) }
    guard Set(ratios.keys).isSubset(of: Set(result.occurrences.map(\.path))) else {
      throw CookingSessionLogicError.invalidIntention
    }
    let multiplier = intention.workingScale?.multiplier ?? .init(numerator: 1)
    let requests = result.occurrences.enumerated().compactMap { number, component -> RecipeComponentScaleRequest? in
      let canScale = component.ratio?.multiplied(by: multiplier) != nil
      guard unresolved.contains(component.path) || (unresolved.isEmpty && !canScale) else { return nil }
      return RecipeComponentScaleRequest(component: component, number: number + 1)
    }
    if !requests.isEmpty { throw RecipeComponentError.workingScalesRequired(requests) }
    guard result.issues.isEmpty else { throw RecipeComponentError.invalidGraph(result.issues) }
    return try root(for: intention, kitchenID: kitchenID, revision: revision, components: result.occurrences)
  }

  func root(
    for intention: StartCookingSessionIntention,
    kitchenID: Kitchen.ID,
    revision: RecipeRevision,
    components: [ResolvedRecipeComponent] = []
  ) throws -> CookingSessionRootEvidence {
    guard !intention.sessionID.rawValue.isZero,
          !kitchenID.rawValue.isZero,
          !intention.recipeID.rawValue.isZero,
          !intention.recipeRevisionID.rawValue.isZero,
          intention.startedAt != .distantPast,
          !revision.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
          scaleIsValid(intention.workingScale, for: revision)
    else { throw CookingSessionLogicError.insufficientSnapshot }

    let expansion = try CookingSessionComponentExpansion(sessionID: intention.sessionID, components: components)
    var snapshot = ExecutionSnapshot(
      title: revision.title,
      summary: revision.summary,
      contentLanguage: revision.contentLanguage,
      authorName: revision.authorName,
      source: revision.source,
      baseYield: revision.recipeYield,
      prepDuration: revision.prepDuration,
      cookDuration: revision.cookDuration,
      totalDuration: revision.totalDuration,
      equipment: revision.equipment,
      ingredientSections: try expansion.ingredients(of: revision),
      instructionSections: try expansion.instructions(of: revision),
      media: media(revision, sessionID: intention.sessionID),
      components: expansion.groups
    )
    snapshot.componentWorkingRatios = intention.componentWorkingRatios
    guard IngredientAlternativeOptions.accepts(intention.alternativeSelections, for: snapshot.ingredientAlternatives)
    else { throw CookingSessionLogicError.insufficientSnapshot }
    snapshot.initialWorkingScale = workingScale(
      snapshot: snapshot, scale: intention.workingScale, alternativeSelections: intention.alternativeSelections
    )
    let encoded: EncodedSessionValue
    do {
      encoded = try encoding.snapshot(snapshot)
    } catch {
      throw CookingSessionLogicError.encodingFailed
    }
    return CookingSessionRootEvidence(
      id: intention.sessionID,
      kitchenID: kitchenID,
      recipeID: intention.recipeID,
      recipeRevisionID: intention.recipeRevisionID,
      startedAt: intention.startedAt,
      snapshotFormatVersion: encoded.formatVersion,
      snapshotData: encoded.data,
      snapshotDigest: encoded.digest
    )
  }

  private func media(
    _ revision: RecipeRevision,
    sessionID: CookingSession.ID
  ) -> [SessionMediaReference] {
    revision.media.map { item in
      SessionMediaReference(
        id: .init(rawValue: derivedID(
          namespace: sessionID.rawValue,
          kind: "media",
          source: item.id.rawValue
        )),
        sourceMediaID: item.id,
        role: item.role,
        accessibilityDescription: item.accessibilityLabel
      )
    }
  }

  private func workingScale(
    snapshot: ExecutionSnapshot, scale: RecipeScale?,
    alternativeSelections: [IngredientAlternativeSelection]?
  ) -> SessionWorkingScale {
    // Unit scaling always succeeds and doesn't invent an absent authored yield.
    let working = scale ?? .identity
    var yield = snapshot.baseYield
    if let scale {
      yield?.quantity = QuantityExpression(kind: .exact, lowerBound: scale.workingYield)
    }
    let quantities = snapshot.ingredientSections.flatMap(\.ingredients).compactMap { ingredient
      -> SessionIngredientQuantity? in
      let selected: RecipeIngredient
      if scale != nil || ingredient.componentID != nil {
        selected = snapshot.scaledIngredient(ingredient, using: working).ingredient
      } else {
        selected = ingredient.value
      }
      return selected.quantity.map { .init(ingredientID: ingredient.id, quantity: $0) }
    }
    return SessionWorkingScale(
      workingYield: yield, exactScale: working.multiplier, quantities: quantities,
      alternativeSelections: alternativeSelections
    )
  }

  private func scaleIsValid(_ scale: RecipeScale?, for revision: RecipeRevision) -> Bool {
    guard let scale else { return true }
    return revision.recipeYield?.scalingBases.contains {
      $0.quantity == scale.baseYield
    } == true
  }
}

private extension UUID {
  var isZero: Bool {
    self == UUID(uuid: (0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0))
  }
}
