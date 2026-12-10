// Kitchen Memory
// Copyright © 2026 the Kitchen Memory contributors.
// SPDX-License-Identifier: MIT

import KitchenKit
import Testing

@MainActor
struct PlannedCookReadContractTests {
  @Test func revisionChoicesRespectKitchenOwnershipAndRetainedDeletion() throws {
    let fixture = try PlannedCookSynchronizationTests.Fixture()
    let device = try fixture.device()
    #expect(try device.plans.recipeRevisions(for: fixture.revision.recipeID).map(\.id) == [fixture.revision.id])
    let foreign = PlannedCooks(kitchenID: .init(), recipeRepository: device.recipes, repository: device.repository)
    #expect(throws: PlannedCookError.recipeNotAvailable) {
      try foreign.recipeRevisions(for: fixture.revision.recipeID)
    }
    #expect(throws: PlannedCookError.recipeNotAvailable) {
      try device.plans.recipeRevisions(for: .init())
    }
    try device.recipes.delete(.init(kitchenID: fixture.kitchen.id, recipeID: fixture.revision.recipeID))
    #expect(try device.plans.recipeRevisions(for: fixture.revision.recipeID).map(\.id) == [fixture.revision.id])
  }

  @Test func exactOverflowAndUnquantifiedRequestsDoNotManufactureShoppingRemainders() throws {
    let fixture = try PlannedCookSynchronizationTests.Fixture()
    let device = try fixture.device()
    let created = try device.plans.create(id: .init(), selection: fixture.selection)
    let largeRequest = PlannedCookMeasure(quantity: .init(numerator: Int.max, denominator: 2))
    let partial = PlannedCookMeasure(quantity: .init(numerator: Int.max, denominator: 3))
    let onions = fixture.onions.id
    let oil = fixture.oil.id

    try device.plans.change(.readiness(onions, .needToBuy(.exact(largeRequest))), in: created.id)
    try device.plans.change(.purchase(onions, .partial(partial)), in: created.id)
    let plan = try device.plans.change(.readiness(oil, .needToBuy(.requirement)), in: created.id)
    #expect(plan.shopping.first(where: { $0.id == onions })?.outstanding == .exact(largeRequest))
    #expect(plan.shopping.first(where: { $0.id == oil })?.outstanding == .ingredientRequirement)
  }

  @Test func decreasingYieldShowsOnlyTheExactCompatibleDecrease() throws {
    let fixture = try PlannedCookSynchronizationTests.Fixture()
    let device = try fixture.device()
    let plan = try device.plans.create(id: .init(), selection: fixture.selection)
    try device.plans.change(.readiness(fixture.onions.id, .needToBuy(.requirement)), in: plan.id)
    let next = PlannedCookSelection(recipeID: fixture.revision.recipeID, revisionID: fixture.revision.id,
      yield: .scaled(base: .init(numerator: 2), desired: .init(numerator: 1)))
    let updated = try device.plans.updateRequirements(next, in: plan.id)
    #expect(updated.ingredients.first?.requirementDifference == .decreased(.init(quantity: .init(numerator: 2))))
  }
}
