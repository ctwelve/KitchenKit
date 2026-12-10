// Kitchen Memory
// Copyright © 2026 the Kitchen Memory contributors.
// SPDX-License-Identifier: MIT

import Foundation
import KitchenKit
import CoreData
import Testing
import UndoKit

@MainActor
struct PlannedCookScopeCoverageTests {
  @Test func planValidationRefusesUnknownRowsAndUnavailableOrInvalidSourceSelections() throws {
    let fixture = try PlannedCookSynchronizationTests.Fixture()
    let device = try fixture.device()
    let plan = try device.plans.create(id: .init(), selection: fixture.selection)
    let oil = fixture.oil.id
    #expect(throws: PlannedCookError.invalidChange) {
      try device.plans.change(.readiness(.init(), .skip), in: plan.id)
    }
    #expect(throws: PlannedCookError.purchaseNotFound) {
      try device.plans.change(.correctPurchase(.init(), replacement: nil), in: plan.id)
    }
    let invalid = PlannedCookMeasure(quantity: .init(numerator: -1))
    #expect(throws: PlannedCookError.invalidChange) {
      try device.plans.change(.readiness(oil, .needToBuy(.exact(invalid))), in: plan.id)
    }
    let missingVersion = PlannedCookSelection(recipeID: fixture.revision.recipeID, revisionID: .init())
    #expect(throws: PlannedCookError.recipeNotAvailable) {
      try device.plans.updateRequirements(missingVersion, in: plan.id)
    }
    let missingRecipe = PlannedCookSelection(recipeID: .init(), revisionID: .init())
    #expect(throws: PlannedCookError.recipeNotAvailable) {
      try device.plans.create(id: .init(), selection: missingRecipe)
    }
    let invalidBase = PlannedCookSelection(recipeID: fixture.revision.recipeID, revisionID: fixture.revision.id,
      yield: .scaled(base: .init(numerator: 8), desired: .init(numerator: 2)))
    #expect(throws: PlannedCookError.invalidYield) {
      try device.plans.updateRequirements(invalidBase, in: plan.id)
    }
  }

  @Test func aTitleOnlySaveCarriesCustomRequirementButAnExplicitChangeRequiresReview() throws {
    let fixture = try PlannedCookSynchronizationTests.Fixture()
    let device = try fixture.device()
    var draft = RecipeDraft(revision: fixture.revision)
    draft.ingredientSections[0].ingredients[0].presentationMode = .custom
    draft.ingredientSections[0].ingredients[0].customDisplayText = "Onions for your guests"
    let editor = RecipeEditor(repository: device.recipes)
    let saved = try editor.revise(recipeID: fixture.revision.recipeID, from: draft)
    let selection = PlannedCookSelection(recipeID: saved.id, revisionID: saved.revision.id)
    let plan = try device.plans.create(id: .init(), selection: selection)
    try device.plans.change(.readiness(fixture.onions.id, .haveIt), in: plan.id)
    draft.title = "Soup for tomorrow"
    let retitled = try editor.revise(recipeID: fixture.revision.recipeID, from: draft)
    let retained = try device.plans.updateRequirements(
      .init(recipeID: retitled.id, revisionID: retitled.revision.id), in: plan.id
    )
    #expect(retained.ingredients.first?.decision == .haveIt)
    draft.ingredientSections[0].ingredients[0].customDisplayText = "Smaller onions for your guests"
    let revised = try editor.revise(recipeID: fixture.revision.recipeID, from: draft)
    let changed = try device.plans.updateRequirements(
      .init(recipeID: revised.id, revisionID: revised.revision.id), in: plan.id
    )
    #expect(changed.ingredients.first?.decision == .unchecked)
    #expect(changed.ingredients.first?.requirementDifference == nil)
  }

  @Test func successfulPlanHistoryPublishesReceiptsButNoOpsAndUnknownPlansDoNot() async throws {
    let fixture = try HistoryFixture(draft: RecipeDraft(title: "Soup", ingredientLines: ["oil"]))
    defer { fixture.removeFiles() }
    let service = PlannedCooks(kitchenID: fixture.kitchenID, recipeRepository: fixture.recipes,
                               repository: CoreDataPlannedCookRepository(modelContainer: fixture.container))
    let recipe = try #require(try fixture.recipes.recipe(id: fixture.recipeID))
    let selection = PlannedCookSelection(recipeID: recipe.id, revisionID: recipe.revision.id)
    let history = RecipeOrganizationHistory(repository: fixture.repository, plannedCooks: service)
    try await history.open(scope: fixture.scope, historyURL: fixture.historyURL)
    #expect(history.latestPlanningReceiptID == nil)
    let id = PlannedCook.ID()
    _ = try await history.plan(.create(id, selection, nil))
    let receipt = try #require(history.latestPlanningReceiptID)
    #expect(try await history.plan(.requirements(id, selection)) == .rejected)
    #expect(try await history.plan(.change(id, .date(nil))) == .rejected)
    #expect(try await history.plan(.change(.init(), .cancel)) == .rejected)
    #expect(history.latestPlanningReceiptID == receipt)
    await history.close()

    let wrongScene = RecipeOrganizationHistoryScope(ownerID: fixture.scope.ownerID, storeID: fixture.scope.storeID,
      kitchenID: fixture.kitchenID, logicalSceneID: UUID())
    let wrongScope = RecipeOrganizationHistory(repository: fixture.repository, plannedCooks: service)
    await #expect(throws: RecipeOrganizationHistoryError.invalidScope) {
      try await wrongScope.open(scope: wrongScene, historyURL: fixture.historyURL)
    }
  }
}

extension PlannedCookScopeCoverageTests {
  @Test func scopeChecksDistinguishTheChangedRequirementFromAnIndependentDateAndFixedRow() async throws {
    let fixture = try HistoryFixture(draft: scaledSoup())
    defer { fixture.removeFiles() }
    let store = CoreDataPlannedCookRepository(modelContainer: fixture.container)
    let service = PlannedCooks(kitchenID: fixture.kitchenID, recipeRepository: fixture.recipes, repository: store)
    let recipe = try #require(try fixture.recipes.recipe(id: fixture.recipeID))
    let base = PlannedCookSelection(recipeID: recipe.id, revisionID: recipe.revision.id)
    let larger = PlannedCookSelection(recipeID: recipe.id, revisionID: recipe.revision.id,
      yield: .scaled(base: .init(numerator: 2), desired: .init(numerator: 4)))
    let plan = try service.create(id: .init(), selection: base)
    let onions = try #require(plan.ingredients.first?.id)
    let oil = try #require(plan.ingredients.last?.id)
    let day = try #require(PlannedCookDay(year: 2026, month: 12, day: 9))
    let history = RecipeOrganizationHistory(repository: fixture.repository, plannedCooks: service)
    try await history.open(scope: fixture.scope, historyURL: fixture.historyURL)

    #expect(accepted(try await history.plan(.change(plan.id, .readiness(oil, .haveIt)))))
    try service.updateRequirements(larger, in: plan.id)
    #expect(accepted(await history.undo()))
    #expect(try service.plan(id: plan.id)?.ingredients.last?.decision == .unchecked)
    #expect(try service.plan(id: plan.id)?.requirements.selection == larger)

    #expect(accepted(try await history.plan(.requirements(plan.id, base))))
    try service.change(.date(day), in: plan.id)
    #expect(accepted(await history.undo()))
    #expect(try service.plan(id: plan.id)?.day == day)
    #expect(try service.plan(id: plan.id)?.requirements.selection == larger)

    #expect(accepted(try await history.plan(.requirements(plan.id, base))))
    try service.change(.readiness(onions, .haveIt), in: plan.id)
    #expect(!accepted(await history.undo()))
    #expect(try service.plan(id: plan.id)?.ingredients.first?.decision == .haveIt)
    #expect(try service.plan(id: plan.id)?.requirements.selection == base)
    await history.close()
  }

  @Test(arguments: [true, false])
  func concurrentVisibilityAndPurchaseEditsAffectOnlyTheRelevantInverse(peerDeletes: Bool) async throws {
    let fixture = try HistoryFixture(draft: scaledSoup())
    defer { fixture.removeFiles() }
    let store = CoreDataPlannedCookRepository(modelContainer: fixture.container)
    let service = PlannedCooks(kitchenID: fixture.kitchenID, recipeRepository: fixture.recipes, repository: store)
    let recipe = try #require(try fixture.recipes.recipe(id: fixture.recipeID))
    let plan = try service.create(id: .init(), selection: .init(recipeID: recipe.id, revisionID: recipe.revision.id))
    let onion = try #require(plan.ingredients.first?.id)
    try service.change(.readiness(onion, .needToBuy(.requirement)), in: plan.id)
    try service.change(.purchase(onion, .bought), in: plan.id)
    let purchased = try #require(try service.plan(id: plan.id)?.purchases.first?.id)

    let history = RecipeOrganizationHistory(repository: fixture.repository, plannedCooks: service)
    try await history.open(scope: fixture.scope, historyURL: fixture.historyURL)
    let partial = PlannedCookPurchaseKind.partial(.init(quantity: .init(numerator: 1)))
    #expect(accepted(try await history.plan(.change(plan.id, .correctPurchase(purchased, replacement: partial)))))
    try service.change(.correctPurchase(purchased, replacement: nil), in: plan.id)
    #expect(!accepted(await history.undo()))
    #expect(try service.plan(id: plan.id)?.purchases.first?.current == nil)
    await history.close()

    let peerContainer = try KitchenMemorySchema.makeContainer(inMemory: true)
    let peerStore = CoreDataPlannedCookRepository(modelContainer: peerContainer)
    let peer = PlannedCooks(kitchenID: fixture.kitchenID,
      recipeRepository: CoreDataRecipeRepository(modelContainer: peerContainer), repository: peerStore)
    for operation in try store.operations(for: plan.id, in: fixture.kitchenID) {
      try peerStore.append(operation, in: fixture.kitchenID)
    }
    let history2 = RecipeOrganizationHistory(repository: fixture.repository, plannedCooks: service)
    try await history2.open(scope: fixture.scope, historyURL: fixture.historyURL.appendingPathExtension("visibility"))
    #expect(accepted(try await history2.plan(.change(plan.id, .delete))))
    let day = try #require(PlannedCookDay(year: 2026, month: 12, day: 10))
    try peer.change(peerDeletes ? .delete : .date(day), in: plan.id)
    for operation in try peerStore.operations(for: plan.id, in: fixture.kitchenID) {
      try store.append(operation, in: fixture.kitchenID)
    }
    #expect(accepted(await history2.undo()) == !peerDeletes)
    #expect(try service.plan(id: plan.id)?.isDeleted == peerDeletes)
    if !peerDeletes { #expect(try service.plan(id: plan.id)?.day == day) }
    await history2.close()
  }

  private func scaledSoup() -> RecipeDraft {
    RecipeDraft(title: "Soup",
      recipeYield: .init(quantity: .init(kind: .exact, lowerBound: .init(numerator: 2)), originalText: "2 bowls"),
      ingredientSections: [
        .init(ingredients: [
          .init(originalText: "2 onions", quantity: .init(kind: .exact, lowerBound: .init(numerator: 2)),
                ingredientText: "onions"),
          .init(originalText: "oil", scalingBehavior: .fixed),
        ]),
      ])
  }

  private func accepted(_ result: HistorySubmissionResult) -> Bool {
    if case .accepted = result { return true }
    return false
  }
}

extension PlannedCookScopeCoverageTests {
  @Test func ownershipRouteLeavesAnotherHistoryFamilysLostReplyRecoverable() async throws {
    let fixture = try HistoryFixture()
    defer { fixture.removeFiles() }
    let store = CoreDataPlannedCookRepository(modelContainer: fixture.container)
    let plans = PlannedCooks(kitchenID: fixture.kitchenID, recipeRepository: fixture.recipes, repository: store)
    let controlled = ControlledHistoryRepository(fixture.repository)
    let history = RecipeOrganizationHistory(repository: controlled, plannedCooks: plans)
    try await history.open(scope: fixture.scope, historyURL: fixture.historyURL)
    controlled.loseNextReply = true
    controlled.withholdReceipts = true
    let unresolved = try await history.move([fixture.recipeID], to: fixture.first)
    #expect(!accepted(unresolved))
    #expect(try fixture.placement() == fixture.first)
    await history.close()

    controlled.withholdReceipts = false
    let restored = RecipeOrganizationHistory(repository: controlled, plannedCooks: plans)
    try await restored.open(scope: fixture.scope, historyURL: fixture.historyURL)
    #expect(accepted(await restored.undo()))
    #expect(try fixture.placement() == nil)
    await restored.close()
  }

  @Test func removedPlanningEvidenceRefusesAStaleInverseInsteadOfRestoringThePlan() async throws {
    let fixture = try HistoryFixture(draft: scaledSoup())
    defer { fixture.removeFiles() }
    let store = CoreDataPlannedCookRepository(modelContainer: fixture.container)
    let plans = PlannedCooks(kitchenID: fixture.kitchenID, recipeRepository: fixture.recipes, repository: store)
    let recipe = try #require(try fixture.recipes.recipe(id: fixture.recipeID))
    let history = RecipeOrganizationHistory(repository: fixture.repository, plannedCooks: plans)
    try await history.open(scope: fixture.scope, historyURL: fixture.historyURL)
    let id = PlannedCook.ID()
    let selection = PlannedCookSelection(recipeID: recipe.id, revisionID: recipe.revision.id)
    #expect(accepted(try await history.plan(.create(id, selection, nil))))
    #expect(accepted(try await history.plan(.change(id, .delete))))
    #expect(try await history.plan(.change(id, .restore)) == .rejected)
    #expect(try plans.plan(id: id)?.isDeleted == true)
    try CoreDataKitchenResetRepository(modelContainer: fixture.container).reset(kitchenID: fixture.kitchenID, to: [])
    #expect(!accepted(await history.undo()))
    #expect(try plans.read(id: id) == nil)
    await history.close()
  }

  @Test func readinessConflictChoiceIsUndoableButPurchaseOverlapResolutionIsNot() async throws {
    let fixture = try HistoryFixture(draft: scaledSoup())
    defer { fixture.removeFiles() }
    let store = CoreDataPlannedCookRepository(modelContainer: fixture.container)
    let plans = PlannedCooks(kitchenID: fixture.kitchenID, recipeRepository: fixture.recipes, repository: store)
    let recipe = try #require(try fixture.recipes.recipe(id: fixture.recipeID))
    let current = try plans.create(id: .init(), selection: .init(recipeID: recipe.id, revisionID: recipe.revision.id))
    let onions = try #require(current.ingredients.first?.id)
    let peerModel = try KitchenMemorySchema.makeContainer(inMemory: true)
    let peerStore = CoreDataPlannedCookRepository(modelContainer: peerModel)
    let peer = PlannedCooks(kitchenID: fixture.kitchenID,
      recipeRepository: CoreDataRecipeRepository(modelContainer: peerModel), repository: peerStore)
    for operation in try store.operations(for: current.id, in: fixture.kitchenID) {
      try peerStore.append(operation, in: fixture.kitchenID)
    }
    try plans.change(.readiness(onions, .haveIt), in: current.id)
    try peer.change(.readiness(onions, .skip), in: current.id)
    for operation in try peerStore.operations(for: current.id, in: fixture.kitchenID) {
      try store.append(operation, in: fixture.kitchenID)
    }
    #expect(try plans.plan(id: current.id)?.ingredients.first?.choices.count == 2)

    let history = RecipeOrganizationHistory(repository: fixture.repository, plannedCooks: plans)
    try await history.open(scope: fixture.scope, historyURL: fixture.historyURL)
    #expect(accepted(try await history.plan(.change(current.id, .readiness(onions, .needToBuy(.requirement))))))
    #expect(try plans.plan(id: current.id)?.ingredients.first?.choices.count == 1)
    #expect(accepted(await history.undo()))
    #expect(try plans.plan(id: current.id)?.ingredients.first?.choices.count == 2)
    try plans.change(.readiness(onions, .needToBuy(.requirement)), in: current.id)
    for operation in try store.operations(for: current.id, in: fixture.kitchenID) {
      try peerStore.append(operation, in: fixture.kitchenID)
    }
    try plans.change(.purchase(onions, .bought), in: current.id)
    try peer.change(.purchase(onions, .bought), in: current.id)
    for operation in try peerStore.operations(for: current.id, in: fixture.kitchenID) {
      try store.append(operation, in: fixture.kitchenID)
    }
    let overlap = try #require(try plans.plan(id: current.id)?.purchaseOverlaps.first)
    let resolution = PlannedCookChange.acceptOverlappingPurchases(onions, overlap.purchaseIDs)
    #expect(try await history.plan(.change(current.id, resolution)) == .rejected)
    #expect(try plans.plan(id: current.id)?.purchaseOverlaps == [overlap])
    try plans.change(resolution, in: current.id)
    #expect(try plans.plan(id: current.id)?.purchaseOverlaps.isEmpty == true)
    await history.close()
  }
}
