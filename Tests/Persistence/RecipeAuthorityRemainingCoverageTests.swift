// Kitchen Memory
// Copyright © 2026 the Kitchen Memory contributors.
// SPDX-License-Identifier: MIT

import Foundation
@testable import KitchenKit
import UndoKit
import XCTest

@MainActor
final class RecipeAuthorityRemainingCoverageTests: XCTestCase {
  func testDispositionPreflightCoalescesExactIdentityAndRefusesInvalidConsentOrScope() throws {
    let fixture = try HistoryFixture()
    defer { fixture.removeFiles() }
    let deletion = RecipeDeleteCommand(kitchenID: fixture.kitchenID, recipeID: fixture.recipeID)
    try fixture.recipes.delete(deletion)
    XCTAssertNil(try fixture.repository.prepareHistoryDelete(deletion, in: fixture.scope))
    let collision = RecipeDeleteCommand(id: deletion.id, kitchenID: fixture.kitchenID, recipeID: fixture.recipeID,
                                        deletedAt: deletion.deletedAt.addingTimeInterval(10))
    XCTAssertThrowsError(try fixture.repository.prepareHistoryDelete(collision, in: fixture.scope)) {
      XCTAssertEqual($0 as? RecipeDispositionError, .identityCollision)
    }
    let invalid = RecipeRestoreCommand(kitchenID: fixture.kitchenID, recipeID: fixture.recipeID,
                                      observedDeletionIDs: [UUID()])
    XCTAssertThrowsError(try fixture.repository.prepareHistoryRestore(invalid, in: fixture.scope)) {
      XCTAssertEqual($0 as? RecipeDispositionError, .invalidCommand)
    }
    let named = RecipeRestoreCommand(kitchenID: fixture.kitchenID, recipeID: fixture.recipeID,
                                    observedDeletionIDs: [deletion.id])
    let change = try XCTUnwrap(fixture.repository.prepareHistoryRestore(named, in: fixture.scope))
    let wrong = HistoryToken(scope: UUID(), generation: UUID(), sequence: 1, command: UUID())
    XCTAssertThrowsError(try fixture.repository.prepareHistoryDelivery(change, memberID: UUID(), token: wrong,
                                                                        in: fixture.scope)) {
      XCTAssertEqual($0 as? RecipeOrganizationHistoryError, .invalidScope)
    }
    XCTAssertEqual(try fixture.recipes.deletedRecipes(in: fixture.kitchenID).first?.observedDeletionIDs, [deletion.id])
  }

  func testPartialRestoreUndoRedoPreservesForeignDeletionAndCompensatesOnlyItsOwn() throws {
    let fixture = try HistoryFixture()
    defer { fixture.removeFiles() }
    let own = RecipeDeleteCommand(kitchenID: fixture.kitchenID, recipeID: fixture.recipeID)
    try fixture.recipes.delete(own)
    let named = RecipeRestoreCommand(kitchenID: fixture.kitchenID, recipeID: fixture.recipeID,
                                    observedDeletionIDs: [own.id])
    let change = try XCTUnwrap(fixture.repository.prepareHistoryRestore(named, in: fixture.scope))
    let generation = UUID()
    func accept(_ effect: RecipeOrganizationHistoryChange, sequence: Int64) throws -> RecipeOrganizationHistoryReceipt {
      let token = HistoryToken(scope: fixture.scope.identity, generation: generation, sequence: sequence,
                               command: UUID())
      let delivery = try fixture.repository.prepareHistoryDelivery(effect, memberID: UUID(), token: token,
                                                                    in: fixture.scope)
      return try fixture.repository.acceptHistory(delivery)
    }
    let outside = RecipeDeleteCommand(kitchenID: fixture.kitchenID, recipeID: fixture.recipeID)
    // Freeze the named Restore before the outside deletion arrives.
    let first = HistoryToken(scope: fixture.scope.identity, generation: generation, sequence: 1, command: UUID())
    let frozen = try fixture.repository.prepareHistoryDelivery(change, memberID: UUID(), token: first,
                                                                in: fixture.scope)
    try fixture.recipes.delete(outside)
    _ = try fixture.repository.acceptHistory(frozen)
    XCTAssertEqual(try fixture.recipes.deletedRecipes(in: fixture.kitchenID).first?.observedDeletionIDs, [outside.id])
    _ = try accept(change.inverse, sequence: 2)
    let afterUndo = try XCTUnwrap(fixture.recipes.deletedRecipes(in: fixture.kitchenID).first)
    XCTAssertEqual(afterUndo.observedDeletionIDs.count, 2)
    XCTAssertTrue(afterUndo.observedDeletionIDs.contains(outside.id))
    XCTAssertFalse(afterUndo.observedDeletionIDs.contains(own.id))
    _ = try accept(change.redo, sequence: 3)
    XCTAssertEqual(try fixture.recipes.deletedRecipes(in: fixture.kitchenID).first?.observedDeletionIDs, [outside.id])
  }

  func testTwoConcurrentSelectionsOfTheSameRevisionAllowOneExactSave() async throws {
    let fixture = try HistoryFixture()
    defer { fixture.removeFiles() }
    let current = try XCTUnwrap(fixture.recipes.recipe(id: fixture.recipeID))
    let baseline = try fixture.recipes.selectionHeads(for: fixture.recipeID)
    for _ in 0..<2 {
      try fixture.recipes.select(RecipeSelectionCommand(kitchenID: fixture.kitchenID, recipeID: fixture.recipeID,
        selectedRevisionID: current.revision.id, selectedAt: Date(), observedSelectionIDs: baseline))
    }
    let drafts = RecipeDrafts(library: fixture.makeDraftLibrary(), store: fixture.draftStore)
    let draft = try XCTUnwrap(drafts.begin(current))
    var edited = draft.session
    edited.title = "An unambiguous revision"
    XCTAssertTrue(draft.updateRecipeDetails(from: edited))
    let history = try await fixture.openDraftHistory(drafts)
    let publication = await drafts.save(draft.id, history: history)
    XCTAssertEqual(publication?.removedDraft, true)
    assertOrganizationHistoryAccepted(await history.undo())
    XCTAssertEqual(try fixture.recipes.recipe(id: fixture.recipeID)?.revision, current.revision)
    await history.close()
  }

  func testDraftAppearingOnDiskInAnotherSceneWithholdsSaveCompensation() throws {
    let fixture = try HistoryFixture()
    defer { fixture.removeFiles() }
    let store = fixture.draftStore
    let other = RecipeDrafts(library: fixture.makeDraftLibrary(), store: store)
    let current = RecipeDrafts(library: fixture.makeDraftLibrary(), store: store)
    XCTAssertTrue(current.permitsHistorySaveCompensation(for: fixture.recipeID))
    XCTAssertNotNil(other.begin(try fixture.recipes.recipe(id: fixture.recipeID)))
    XCTAssertFalse(current.permitsHistorySaveCompensation(for: fixture.recipeID))
    XCTAssertTrue(current.drafts.isEmpty)
  }

  func testUnchangedRetainedDraftWhileDeletedDoesNotRestoreOrRegisterASave() async throws {
    let fixture = try HistoryFixture()
    defer { fixture.removeFiles() }
    let drafts = RecipeDrafts(library: fixture.makeDraftLibrary(), store: fixture.draftStore)
    let draft = try XCTUnwrap(drafts.begin(try fixture.recipes.recipe(id: fixture.recipeID)))
    try fixture.recipes.delete(RecipeDeleteCommand(kitchenID: fixture.kitchenID, recipeID: fixture.recipeID))
    let history = try await fixture.openDraftHistory(drafts)
    let publication = await drafts.save(draft.id, history: history)
    XCTAssertEqual(publication?.removedDraft, true)
    XCTAssertNil(try fixture.recipes.recipe(id: fixture.recipeID))
    XCTAssertEqual(try fixture.recipes.revisions(for: fixture.recipeID).count, 2)
    XCTAssertFalse(try XCTUnwrap(history.session).status.canUndo)
    await history.close()
  }
}
