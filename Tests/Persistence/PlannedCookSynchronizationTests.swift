// Kitchen Memory
// Copyright © 2026 the Kitchen Memory contributors.
// SPDX-License-Identifier: MIT

import Foundation
import KitchenKit
import Testing

@MainActor
struct PlannedCookSynchronizationTests {
  @Test func readinessWaitsForDependenciesAndConcurrentChoicesRemainPerIngredient() throws {
    let fixture = try Fixture()
    let origin = try fixture.device()
    let peer = try fixture.device()
    let fresh = try fixture.device()
    let planID = PlannedCook.ID()
    let root = PlannedCookOperation.ID()
    let onionChoice = PlannedCookOperation.ID()
    let oilChoice = PlannedCookOperation.ID()
    _ = try origin.plans.create(id: planID, selection: fixture.selection, operationID: root)
    try origin.sync(planID, to: peer, ids: [root])
    _ = try origin.plans.change(.readiness(fixture.onions.id, .haveIt), in: planID, operationID: onionChoice)
    _ = try origin.plans.change(.readiness(fixture.oil.id, .haveIt), in: planID, operationID: oilChoice)
    _ = try peer.plans.change(.readiness(fixture.onions.id, .skip), in: planID)

    try origin.sync(planID, to: fresh, ids: [oilChoice])
    #expect(try fresh.plans.read(id: planID) == .unavailable(planID))
    try origin.sync(planID, to: fresh, ids: [root])
    #expect(try fresh.plans.plan(id: planID)?.hasPendingEvidence == true)
    #expect(try fresh.plans.plan(id: planID)?.ingredients.last?.decision == .unchecked)
    try origin.sync(planID, to: fresh, ids: [onionChoice, oilChoice, root])
    try peer.sync(planID, to: fresh)
    let conflict = try #require(try fresh.plans.plan(id: planID))
    #expect(conflict.hasPendingEvidence == false)
    #expect(conflict.ingredients.first?.decision == nil)
    #expect(conflict.ingredients.first?.choices.count == 2)
    #expect(conflict.ingredients.last?.decision == .haveIt)

    let resolved = try fresh.plans.change(.readiness(fixture.onions.id, .skip), in: planID)
    #expect(resolved.ingredients.first?.decision == .skip)
    #expect(resolved.ingredients.last?.decision == .haveIt)
  }

  @Test func overlapRequiresExplicitReviewButSequentialPurchasesAccumulate() throws {
    let fixture = try Fixture()
    let origin = try fixture.device()
    let peer = try fixture.device()
    let id = PlannedCook.ID()
    _ = try origin.plans.create(id: id, selection: fixture.selection)
    _ = try origin.plans.change(.readiness(fixture.onions.id, .needToBuy(.requirement)), in: id)
    try origin.sync(id, to: peer)
    let left = PlannedCookOperation.ID()
    let right = PlannedCookOperation.ID()
    let partial = PlannedCookChange.purchase(fixture.onions.id, .partial(.init(quantity: .init(numerator: 1))))
    _ = try origin.plans.change(partial, in: id, operationID: left)
    _ = try peer.plans.change(partial, in: id, operationID: right)
    try peer.sync(id, to: origin)
    let overlap = try #require(try origin.plans.plan(id: id))
    #expect(overlap.purchases.map(\.hasOverlap) == [true, true])
    #expect(overlap.shopping.first?.outstanding == .exact(.init(quantity: .init(numerator: 4))))
    #expect(overlap.shopping.first?.purchasesNeedReview == true)
    let reviewed = try origin.plans.change(.acceptOverlappingPurchases(fixture.onions.id, [left, right]), in: id)
    #expect(reviewed.shopping.first?.outstanding == .exact(.init(quantity: .init(numerator: 2))))
    let later = try origin.plans.change(partial, in: id)
    #expect(later.shopping.first?.outstanding == .exact(.init(quantity: .init(numerator: 1))))
    let bought = try origin.plans.change(.purchase(fixture.onions.id, .bought), in: id)
    #expect(bought.shopping.isEmpty)
  }

  @Test func ordinaryRecipeSaveRetainsPlansIngredientChoicesAndPurchaseProvenance() throws {
    let fixture = try Fixture()
    let device = try fixture.device()
    let id = PlannedCook.ID()
    _ = try device.plans.create(id: id, selection: fixture.selection)
    _ = try device.plans.change(.readiness(fixture.onions.id, .needToBuy(.requirement)), in: id)
    _ = try device.plans.change(.purchase(fixture.onions.id, .partial(.init(quantity: .init(numerator: 1)))), in: id)
    var draft = RecipeDraft(revision: fixture.revision)
    draft.title = "New Soup Title"
    let saved = try RecipeEditor(repository: device.recipes).revise(recipeID: fixture.revision.recipeID, from: draft)
    let updated = try device.plans.updateRequirements(
      .init(recipeID: saved.id, revisionID: saved.revision.id), in: id
    )

    #expect(updated.requirements.recipeTitle == "New Soup Title")
    #expect(updated.ingredients.first?.id == fixture.onions.id)
    #expect(updated.ingredients.first?.decision == .needToBuy(.requirement))
    #expect(updated.shopping.first?.outstanding == .exact(.init(quantity: .init(numerator: 3))))
    #expect(updated.purchases.first?.ingredient.id == fixture.onions.id)
  }

  @Test func rescalingAndRevisionUpdateKeepEvidenceWithoutApplyingStaleChoices() throws {
    let fixture = try Fixture()
    let device = try fixture.device()
    let id = PlannedCook.ID()
    _ = try device.plans.create(id: id, selection: fixture.selection)
    _ = try device.plans.change(.readiness(fixture.onions.id, .needToBuy(.requirement)), in: id)
    _ = try device.plans.change(.readiness(fixture.oil.id, .needToBuy(.wording("one small bottle"))), in: id)
    _ = try device.plans.change(.purchase(fixture.onions.id, .partial(.init(quantity: .init(numerator: 1)))), in: id)

    let scale = PlannedCookYield.scaled(base: .init(numerator: 2), desired: .init(numerator: 4))
    let rescaled = try device.plans.updateRequirements(
      .init(recipeID: fixture.revision.recipeID, revisionID: fixture.revision.id, yield: scale), in: id
    )
    #expect(rescaled.ingredients.first?.decision == .unchecked)
    #expect(rescaled.ingredients.first?.requirementDifference == .increased(.init(quantity: .init(numerator: 4))))
    #expect(rescaled.ingredients.last?.decision == .needToBuy(.wording("one small bottle")))
    let reviewed = try device.plans.change(.readiness(fixture.onions.id, .needToBuy(.requirement)), in: id)
    #expect(reviewed.shopping.first?.outstanding == .exact(.init(quantity: .init(numerator: 7))))

    let garlic = RecipeIngredient(originalText: "1 clove garlic")
    let new = RecipeRevision(
      recipeID: fixture.revision.recipeID, revisionNumber: 2, title: "Soup",
      recipeYield: fixture.revision.recipeYield,
      ingredientSections: [.init(ingredients: [garlic, fixture.oil])]
    )
    try device.recipes.save(
      recipe: Recipe(id: new.recipeID, kitchenID: fixture.kitchen.id, currentRevisionID: new.id), revision: new
    )
    #expect(try device.plans.plan(id: id)?.requirements.selection.revisionID == fixture.revision.id)
    let updated = try device.plans.updateRequirements(
      .init(recipeID: new.recipeID, revisionID: new.id, yield: scale), in: id
    )
    #expect(updated.purchases.first?.ingredient.id == fixture.onions.id)
    #expect(updated.ingredients.first?.decision == .unchecked)
    #expect(updated.ingredients.last?.isRemoved == true)
    #expect(updated.shopping.map(\.outstanding) == [.wording("one small bottle")])
    let canceled = try device.plans.change(.cancel, in: id)
    #expect(canceled.shopping.isEmpty)
    #expect(canceled.purchases.count == 1)
    #expect(canceled.deletionNeedsConfirmation)
    let deleted = try device.plans.change(.delete, in: id)
    #expect(deleted.isDeleted)
    let restored = try device.plans.change(.restore, in: id)
    #expect(restored.isCanceled && !restored.isDeleted)
    #expect(restored.purchases.count == 1)
  }
}

extension PlannedCookSynchronizationTests {
  struct Fixture {
    let kitchen = Kitchen(name: "Test kitchen")
    let onions = RecipeIngredient(
      originalText: "4 onions", quantity: .init(kind: .exact, lowerBound: .init(numerator: 4)),
      ingredientText: "onions"
    )
    let oil = RecipeIngredient(originalText: "oil", scalingBehavior: .fixed)
    let revision: RecipeRevision
    var selection: PlannedCookSelection { .init(recipeID: revision.recipeID, revisionID: revision.id) }

    init() throws {
      revision = RecipeRevision(
        recipeID: .init(), revisionNumber: 1, title: "Soup",
        recipeYield: .init(quantity: .init(kind: .exact, lowerBound: .init(numerator: 2)), originalText: "2 plates"),
        ingredientSections: [.init(ingredients: [onions, oil])]
      )
    }

    @MainActor func device() throws -> Device {
      let container = try KitchenMemorySchema.makeContainer(inMemory: true)
      let recipes = CoreDataRecipeRepository(modelContainer: container)
      let repository = CoreDataPlannedCookRepository(modelContainer: container)
      try recipes.save(kitchen)
      try recipes.save(recipe: Recipe(id: revision.recipeID, kitchenID: kitchen.id, currentRevisionID: revision.id),
                       revision: revision)
      let plans = PlannedCooks(kitchenID: kitchen.id, recipeRepository: recipes, repository: repository)
      return Device(kitchenID: kitchen.id, plans: plans, repository: repository, recipes: recipes,
                    sessions: CoreDataCookingSessionRepository(modelContainer: container))
    }
  }

  struct Device {
    let kitchenID: Kitchen.ID
    let plans: PlannedCooks
    let repository: CoreDataPlannedCookRepository
    let recipes: CoreDataRecipeRepository
    let sessions: CoreDataCookingSessionRepository

    @MainActor func sync(_ id: PlannedCook.ID, to target: Device, ids: [PlannedCookOperation.ID]? = nil) throws {
      let operations = try repository.operations(for: id, in: kitchenID)
      if let ids {
        for identifier in ids {
          try target.repository.append(try #require(operations.first(where: { $0.id == identifier })), in: kitchenID)
        }
      } else {
        for operation in operations.reversed() { try target.repository.append(operation, in: kitchenID) }
      }
    }
  }
}
