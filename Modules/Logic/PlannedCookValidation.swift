// Kitchen Memory
// Copyright © 2026 the Kitchen Memory contributors.
// SPDX-License-Identifier: MIT

extension PlannedCooks {
  func pin(_ selection: PlannedCookSelection) throws -> PlannedCookRequirements {
    let revision = try revision(for: selection)
    let ingredients = revision.ingredientSections.flatMap(\.ingredients)
    guard Set(ingredients.map(\.id)).count == ingredients.count else {
      throw PlannedCookError.invalidRetainedEvidence
    }
    let scale = selection.scale
    if case .scaled = selection.yield {
      guard let scale, revision.recipeYield?.scalingBases.contains(where: { $0.quantity == scale.baseYield }) == true
      else { throw PlannedCookError.invalidYield }
    }
    return PlannedCookRequirements(
      selection: selection, recipeTitle: revision.title, authoredYield: revision.recipeYield,
      ingredients: ingredients.map { row in scale.map { row.scaled(using: $0).ingredient } ?? row }
    )
  }

  func revision(for selection: PlannedCookSelection) throws -> RecipeRevision {
    let authority = try recipeRepository.recipeAuthority(id: selection.recipeID)
    switch authority {
    case let .available(recipe), let .deleted(recipe):
      guard recipe.recipe.kitchenID == kitchenID,
            let source = recipe.revisions.first(where: { $0.revision.id == selection.revisionID }) else {
        throw PlannedCookError.recipeNotAvailable
      }
      return source.revision
    default:
      throw PlannedCookError.recipeNotAvailable
    }
  }

  func value(
    for change: PlannedCookChange, plan: PlannedCook, projection: PlannedCookProjection
  ) throws -> PlannedCookOperation.Value {
    switch change {
    case let .chooseAlternative(groupID, option):
      return try alternativeValue(groupID, option: option, plan: plan)
    case let .readiness(ingredientID, choice):
      return .readiness(try currentRow(ingredientID, in: plan).ingredient, choice)
    case let .purchase(ingredientID, purchase):
      return try purchaseValue(purchase, ingredientID: ingredientID, plan: plan)
    case let .correctPurchase(purchaseID, replacement):
      return try correctionValue(for: purchaseID, replacement: replacement, plan: plan)
    case let .acceptOverlappingPurchases(ingredientID, ids):
      return try overlapValue(for: ingredientID, ids: ids, plan: plan)
    case let .date(day):
      return .date(day)
    case .cancel:
      return try cancellationValue(for: plan)
    case .delete:
      return .delete
    case .restore:
      return try restorationValue(for: projection)
    }
  }

  private func alternativeValue(
    _ groupID: IngredientAlternative.ID, option: RecipeIngredient.ID?, plan: PlannedCook
  ) throws -> PlannedCookOperation.Value {
    guard !plan.isCanceled else { throw PlannedCookError.planCanceled }
    guard plan.competingRequirements.isEmpty else { throw PlannedCookError.competingRequirements }
    guard let group = plan.alternatives.first(where: { $0.id == groupID }),
          option == nil || group.options.contains(where: { $0.id == option }),
          group.hasCompetingChoices || group.selectedOptionID != option else { throw PlannedCookError.invalidChange }
    return .chooseAlternative(groupID, option)
  }

  private func purchaseValue(
    _ purchase: PlannedCookPurchaseKind, ingredientID: RecipeIngredient.ID, plan: PlannedCook
  ) throws -> PlannedCookOperation.Value {
    let row = try currentRow(ingredientID, in: plan)
    guard let decision = row.decision else { throw PlannedCookError.competingReadiness }
    guard case let .needToBuy(request) = decision else { throw PlannedCookError.invalidChange }
    return .purchase(row.ingredient, request, purchase)
  }

  private func correctionValue(
    for purchaseID: PlannedCookOperation.ID, replacement: PlannedCookPurchaseKind?, plan: PlannedCook
  ) throws -> PlannedCookOperation.Value {
    guard plan.purchases.contains(where: { $0.id == purchaseID }) else {
      throw PlannedCookError.purchaseNotFound
    }
    return .correctPurchase(purchaseID, replacement)
  }

  private func overlapValue(
    for ingredientID: RecipeIngredient.ID, ids: Set<PlannedCookOperation.ID>, plan: PlannedCook
  ) throws -> PlannedCookOperation.Value {
    guard let overlaps = plan.purchaseOverlaps.first(where: { $0.id == ingredientID })?.purchaseIDs,
          ids == overlaps else { throw PlannedCookError.invalidChange }
    return .acceptOverlappingPurchases(ingredientID, overlaps.sorted(by: planOperationPrecedes))
  }

  private func cancellationValue(for plan: PlannedCook) throws -> PlannedCookOperation.Value {
    guard !plan.isCanceled else { throw PlannedCookError.planCanceled }
    return .cancel
  }

  private func restorationValue(for projection: PlannedCookProjection) throws -> PlannedCookOperation.Value {
    let deletions = projection.activeDeletionIDs
    guard !deletions.isEmpty else { throw PlannedCookError.invalidChange }
    return .restore(deletions.sorted(by: planOperationPrecedes))
  }

  private func currentRow(_ id: RecipeIngredient.ID, in plan: PlannedCook) throws -> PlannedCookIngredient {
    guard !plan.isCanceled else { throw PlannedCookError.planCanceled }
    guard plan.competingRequirements.isEmpty else { throw PlannedCookError.competingRequirements }
    guard let row = plan.ingredients.first(where: { $0.id == id && $0.participatesInRequirements }) else {
      throw PlannedCookError.invalidChange
    }
    return row
  }
}
