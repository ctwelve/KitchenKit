// Kitchen Memory
// Copyright © 2026 the Kitchen Memory contributors.
// SPDX-License-Identifier: MIT

import Foundation
import KitchenKit
import Testing
import UndoKit
import XCTest

@MainActor
struct PlannedCookHistoryTests {
  @Test func undoAndRedoTheSameReadinessRowAfterRelaunchWithoutChangingOtherRows() async throws {
    let fixture = try HistoryFixture(draft: RecipeDraft(title: "Soup", ingredientLines: ["4 onions", "oil"]))
    defer { fixture.removeFiles() }
    let service = plans(in: fixture)
    let recipe = try #require(try fixture.recipes.recipe(id: fixture.recipeID))
    let id = PlannedCook.ID()
    let selection = PlannedCookSelection(recipeID: recipe.id, revisionID: recipe.revision.id)
    let plan = try service.create(id: id, selection: selection)
    let onions = try #require(plan.ingredients.first?.id)
    let oil = try #require(plan.ingredients.last?.id)
    let history = try await open(fixture, using: service)
    #expect(accepts(try await history.plan(.change(id, .readiness(onions, .haveIt)))))
    #expect(accepts(try await history.plan(.change(id, .readiness(onions, .needToBuy(.wording("one small bag")))))))
    _ = try service.change(.readiness(oil, .skip), in: id)
    await history.close()

    let reopened = try await open(fixture, using: plans(in: fixture))
    #expect(accepts(await reopened.undo()))
    #expect(try service.plan(id: id)?.ingredients.first?.decision == .haveIt)
    #expect(accepts(await reopened.undo()))
    #expect(try service.plan(id: id)?.ingredients.first?.decision == .unchecked)
    #expect(accepts(await reopened.redo()))
    #expect(accepts(await reopened.redo()))
    #expect(try service.plan(id: id)?.shopping.first?.outstanding == .wording("one small bag"))
    #expect(try service.plan(id: id)?.ingredients.last?.decision == .skip)
    await reopened.close()
  }

  @Test func untouchedCreationAndDeletionCanReverseButSubsequentWorkProtectsThePlan() async throws {
    let fixture = try HistoryFixture(draft: RecipeDraft(title: "Soup", ingredientLines: ["4 onions"]))
    defer { fixture.removeFiles() }
    let service = plans(in: fixture)
    let recipe = try #require(try fixture.recipes.recipe(id: fixture.recipeID))
    let id = PlannedCook.ID()
    let selection = PlannedCookSelection(recipeID: recipe.id, revisionID: recipe.revision.id)
    let history = try await open(fixture, using: service)
    #expect(accepts(try await history.plan(.create(id, selection, nil))))
    #expect(accepts(await history.undo()))
    #expect(try service.plan(id: id)?.isDeleted == true)
    #expect(accepts(await history.redo()))
    let restored = try #require(try service.plan(id: id))
    #expect(!restored.isDeleted)

    let row = try #require(restored.ingredients.first?.id)
    _ = try service.change(.readiness(row, .needToBuy(.wording("one bag"))), in: id)
    _ = try service.change(.purchase(row, .bought), in: id)
    let staleUndo = await history.undo()
    #expect(!accepts(staleUndo))
    #expect(try service.plan(id: id)?.isDeleted == false)
    #expect(try service.plan(id: id)?.purchases.first?.current == .bought)
    await history.close()

    let newHistory = try await open(fixture, using: service, suffix: "Deletion")
    #expect(accepts(try await newHistory.plan(.change(id, .delete))))
    #expect(try service.plan(id: id)?.isDeleted == true)
    #expect(accepts(await newHistory.undo()))
    #expect(try service.plan(id: id)?.isDeleted == false)
    #expect(try service.plan(id: id)?.purchases.first?.current == .bought)
    await newHistory.close()
  }

  @Test func staleIngredientInverseWillNotOverwriteAnOfflineChoiceOrCreateRedo() async throws {
    let fixture = try HistoryFixture(draft: RecipeDraft(title: "Soup", ingredientLines: ["onions"]))
    defer { fixture.removeFiles() }
    let service = plans(in: fixture)
    let recipe = try #require(try fixture.recipes.recipe(id: fixture.recipeID))
    let plan = try service.create(
      id: .init(), selection: .init(recipeID: recipe.id, revisionID: recipe.revision.id)
    )
    let onion = try #require(plan.ingredients.first?.id)
    let peer = try PlannedCookSynchronizationTests.Fixture().device()
    let origin = CoreDataPlannedCookRepository(modelContainer: fixture.container)
    let initial = try origin.operations(for: plan.id, in: fixture.kitchenID)
    for operation in initial {
      try peer.repository.append(operation, in: fixture.kitchenID)
    }
    let replica = PlannedCooks(
      kitchenID: fixture.kitchenID, recipeRepository: peer.recipes, repository: peer.repository
    )
    let history = try await open(fixture, using: service)
    #expect(accepts(try await history.plan(.change(plan.id, .readiness(onion, .haveIt)))))
    try replica.change(.readiness(onion, .skip), in: plan.id)
    let imported = try peer.repository.operations(for: plan.id, in: fixture.kitchenID)
    for operation in imported {
      try origin.append(operation, in: fixture.kitchenID)
    }
    #expect(try service.plan(id: plan.id)?.ingredients.first?.choices.count == 2)
    #expect(!accepts(await history.undo()))
    #expect(!accepts(await history.redo()))
    #expect(try service.plan(id: plan.id)?.ingredients.first?.choices.count == 2)
    await history.close()
  }

  @Test func undoOfCompetingReadinessRestoresBothExactChoicesAndPreservesOtherRows() async throws {
    let fixture = try HistoryFixture(draft: RecipeDraft(title: "Soup", ingredientLines: ["onions", "oil"]))
    defer { fixture.removeFiles() }
    let service = plans(in: fixture)
    let recipe = try #require(try fixture.recipes.recipe(id: fixture.recipeID))
    let plan = try service.create(id: .init(), selection: .init(recipeID: recipe.id, revisionID: recipe.revision.id))
    let onion = try #require(plan.ingredients.first?.id)
    let oil = try #require(plan.ingredients.last?.id)
    let peer = try PlannedCookSynchronizationTests.Fixture().device()
    let origin = CoreDataPlannedCookRepository(modelContainer: fixture.container)
    for operation in try origin.operations(for: plan.id, in: fixture.kitchenID) {
      try peer.repository.append(operation, in: fixture.kitchenID)
    }
    let replica = PlannedCooks(
      kitchenID: fixture.kitchenID, recipeRepository: peer.recipes, repository: peer.repository
    )
    try service.change(.readiness(onion, .haveIt), in: plan.id)
    try replica.change(.readiness(onion, .skip), in: plan.id)
    for operation in try peer.repository.operations(for: plan.id, in: fixture.kitchenID) {
      try origin.append(operation, in: fixture.kitchenID)
    }
    let history = try await open(fixture, using: service)
    #expect(accepts(try await history.plan(.change(plan.id, .readiness(oil, .haveIt)))))
    let resolution = PlannedCookHistoryCommand.change(plan.id, .readiness(onion, .skip))
    let competing = try #require(try service.plan(id: plan.id))
    #expect(competing.ingredients.first?.choices.count == 2)
    #expect(accepts(try await history.plan(resolution)))
    #expect(try service.plan(id: plan.id)?.ingredients.first?.decision == .skip)
    #expect(accepts(await history.undo()))
    let undone = try #require(try service.plan(id: plan.id))
    #expect(undone.ingredients.first?.choices == competing.ingredients.first?.choices)
    #expect(undone.ingredients.last?.decision == .haveIt)
    #expect(accepts(await history.redo()))
    #expect(try service.plan(id: plan.id)?.ingredients.first?.decision == .skip)
    await history.close()
  }

  @Test func cancelAndDateAreIndependentUndoableActions() async throws {
    let fixture = try HistoryFixture(draft: RecipeDraft(title: "Soup", ingredientLines: ["oil"]))
    defer { fixture.removeFiles() }
    let service = plans(in: fixture)
    let recipe = try #require(try fixture.recipes.recipe(id: fixture.recipeID))
    let plan = try service.create(
      id: .init(), selection: .init(recipeID: recipe.id, revisionID: recipe.revision.id)
    )
    let oil = try #require(plan.ingredients.first?.id)
    _ = try service.change(.readiness(oil, .needToBuy(.wording("one small bottle"))), in: plan.id)
    let history = try await open(fixture, using: service)
    let day = try #require(PlannedCookDay(year: 2026, month: 12, day: 25))
    #expect(accepts(try await history.plan(.change(plan.id, .date(day)))))
    #expect(accepts(try await history.plan(.change(plan.id, .cancel))))
    #expect(try service.plan(id: plan.id)?.shopping.isEmpty == true)
    #expect(accepts(await history.undo()))
    #expect(try service.plan(id: plan.id)?.day == day)
    #expect(try service.plan(id: plan.id)?.shopping.first?.outstanding == .wording("one small bottle"))
    #expect(accepts(await history.undo()))
    #expect(try service.plan(id: plan.id)?.day == nil)
    #expect(accepts(await history.redo()))
    #expect(accepts(await history.redo()))
    #expect(try service.plan(id: plan.id)?.isCanceled == true)
    await history.close()
  }

  @Test(arguments: [true, false])
  func committedPlanningActionRecoversAnUnavailableReply(duringUndo: Bool) async throws {
    let fixture = try HistoryFixture(draft: RecipeDraft(title: "Soup", ingredientLines: ["oil"]))
    defer { fixture.removeFiles() }
    let service = plans(in: fixture)
    let recipe = try #require(try fixture.recipes.recipe(id: fixture.recipeID))
    let plan = try service.create(
      id: .init(), selection: .init(recipeID: recipe.id, revisionID: recipe.revision.id)
    )
    let oil = try #require(plan.ingredients.first?.id)
    let interrupted = InterruptedPlanningRepository(base: CoreDataPlannedCookRepository(
      modelContainer: fixture.container
    ), interruptionAfter: duringUndo ? 2 : 1)
    let interruptedService = PlannedCooks(
      kitchenID: fixture.kitchenID, recipeRepository: fixture.recipes, repository: interrupted
    )
    let origin = try await open(fixture, using: interruptedService)
    let result = try await origin.plan(.change(plan.id, .readiness(oil, .haveIt)))
    #expect(accepts(result) == duringUndo)
    if duringUndo { #expect(!accepts(await origin.undo())) }
    let interruptedDecision: PlannedCookDecision = duringUndo ? .unchecked : .haveIt
    #expect(try service.plan(id: plan.id)?.ingredients.first?.decision == interruptedDecision)
    await origin.close()

    let reopened = try await open(fixture, using: service)
    _ = await reopened.reconcile()
    if duringUndo {
      #expect(accepts(await reopened.redo()))
      #expect(try service.plan(id: plan.id)?.ingredients.first?.decision == .haveIt)
    } else {
      #expect(accepts(await reopened.undo()))
      #expect(try service.plan(id: plan.id)?.ingredients.first?.decision == .unchecked)
      #expect(!accepts(await reopened.undo()))
    }
    await reopened.close()
  }

  private func plans(in fixture: HistoryFixture) -> PlannedCooks {
    PlannedCooks(kitchenID: fixture.kitchenID, recipeRepository: fixture.recipes,
                 repository: CoreDataPlannedCookRepository(modelContainer: fixture.container))
  }

  private func open(
    _ fixture: HistoryFixture, using plans: PlannedCooks, suffix: String? = nil
  ) async throws -> RecipeOrganizationHistory {
    let history = RecipeOrganizationHistory(repository: fixture.repository, plannedCooks: plans)
    let url = suffix.map { fixture.historyURL.appendingPathExtension($0) } ?? fixture.historyURL
    try await history.open(scope: fixture.scope, historyURL: url)
    return history
  }

  private func accepts(_ result: HistorySubmissionResult) -> Bool {
    if case .accepted = result { return true }
    return false
  }
}

@MainActor
final class PlannedCookOwnerAdmissionTests: XCTestCase {
  func testDispatchedPlanChangeWaitsForOriginalOwnerBeforeAppending() async throws {
    try await changeReadinessWhileOwnerAdmissionIsClosed(readmitted: true)
  }

  func testRetiringTheSceneDoesNotAppendItsWaitingPlannedCookChange() async throws {
    try await changeReadinessWhileOwnerAdmissionIsClosed(readmitted: false)
  }

  private func changeReadinessWhileOwnerAdmissionIsClosed(readmitted: Bool) async throws {
    let fixture = try HistoryFixture(draft: RecipeDraft(title: "Soup", ingredientLines: ["4 onions"]))
    defer { fixture.removeFiles() }
    let repository = CoreDataPlannedCookRepository(modelContainer: fixture.container)
    let service = PlannedCooks(kitchenID: fixture.kitchenID, recipeRepository: fixture.recipes, repository: repository)
    let recipe = try XCTUnwrap(try fixture.recipes.recipe(id: fixture.recipeID))
    let plan = try service.create(id: .init(), selection: .init(recipeID: recipe.id, revisionID: recipe.revision.id))
    let row = try XCTUnwrap(plan.ingredients.first?.id)
    let waiting = expectation(description: "The planned cook change waits for the owner")
    var admitted = true
    var resume: CheckedContinuation<Bool, Never>?
    let admission = HistoryOwnerAdmission(isAdmitted: { admitted }, waitForAdmission: {
      await withCheckedContinuation {
        resume = $0
        waiting.fulfill()
      }
    })
    let history = RecipeOrganizationHistory(repository: fixture.repository, plannedCooks: service,
                                            ownerAdmission: admission)
    try await history.open(scope: fixture.scope, historyURL: fixture.historyURL)
    admitted = false
    let change = Task { try await history.plan(.change(plan.id, .readiness(row, .haveIt))) }

    await fulfillment(of: [waiting], timeout: 2)
    XCTAssertEqual(try service.plan(id: plan.id)?.ingredients.first?.decision, .unchecked)
    admitted = readmitted
    resume?.resume(returning: readmitted)

    let result = try await change.value
    if readmitted {
      assertOrganizationHistoryAccepted(result)
      XCTAssertEqual(try service.plan(id: plan.id)?.ingredients.first?.decision, .haveIt)
      assertOrganizationHistoryAccepted(await history.undo())
    } else {
      XCTAssertEqual(result, .rejected)
      XCTAssertFalse(try XCTUnwrap(history.session).status.canUndo)
    }
    XCTAssertEqual(try service.plan(id: plan.id)?.ingredients.first?.decision, .unchecked)
    await history.close()
  }
}

/// The real repository commits the evidence. Only delivery of its reply is interrupted.
@MainActor
private final class InterruptedPlanningRepository: PlannedCookRepository {
  let base: CoreDataPlannedCookRepository
  private let interruptionAfter: Int
  private var acceptedCount = 0
  private var interrupted: Bool { acceptedCount == interruptionAfter }

  init(base: CoreDataPlannedCookRepository, interruptionAfter: Int) {
    self.base = base
    self.interruptionAfter = interruptionAfter
  }

  func append(_ operation: PlannedCookOperation, in kitchenID: Kitchen.ID) throws {
    try base.append(operation, in: kitchenID)
    acceptedCount += 1
    if interrupted { throw LostReply() }
  }

  func appendStart(
    _ operation: PlannedCookOperation, root: CookingSessionRootEvidence, in kitchenID: Kitchen.ID
  ) throws {
    try base.appendStart(operation, root: root, in: kitchenID)
  }

  func operations(for planID: PlannedCook.ID, in kitchenID: Kitchen.ID) throws -> [PlannedCookOperation] {
    if interrupted { throw LostReply() }
    return try base.operations(for: planID, in: kitchenID)
  }

  func operations(in kitchenID: Kitchen.ID) throws -> [PlannedCook.ID: [PlannedCookOperation]] {
    if interrupted { throw LostReply() }
    return try base.operations(in: kitchenID)
  }

  private struct LostReply: Error {}
}
