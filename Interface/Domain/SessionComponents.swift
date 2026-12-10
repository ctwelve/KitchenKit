// Kitchen Memory
// Copyright © 2026 the Kitchen Memory contributors.
// SPDX-License-Identifier: MIT

import Foundation

/// One occurrence of a pinned component retained inside the Session, independent
/// of the current Recipe graph. A component used twice has two distinct groups.
public struct SessionComponentGroup: Codable, Equatable, Identifiable, Sendable {
  public typealias ID = StableIdentifier<SessionComponentGroup>

  public let id: ID
  public let parentID: ID?
  public let link: RecipeComponentLink
  public let title: String
  public let authorName: String?
  public let source: RecipeSource?
  public let authoredYield: RecipeYield?
  public let equipment: [EquipmentItem]
  /// The exact root-relative multiplier before applying the Session's working scale.
  public let relativeScale: RationalQuantity

  init(id: ID, parentID: ID?, component: ResolvedRecipeComponent, relativeScale: RationalQuantity) {
    self.id = id
    self.parentID = parentID
    link = component.link
    title = component.revision.title
    authorName = component.revision.authorName
    source = component.revision.source
    authoredYield = component.revision.recipeYield
    equipment = component.revision.equipment
    self.relativeScale = relativeScale
  }
}

public extension ExecutionSnapshot {
  /// Ordered component occurrences captured at Start, including groups without rows.
  var components: [SessionComponentGroup] { componentGroups ?? [] }

  /// Produces an authored ingredient's current display value from the exact
  /// Session multiplier and its occurrence multiplier. Non-numeric, fixed and
  /// manually reviewed quantities are never coerced or automatically converted.
  func scaledIngredient(
    _ ingredient: SessionIngredient, using rootScale: RecipeScale
  ) -> ScaledRecipeIngredient {
    guard let id = ingredient.componentID else { return ingredient.value.scaled(using: rootScale) }
    guard let relative = components.first(where: { $0.id == id })?.relativeScale,
          let multiplier = rootScale.multiplier.multiplied(by: relative),
          let scale = RecipeScale(baseYield: .init(numerator: 1), workingYield: multiplier)
    else { return .init(ingredient: ingredient.value, status: .unchangedArithmeticFailure) }
    return ingredient.value.scaled(using: scale)
  }
}

extension ExecutionSnapshot {
  /// Structural validation consumes only snapshot-owned evidence. In particular,
  /// an old component Recipe or its current revision need not still be present.
  var hasValidComponentGroups: Bool {
    var paths: [SessionComponentGroup.ID: [RecipeComponentLink.ID]] = [:]
    var occurrencePaths: Set<[RecipeComponentLink.ID]> = []
    for group in components {
      guard group.parentID.map({ paths[$0] != nil }) ?? true,
            paths[group.id] == nil,
            !group.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
            let normalized = group.relativeScale.normalized, normalized.numerator > 0,
            group.relativeScale == normalized
      else { return false }
      let path = (group.parentID.flatMap { paths[$0] } ?? []) + [group.link.id]
      guard occurrencePaths.insert(path).inserted else { return false }
      paths[group.id] = path
    }
    if let ratios = componentWorkingRatios {
      guard ratios == RecipeComponentWorkingRatio.ordered(ratios),
            Set(ratios.map(\.path)).count == ratios.count,
            ratios.allSatisfy({ occurrencePaths.contains($0.path) && $0.multiplier.numerator > 0
              && $0.multiplier.normalized == $0.multiplier })
      else { return false }
    }
    return ingredientSections.allSatisfy { section in
      (section.componentID.map { paths[$0] != nil } ?? true)
        && section.ingredients.allSatisfy { $0.componentID == section.componentID }
    } && instructionSections.allSatisfy { $0.componentID.map { paths[$0] != nil } ?? true }
  }
}
