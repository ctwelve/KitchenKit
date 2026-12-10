// Kitchen Memory
// Copyright © 2026 the Kitchen Memory contributors.
// SPDX-License-Identifier: MIT

import Foundation
@testable import KitchenKit
import UndoKit
import XCTest

extension RecipeAuthorityHistoryTests {
  func testOutsideSaveOrDeleteAtAcceptanceReopensTheDraftForAnExplicitOrdinarySave() async throws {
    for deleting in [false, true] {
      let fixture = try HistoryFixture()
      defer { fixture.removeFiles() }
      let store = HistoryDraftStore(url: fixture.directory.appendingPathComponent("draft.json"))
      let drafts = makeRecipeAuthorityDrafts(fixture, store: store)
      let boundary = ControlledHistoryRepository(fixture.repository)
      let history = RecipeOrganizationHistory(repository: boundary, drafts: drafts)
      try await history.open(scope: fixture.scope, historyURL: fixture.historyURL)
      let original = try XCTUnwrap(fixture.recipes.recipe(id: fixture.recipeID))
      let draft = try XCTUnwrap(drafts.begin(original))
      var edited = draft.session
      edited.title = "Local branch"
      XCTAssertTrue(draft.updateRecipeDetails(from: edited))
      boundary.beforeNextAcceptance = {
        if deleting {
          store.disallowEditable = true
          try fixture.recipes.delete(RecipeDeleteCommand(kitchenID: fixture.kitchenID, recipeID: fixture.recipeID))
        } else {
          _ = try RecipeEditor(repository: fixture.recipes).revise(recipeID: fixture.recipeID,
                                                                  from: RecipeDraft(title: "Elsewhere"))
        }
      }

      let rejected = await drafts.save(draft.id, history: history)
      XCTAssertNil(rejected)
      XCTAssertTrue(drafts.storageFailed)
      if deleting { try await retryFailedUnlock(draft, drafts: drafts, history: history, store: store) }
      XCTAssertNil(draft.pendingSave)
      XCTAssertNil(try store.load().first?.pendingHistoryScope)
      XCTAssertEqual(draft.session.title, "Local branch")
      XCTAssertFalse(try XCTUnwrap(history.session).status.canUndo)

      let published = await drafts.save(draft.id, history: history)
      XCTAssertEqual(published?.removedDraft, true)
      XCTAssertFalse(try XCTUnwrap(history.session).status.canUndo)
      let retained = try fixture.recipes.revisions(for: fixture.recipeID)
      XCTAssertEqual(Set(retained.map(\.title)),
                     deleting ? ["Soup", "Local branch"] : ["Soup", "Local branch", "Elsewhere"])
      if deleting {
        XCTAssertNil(try fixture.recipes.recipe(id: fixture.recipeID))
      } else {
        guard case .recovery(.competingSelections) = try fixture.recipes.recipeAuthority(id: fixture.recipeID) else {
          XCTFail("Retry must publish the observed branch, not rebase the draft onto outside work")
          return
        }
      }
      await history.close()
    }
  }

  private func retryFailedUnlock(_ draft: RecipeEditingDraft, drafts: RecipeDrafts,
                                 history: RecipeOrganizationHistory, store: HistoryDraftStore) async throws {
    let frozen = try XCTUnwrap(draft.pendingSave)
    XCTAssertEqual(try store.load().first?.phase, .saving(frozen))
    XCTAssertFalse(drafts.discard(draft.id))
    store.disallowEditable = false
    let unlock = await drafts.save(draft.id, history: history)
    XCTAssertNil(unlock, "Retry resolves eligibility but never automatically publishes an ordinary branch")
  }

  func testDisposedOriginAllowsOnlyReceiptProvenCleanupInAReplacementScene() async throws {
    let fixture = try HistoryFixture()
    defer { fixture.removeFiles() }
    let store = HistoryDraftStore(url: fixture.directory.appendingPathComponent("draft.json"))
    let drafts = makeRecipeAuthorityDrafts(fixture, store: store)
    let originalScene = makeRecipeAuthorityHistory(fixture, drafts: drafts)
    try await originalScene.open(scope: fixture.scope, historyURL: fixture.historyURL)
    let draft = try XCTUnwrap(drafts.begin(try fixture.recipes.recipe(id: fixture.recipeID)))
    var edited = draft.session
    edited.title = "Accepted once"
    XCTAssertTrue(draft.updateRecipeDetails(from: edited))
    store.disallowEmpty = true
    let partial = await drafts.save(draft.id, history: originalScene)
    XCTAssertEqual(partial?.removedDraft, false)
    let save = try XCTUnwrap(draft.pendingSave)
    XCTAssertEqual(drafts.pendingPublicationScope(for: draft.id), fixture.scope)
    XCTAssertNil(drafts.finishSaveFromRetiredScene(draft.id, history: originalScene, retiredScope: fixture.scope))
    XCTAssertEqual(draft.pendingSave, save)
    await originalScene.close()

    let replacement = RecipeOrganizationHistoryScope(ownerID: fixture.scope.ownerID, storeID: fixture.scope.storeID,
      kitchenID: fixture.kitchenID, logicalSceneID: UUID())
    let restored = makeRecipeAuthorityDrafts(fixture, store: store)
    let newScene = makeRecipeAuthorityHistory(fixture, drafts: restored)
    try await newScene.open(scope: replacement, historyURL: fixture.directory.appendingPathComponent("new.sqlite"))
    store.disallowEmpty = false
    let unproven = await restored.save(draft.id, history: newScene)
    XCTAssertNil(unproven)
    XCTAssertEqual(restored.drafts.first?.pendingSave, save)
    XCTAssertNil(restored.finishSaveFromRetiredScene(draft.id, history: newScene, retiredScope: replacement))

    let cleanup = restored.finishSaveFromRetiredScene(draft.id, history: newScene, retiredScope: fixture.scope)
    XCTAssertEqual(cleanup?.removedDraft, true)
    XCTAssertEqual(try fixture.recipes.revisions(for: fixture.recipeID).count, 2)
    XCTAssertFalse(try XCTUnwrap(newScene.session).status.canUndo)
    await newScene.close()
  }
  func testDisposedOriginWithoutCanonicalReceiptCannotDiscardAnUnacceptedFrozenSave() async throws {
    let fixture = try HistoryFixture()
    defer { fixture.removeFiles() }
    let store = FileRecipeEditingStore(url: fixture.directory.appendingPathComponent("draft.json"))
    let drafts = makeRecipeAuthorityDrafts(fixture, store: store)
    let boundary = ControlledHistoryRepository(fixture.repository)
    let originalScene = RecipeOrganizationHistory(repository: boundary, drafts: drafts)
    try await originalScene.open(scope: fixture.scope, historyURL: fixture.historyURL)
    let draft = try XCTUnwrap(drafts.begin(try fixture.recipes.recipe(id: fixture.recipeID)))
    var edited = draft.session
    edited.title = "Still unresolved"
    XCTAssertTrue(draft.updateRecipeDetails(from: edited))
    boundary.failNextAcceptance = true
    let interrupted = await drafts.save(draft.id, history: originalScene)
    XCTAssertNil(interrupted)
    let savedEnvelope = try XCTUnwrap(draft.pendingSave)
    await originalScene.close()

    let replacement = RecipeOrganizationHistoryScope(ownerID: fixture.scope.ownerID, storeID: fixture.scope.storeID,
      kitchenID: fixture.kitchenID, logicalSceneID: UUID())
    let restored = makeRecipeAuthorityDrafts(fixture, store: store)
    let newScene = makeRecipeAuthorityHistory(fixture, drafts: restored)
    try await newScene.open(scope: replacement, historyURL: fixture.directory.appendingPathComponent("new.sqlite"))
    XCTAssertNil(restored.finishSaveFromRetiredScene(draft.id, history: newScene, retiredScope: fixture.scope))
    XCTAssertTrue(restored.storageFailed)
    XCTAssertEqual(restored.drafts.first?.pendingSave, savedEnvelope)
    XCTAssertEqual(try fixture.recipes.revisions(for: fixture.recipeID).count, 1)
    XCTAssertFalse(restored.discard(draft.id))
    await newScene.close()
  }

  func testRetryOfProvedRejectedSelectionCannotBypassANewRetainedDraft() async throws {
    let fixture = try HistoryFixture()
    defer { fixture.removeFiles() }
    let drafts = makeRecipeAuthorityDrafts(fixture)
    let history = makeRecipeAuthorityHistory(fixture, drafts: drafts)
    try await history.open(scope: fixture.scope, historyURL: fixture.historyURL)
    let edited = try XCTUnwrap(drafts.begin(try fixture.recipes.recipe(id: fixture.recipeID)))
    var contents = edited.session
    contents.title = "B"
    XCTAssertTrue(edited.updateRecipeDetails(from: contents))
    let published = await drafts.save(edited.id, history: history)
    XCTAssertEqual(published?.removedDraft, true)

    let current = try XCTUnwrap(fixture.recipes.recipe(id: fixture.recipeID))
    try fixture.recipes.select(RecipeSelectionCommand(kitchenID: fixture.kitchenID, recipeID: fixture.recipeID,
      selectedRevisionID: current.revision.id, selectedAt: Date(),
      observedSelectionIDs: fixture.recipes.selectionHeads(for: fixture.recipeID)))
    let refused = await history.undo()
    XCTAssertEqual(refused, .rejected)
    XCTAssertTrue(history.canDiscardRejectedCompensation)
    let retained = try XCTUnwrap(drafts.begin(current))
    do {
      _ = try await history.retryPending()
      XCTFail("An explicit retry must still respect the retained draft")
    } catch RecipeOrganizationHistoryError.ineligible {}
    XCTAssertTrue(history.canDiscardRejectedCompensation)
    XCTAssertFalse(try XCTUnwrap(history.session).status.canRedo)
    XCTAssertEqual(drafts.drafts.first?.id, retained.id)
    XCTAssertEqual(try fixture.recipes.recipe(id: fixture.recipeID)?.revision.id, current.revision.id)
    await history.close()
  }

}
