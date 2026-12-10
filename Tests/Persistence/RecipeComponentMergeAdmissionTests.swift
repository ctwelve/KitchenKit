// Kitchen Memory
// Copyright © 2026 the Kitchen Memory contributors.
// SPDX-License-Identifier: MIT

import Foundation
@testable import KitchenKit
import UndoKit
import XCTest

@MainActor
final class RecipeComponentMergeAdmissionTests: XCTestCase {
  func testPreviewAndConfirmationRequireAnAttachedScene() async throws {
    let fixture = try HistoryFixture()
    defer { fixture.removeFiles() }
    let source = try XCTUnwrap(fixture.recipes.recipe(id: fixture.recipeID))
    _ = try parent(through: source, scale: 1, fixture: fixture)
    let history = RecipeOrganizationHistory(repository: fixture.repository)
    XCTAssertThrowsError(try history.previewComponentMerge(source.id)) {
      XCTAssertEqual($0 as? RecipeOrganizationHistoryError, .notOpen)
    }
    try await history.open(scope: fixture.scope, historyURL: fixture.historyURL)
    let preview = try history.previewComponentMerge(source.id)
    await history.close()
    do {
      _ = try await history.mergeComponent(preview)
      XCTFail("An exact preview cannot substitute for a detached scene")
    } catch RecipeOrganizationHistoryError.notOpen {}
    XCTAssertNotNil(try fixture.recipes.recipe(id: source.id))
  }

  func testTrackedSaveAfterMergeCanBeUndoneBeforeTheMergeAndReplayedInOrder() async throws {
    let fixture = try HistoryFixture()
    defer { fixture.removeFiles() }
    let source = try XCTUnwrap(fixture.recipes.recipe(id: fixture.recipeID))
    let parent = try parent(through: source, scale: 1, fixture: fixture)
    let history = RecipeOrganizationHistory(repository: fixture.repository)
    try await history.open(scope: fixture.scope, historyURL: fixture.historyURL)
    assertOrganizationHistoryAccepted(try await history.mergeComponent(history.previewComponentMerge(source.id)))
    let merged = try XCTUnwrap(fixture.recipes.recipe(id: parent.id))
    var renamed = RecipeDraft(revision: merged.revision)
    renamed.title = "Later edit in this scene"
    let save = try RecipeEditor(repository: fixture.recipes).prepareSave(in: fixture.kitchenID,
      from: renamed, original: merged, observedSelectionIDs: fixture.recipes.selectionHeads(for: parent.id))
    assertOrganizationHistoryAccepted(try await history.save(save))

    assertOrganizationHistoryAccepted(await history.undo())
    XCTAssertEqual(try fixture.recipes.recipe(id: parent.id)?.revision.id, merged.revision.id)
    assertOrganizationHistoryAccepted(await history.undo())
    XCTAssertEqual(try fixture.recipes.recipe(id: parent.id)?.revision.id, parent.revision.id)
    XCTAssertNotNil(try fixture.recipes.recipe(id: source.id))
    assertOrganizationHistoryAccepted(await history.redo())
    XCTAssertNil(try fixture.recipes.recipe(id: source.id))
    assertOrganizationHistoryAccepted(await history.redo())
    XCTAssertEqual(try fixture.recipes.recipe(id: parent.id)?.revision.id, save.revision.id)
    await history.close()
  }

  func testRecoveryRefusesDeliveryInAnotherSceneWithoutConsumingTheOriginal() async throws {
    let fixture = try HistoryFixture()
    defer { fixture.removeFiles() }
    let source = try XCTUnwrap(fixture.recipes.recipe(id: fixture.recipeID))
    let original = try parent(through: source, scale: 1, fixture: fixture)
    let boundary = ControlledHistoryRepository(fixture.repository)
    let history = RecipeOrganizationHistory(repository: boundary)
    try await history.open(scope: fixture.scope, historyURL: fixture.historyURL)
    boundary.failNextAcceptance = true
    boundary.withholdReceipts = true
    let result = try await history.mergeComponent(history.previewComponentMerge(source.id))
    guard case .unresolved = result else { XCTFail("Expected the frozen delivery to be retained"); return }
    let retained = try XCTUnwrap(boundary.deliveries.last)
    let displaced = RecipeOrganizationHistoryScope(ownerID: fixture.scope.ownerID, storeID: fixture.scope.storeID,
      kitchenID: fixture.kitchenID, logicalSceneID: UUID())
    XCTAssertThrowsError(try fixture.repository.prepareHistoryDelivery(retained.change, memberID: retained.memberID,
      token: retained.token.value, in: displaced)) {
      XCTAssertEqual($0 as? RecipeOrganizationHistoryError, .invalidScope)
    }

    let invalid = RecipeOrganizationHistoryDelivery(scope: displaced, token: retained.token,
      memberID: retained.memberID, change: retained.change, command: retained.command,
      beforeWitness: retained.beforeWitness)
    XCTAssertThrowsError(try fixture.repository.recoverHistory(invalid)) {
      XCTAssertEqual($0 as? RecipeOrganizationHistoryError, .invalidScope)
    }
    XCTAssertNotNil(try fixture.recipes.recipe(id: source.id))
    XCTAssertEqual(try fixture.recipes.recipe(id: original.id)?.revision.id, original.revision.id)
    boundary.withholdReceipts = false
    let retry = try await history.retryPending()
    assertOrganizationHistoryAccepted(try XCTUnwrap(retry))
    XCTAssertNil(try fixture.recipes.recipe(id: source.id))
    await history.close()
  }

  func testLateParentOfHiddenSourceRefusesTheEntireUndo() async throws {
    let fixture = try HistoryFixture()
    defer { fixture.removeFiles() }
    let source = try XCTUnwrap(fixture.recipes.recipe(id: fixture.recipeID))
    let original = try parent(through: source, scale: 1, fixture: fixture)
    let history = RecipeOrganizationHistory(repository: fixture.repository)
    try await history.open(scope: fixture.scope, historyURL: fixture.historyURL)
    assertOrganizationHistoryAccepted(try await history.mergeComponent(history.previewComponentMerge(source.id)))
    let merged = try XCTUnwrap(fixture.recipes.recipe(id: original.id))
    // A distinct Recipe may still pin readable immutable content, even while
    // the component itself is hidden. The old group cannot erase that choice.
    let added = try parent(through: source, scale: 2, fixture: fixture)
    let result = await history.undo()
    XCTAssertEqual(result, .rejected)
    XCTAssertNil(try fixture.recipes.recipe(id: source.id))
    XCTAssertEqual(try fixture.recipes.recipe(id: original.id)?.revision.id, merged.revision.id)
    XCTAssertEqual(try fixture.recipes.recipe(id: added.id)?.revision, added.revision)
    await history.close()
  }

  func testOverflowInAnEarlierMergeMultiplierWithholdsTheNextReview() async throws {
    let fixture = try HistoryFixture()
    defer { fixture.removeFiles() }
    let source = try XCTUnwrap(fixture.recipes.recipe(id: fixture.recipeID))
    let intermediate = try parent(through: source, scale: Int.max, fixture: fixture)
    let history = RecipeOrganizationHistory(repository: fixture.repository)
    try await history.open(scope: fixture.scope, historyURL: fixture.historyURL)
    assertOrganizationHistoryAccepted(try await history.mergeComponent(history.previewComponentMerge(source.id)))
    let merged = try XCTUnwrap(fixture.recipes.recipe(id: intermediate.id))
    XCTAssertEqual(merged.revision.mergedComponentSources?.first?.multiplier.numerator, Int.max)
    let dependent = try parent(through: merged, scale: 2, fixture: fixture)
    XCTAssertThrowsError(try history.previewComponentMerge(intermediate.id)) {
      XCTAssertEqual($0 as? RecipeComponentMergeError, .unresolvedScale(intermediate.id))
    }
    XCTAssertNotNil(try fixture.recipes.recipe(id: intermediate.id))
    XCTAssertEqual(try fixture.recipes.recipe(id: dependent.id)?.revision.id, dependent.revision.id)
    await history.close()
  }

  private func parent(through source: StoredRecipe, scale: Int, fixture: HistoryFixture) throws -> StoredRecipe {
    let link = RecipeComponentLink(recipeID: source.id, revisionID: source.revision.id,
      quantity: RecipeYield(originalText: "as needed"), chosenRatio: RationalQuantity(numerator: scale))
    return try RecipeEditor(repository: fixture.recipes).create(in: fixture.kitchenID,
      from: RecipeDraft(title: "Parent of \(source.revision.title)", components: [link]))
  }
}
