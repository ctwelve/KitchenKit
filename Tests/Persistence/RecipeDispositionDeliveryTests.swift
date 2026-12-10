// Kitchen Memory
// Copyright © 2026 the Kitchen Memory contributors.
// SPDX-License-Identifier: MIT

import Foundation
import KitchenKit
import UndoKit
import XCTest

@MainActor
final class RecipeDispositionDeliveryTests: XCTestCase {
  func testInterruptedDeleteAndRestoreOnlyMatchTheirFrozenRequest() async throws {
    let fixture = try HistoryFixture()
    defer { fixture.removeFiles() }
    let repository = ControlledHistoryRepository(fixture.repository)
    let library = fixture.makeDraftLibrary()
    let history = RecipeOrganizationHistory(repository: repository)
    try await history.open(scope: fixture.scope, historyURL: fixture.historyURL)
    let deletion = RecipeDeleteCommand(kitchenID: fixture.kitchenID, recipeID: fixture.recipeID)
    let restore = RecipeRestoreCommand(kitchenID: fixture.kitchenID, recipeID: fixture.recipeID,
      observedDeletionIDs: [deletion.id])
    XCTAssertFalse(try library.deletionAlreadyTookEffect(deletion))
    repository.failNextAcceptance = true
    _ = try await history.delete(deletion)
    XCTAssertTrue(history.isPending(deletion))
    XCTAssertFalse(history.isPending(restore))
    XCTAssertFalse(history.isPending(RecipeDeleteCommand(kitchenID: fixture.kitchenID, recipeID: fixture.recipeID)))
    _ = try await history.retryPending()
    XCTAssertFalse(history.isPending(deletion))
    XCTAssertTrue(try library.deletionAlreadyTookEffect(deletion))
    XCTAssertFalse(try library.restorationAlreadyTookEffect(restore))

    repository.failNextAcceptance = true
    _ = try await history.restore(restore)
    XCTAssertTrue(history.isPending(restore))
    XCTAssertFalse(history.isPending(deletion))
    _ = try await history.retryPending()
    XCTAssertFalse(history.isPending(restore))
    XCTAssertTrue(try library.restorationAlreadyTookEffect(restore))
    XCTAssertFalse(try library.deletionAlreadyTookEffect(deletion))
    let again = try await history.restore(restore)
    XCTAssertEqual(again, .rejected)
    await history.close()

    let later = RecipeDeleteCommand(kitchenID: fixture.kitchenID, recipeID: fixture.recipeID)
    try fixture.recipes.delete(later)
    XCTAssertTrue(try library.restorationAlreadyTookEffect(restore))
    XCTAssertEqual(try fixture.recipes.deletedRecipes(in: fixture.kitchenID).first?.observedDeletionIDs, [later.id])
    XCTAssertFalse(try library.restorationAlreadyTookEffect(.init(kitchenID: Kitchen.ID(),
      recipeID: fixture.recipeID, observedDeletionIDs: [deletion.id])))
  }

  func testUnchangedSaveWithoutASceneDoesNotPublishAnotherRevision() throws {
    let fixture = try HistoryFixture()
    defer { fixture.removeFiles() }
    let drafts = makeRecipeAuthorityDrafts(fixture)
    let draft = try XCTUnwrap(drafts.begin(try fixture.recipes.recipe(id: fixture.recipeID)))
    XCTAssertEqual(drafts.save(draft.id)?.removedDraft, true)
    XCTAssertEqual(try fixture.recipes.revisions(for: fixture.recipeID).count, 1)
  }
}
