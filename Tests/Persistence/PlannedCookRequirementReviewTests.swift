// Kitchen Memory
// Copyright © 2026 the Kitchen Memory contributors.
// SPDX-License-Identifier: MIT

import KitchenKit
import Testing

@MainActor
struct PlannedCookRequirementReviewTests {
  @Test func repinningShowsChangedAndRemovedRequirementsEvenBeforeReadinessReview() throws {
    let fixture = try PlannedCookSynchronizationTests.Fixture()
    let device = try fixture.device()
    let plan = try device.plans.create(id: .init(), selection: fixture.selection)
    #expect(plan.ingredients.allSatisfy { $0.decision == .unchecked && $0.choices.isEmpty })

    var draft = RecipeDraft(revision: fixture.revision)
    draft.ingredientSections[0].ingredients.removeAll { $0.id == fixture.oil.id }
    let revised = try RecipeEditor(repository: device.recipes).revise(recipeID: fixture.revision.recipeID, from: draft)
    let selection = PlannedCookSelection(recipeID: revised.id, revisionID: revised.revision.id,
      yield: .scaled(base: .init(numerator: 2), desired: .init(numerator: 4)))
    let updated = try device.plans.updateRequirements(selection, in: plan.id)

    let onions = try #require(updated.ingredients.first { $0.id == fixture.onions.id })
    #expect(onions.ingredient.quantity?.lowerBound == .init(numerator: 8))
    #expect(onions.previousRequirements.map(\.originalText) == ["4 onions"])
    #expect(onions.requirementDifference == .increased(.init(quantity: .init(numerator: 4))))
    #expect(onions.decision == .unchecked && onions.previousChoices.isEmpty)
    let oil = try #require(updated.ingredients.first { $0.id == fixture.oil.id })
    #expect(oil.isRemoved && oil.ingredient.originalText == "oil")
    #expect(oil.previousChoices.isEmpty && updated.shopping.isEmpty)
  }
}
