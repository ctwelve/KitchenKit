// Kitchen Memory
// Copyright © 2026 the Kitchen Memory contributors.
// SPDX-License-Identifier: MIT

import Foundation
@testable import KitchenKit
import UndoKit
import XCTest

@MainActor
final class RecipeAuthorityHistoryTests: XCTestCase {
  func testRepeatedSaveAndDispositionPreserveHistoryAcrossReopen() async throws {
    let fixture = try HistoryFixture()
    defer { fixture.removeFiles() }
    let drafts = makeRecipeAuthorityDrafts(fixture)
    let history = makeRecipeAuthorityHistory(fixture, drafts: drafts)
    try await history.open(scope: fixture.scope, historyURL: fixture.historyURL)

    try await save("B", fixture: fixture, drafts: drafts, history: history)
    assertOrganizationHistoryAccepted(try await history.move([fixture.recipeID], to: fixture.first))
    try await save("C", fixture: fixture, drafts: drafts, history: history)
    assertOrganizationHistoryAccepted(try await history.delete(
      RecipeDeleteCommand(kitchenID: fixture.kitchenID, recipeID: fixture.recipeID)))
    XCTAssertNil(try fixture.recipes.recipe(id: fixture.recipeID))
    assertOrganizationHistoryAccepted(await history.undo())
    XCTAssertEqual(try fixture.recipes.recipe(id: fixture.recipeID)?.revision.title, "C")
    assertOrganizationHistoryAccepted(await history.undo())
    XCTAssertEqual(try fixture.recipes.recipe(id: fixture.recipeID)?.revision.title, "B")
    assertOrganizationHistoryAccepted(await history.undo())
    XCTAssertNil(try fixture.placement())

    await history.close()
    let reopened = makeRecipeAuthorityHistory(fixture, drafts: drafts)
    try await reopened.open(scope: fixture.scope, historyURL: fixture.historyURL)
    assertOrganizationHistoryAccepted(await reopened.undo())
    XCTAssertEqual(try fixture.recipes.recipe(id: fixture.recipeID)?.revision.title, "Soup")
    let unchanged = try XCTUnwrap(drafts.begin(try fixture.recipes.recipe(id: fixture.recipeID)))
    let publication = await drafts.save(unchanged.id, history: reopened)
    XCTAssertEqual(publication?.removedDraft, true)
    XCTAssertEqual(try fixture.recipes.revisions(for: fixture.recipeID).count, 3)

    for _ in 0..<4 { assertOrganizationHistoryAccepted(await reopened.redo()) }
    XCTAssertNil(try fixture.recipes.recipe(id: fixture.recipeID))
    assertOrganizationHistoryAccepted(await reopened.undo())
    assertOrganizationHistoryAccepted(await reopened.undo())
    try await save("D", fixture: fixture, drafts: drafts, history: reopened)
    XCTAssertFalse(try XCTUnwrap(reopened.session).status.canRedo)
    XCTAssertEqual(Set(try fixture.recipes.revisions(for: fixture.recipeID).map(\.title)), ["Soup", "B", "C", "D"])
    await reopened.close()
  }

  func testNamedRestoreStillHidesBehindNewDeletionAndRetriesExactly() throws {
    let fixture = try HistoryFixture()
    defer { fixture.removeFiles() }
    let first = RecipeDeleteCommand(kitchenID: fixture.kitchenID, recipeID: fixture.recipeID)
    try fixture.recipes.delete(first)
    let restoration = RecipeRestoreCommand(kitchenID: fixture.kitchenID, recipeID: fixture.recipeID,
                                            observedDeletionIDs: [first.id])
    let change = try XCTUnwrap(fixture.repository.prepareHistoryRestore(restoration, in: fixture.scope))
    let token = HistoryToken(scope: fixture.scope.identity, generation: UUID(), sequence: 1, command: UUID())
    let delivery = try fixture.repository.prepareHistoryDelivery(change, memberID: UUID(), token: token,
                                                                  in: fixture.scope)
    let concurrent = RecipeDeleteCommand(kitchenID: fixture.kitchenID, recipeID: fixture.recipeID)
    try fixture.recipes.delete(concurrent)
    let accepted = try fixture.repository.acceptHistory(delivery)
    XCTAssertEqual(try fixture.repository.acceptHistory(delivery), accepted)
    let remaining = try XCTUnwrap(fixture.recipes.deletedRecipes(in: fixture.kitchenID).first)
    XCTAssertEqual(remaining.observedDeletionIDs, [concurrent.id])
    XCTAssertNil(try fixture.repository.prepareHistoryRestore(restoration, in: fixture.scope))
    XCTAssertNil(try fixture.repository.prepareHistoryDelete(
      RecipeDeleteCommand(kitchenID: fixture.kitchenID, recipeID: fixture.recipeID), in: fixture.scope))
  }

  func testFrozenSaveCleanupRetryReusesAcceptedCommandAndGroupAcrossReopen() async throws {
    let fixture = try HistoryFixture()
    defer { fixture.removeFiles() }
    let store = HistoryDraftStore(url: fixture.directory.appendingPathComponent("draft.json"))
    let drafts = makeRecipeAuthorityDrafts(fixture, store: store)
    let history = makeRecipeAuthorityHistory(fixture, drafts: drafts)
    try await history.open(scope: fixture.scope, historyURL: fixture.historyURL)
    let draft = try XCTUnwrap(drafts.begin(try fixture.recipes.recipe(id: fixture.recipeID)))
    var contents = draft.session
    contents.title = "B"
    draft.updateRecipeDetails(from: contents)
    store.disallowEmpty = true
    let publication = await drafts.save(draft.id, history: history)
    XCTAssertEqual(publication?.removedDraft, false)
    XCTAssertEqual(try fixture.recipes.recipe(id: fixture.recipeID)?.revision.title, "B")
    let command = try XCTUnwrap(draft.pendingSave)
    let blocked = await history.undo()
    XCTAssertEqual(blocked, .rejected)
    XCTAssertTrue(try XCTUnwrap(history.session).status.canUndo)
    await history.close()

    store.disallowEmpty = false
    let restoredDrafts = makeRecipeAuthorityDrafts(fixture, store: store)
    let reopened = makeRecipeAuthorityHistory(fixture, drafts: restoredDrafts)
    try await reopened.open(scope: fixture.scope, historyURL: fixture.historyURL)
    XCTAssertEqual(restoredDrafts.drafts.first?.pendingSave, command)
    let cleanup = await restoredDrafts.save(draft.id, history: reopened)
    XCTAssertEqual(cleanup?.removedDraft, true)
    XCTAssertEqual(try fixture.recipes.revisions(for: fixture.recipeID).count, 2)
    assertOrganizationHistoryAccepted(await reopened.undo())
    XCTAssertEqual(try fixture.recipes.recipe(id: fixture.recipeID)?.revision.title, "Soup")
    XCTAssertFalse(try XCTUnwrap(reopened.session).status.canUndo)
    await reopened.close()
  }

  func testReopenedFrozenSaveDistinguishesAnAcceptedReplyLossFromAnUnacceptedDelivery() async throws {
    for acceptedBeforeReply in [true, false] {
      let fixture = try HistoryFixture()
      defer { fixture.removeFiles() }
      let store = FileRecipeEditingStore(url: fixture.directory.appendingPathComponent("draft.json"))
      let drafts = makeRecipeAuthorityDrafts(fixture, store: store)
      let boundary = ControlledHistoryRepository(fixture.repository)
      let first = RecipeOrganizationHistory(repository: boundary, drafts: drafts)
      try await first.open(scope: fixture.scope, historyURL: fixture.historyURL)
      let draft = try XCTUnwrap(drafts.begin(try fixture.recipes.recipe(id: fixture.recipeID)))
      var contents = draft.session
      contents.title = "Once"
      draft.updateRecipeDetails(from: contents)
      boundary.failNextAcceptance = !acceptedBeforeReply
      boundary.loseNextReply = acceptedBeforeReply
      boundary.withholdReceipts = true
      let unavailable = await drafts.save(draft.id, history: first)
      XCTAssertNil(unavailable)
      let frozen = try XCTUnwrap(draft.pendingSave)
      XCTAssertFalse(drafts.discard(draft.id), "An unresolved tracked Save must keep its draft envelope")
      do {
        _ = try await first.save(frozen)
        XCTFail("A direct Save must not overtake an unresolved delivery")
      } catch RecipeOrganizationHistoryError.ineligible {}
      let delivery = try XCTUnwrap(boundary.deliveries.last)
      XCTAssertEqual(try fixture.recipes.revisions(for: fixture.recipeID).count, acceptedBeforeReply ? 2 : 1)
      await first.close()

      boundary.withholdReceipts = false
      let restoredDrafts = makeRecipeAuthorityDrafts(fixture, store: store)
      let reopened = RecipeOrganizationHistory(repository: boundary, drafts: restoredDrafts)
      try await reopened.open(scope: fixture.scope, historyURL: fixture.historyURL)
      XCTAssertEqual(restoredDrafts.drafts.first?.pendingSave, frozen)
      let retry = await restoredDrafts.save(draft.id, history: reopened)
      XCTAssertEqual(retry?.removedDraft, true)
      XCTAssertEqual(boundary.deliveries.last, delivery)
      XCTAssertEqual(boundary.deliveries.count, acceptedBeforeReply ? 1 : 2)
      XCTAssertEqual(try fixture.recipes.revisions(for: fixture.recipeID).count, 2)
      assertOrganizationHistoryAccepted(await reopened.undo())
      XCTAssertFalse(try XCTUnwrap(reopened.session).status.canUndo)
      await reopened.close()
    }
  }

  func testNoOpDoesNotAbsorbAnOutsideSelectionOfTheSameRevision() async throws {
    let fixture = try HistoryFixture()
    defer { fixture.removeFiles() }
    let drafts = makeRecipeAuthorityDrafts(fixture)
    let history = makeRecipeAuthorityHistory(fixture, drafts: drafts)
    try await history.open(scope: fixture.scope, historyURL: fixture.historyURL)
    let original = try XCTUnwrap(fixture.recipes.recipe(id: fixture.recipeID))
    let draft = try XCTUnwrap(drafts.begin(original))
    try fixture.recipes.select(RecipeSelectionCommand(kitchenID: fixture.kitchenID, recipeID: fixture.recipeID,
      selectedRevisionID: original.revision.id, selectedAt: Date(),
      observedSelectionIDs: fixture.recipes.selectionHeads(for: fixture.recipeID)))
    let rejected = await drafts.save(draft.id, history: history)
    XCTAssertNil(rejected)
    XCTAssertTrue(drafts.storageFailed)
    XCTAssertEqual(drafts.drafts.first?.id, draft.id)
    XCTAssertEqual(try fixture.recipes.revisions(for: fixture.recipeID).count, 1)
    await history.close()
  }

  func testExternalDispositionRoundTripDoesNotReviveAnEarlierSave() async throws {
    let fixture = try HistoryFixture()
    defer { fixture.removeFiles() }
    let drafts = makeRecipeAuthorityDrafts(fixture)
    let history = makeRecipeAuthorityHistory(fixture, drafts: drafts)
    try await history.open(scope: fixture.scope, historyURL: fixture.historyURL)
    try await save("B", fixture: fixture, drafts: drafts, history: history)
    let deletion = RecipeDeleteCommand(kitchenID: fixture.kitchenID, recipeID: fixture.recipeID)
    try fixture.recipes.delete(deletion)
    try fixture.recipes.restore(RecipeRestoreCommand(kitchenID: fixture.kitchenID, recipeID: fixture.recipeID,
                                                     observedDeletionIDs: [deletion.id]))
    let result = await history.undo()
    XCTAssertEqual(result, .rejected)
    XCTAssertEqual(try fixture.recipes.recipe(id: fixture.recipeID)?.revision.title, "B")
    XCTAssertFalse(try XCTUnwrap(history.session).status.canRedo)
    await history.close()
  }

  func testOptionalImageBytesAreNotAnEditButANewMediaIdentityIs() async throws {
    var media = RecipeMedia(role: .hero, imageData: Data([1, 2, 3]))
    media.imageData = nil
    let fixture = try HistoryFixture(draft: RecipeDraft(title: "Soup",
      prepDuration: RecipeDuration(seconds: 75), media: [media]))
    defer { fixture.removeFiles() }
    let drafts = makeRecipeAuthorityDrafts(fixture)
    let history = makeRecipeAuthorityHistory(fixture, drafts: drafts)
    try await history.open(scope: fixture.scope, historyURL: fixture.historyURL)
    let original = try XCTUnwrap(fixture.recipes.recipe(id: fixture.recipeID))
    let draft = try XCTUnwrap(drafts.begin(original))
    var updated = draft.session
    media.imageData = Data([1, 2, 3])
    updated.media = [media]
    draft.updateRecipeDetails(from: updated)
    let unchanged = await drafts.save(draft.id, history: history)
    XCTAssertEqual(unchanged?.removedDraft, true)
    XCTAssertEqual(try fixture.recipes.revisions(for: fixture.recipeID).count, 1)

    let replacement = RecipeMedia(role: .hero, imageData: Data([1, 2, 3]))
    let revised = try XCTUnwrap(drafts.begin(original))
    updated = revised.session
    updated.media = [replacement]
    revised.updateRecipeDetails(from: updated)
    let saved = await drafts.save(revised.id, history: history)
    XCTAssertEqual(saved?.removedDraft, true)
    let selected = try XCTUnwrap(fixture.recipes.recipe(id: fixture.recipeID)?.revision)
    XCTAssertEqual(selected.media.map(\.id), [replacement.id])
    XCTAssertEqual(selected.prepDuration?.seconds, 75)
    assertOrganizationHistoryAccepted(await history.undo())
    let restored = try XCTUnwrap(fixture.recipes.recipe(id: fixture.recipeID)?.revision)
    XCTAssertEqual(restored.id, original.revision.id)
    XCTAssertEqual(restored.media.map(\.id), [media.id])
    await history.close()
  }

  func testDispositionHistoryDoesNotPinPrunableRecipePayload() async throws {
    let fixture = try HistoryFixture()
    defer { fixture.removeFiles() }
    let history = makeRecipeAuthorityHistory(fixture, drafts: makeRecipeAuthorityDrafts(fixture))
    try await history.open(scope: fixture.scope, historyURL: fixture.historyURL)
    assertOrganizationHistoryAccepted(try await history.delete(RecipeDeleteCommand(
      kitchenID: fixture.kitchenID, recipeID: fixture.recipeID, deletedAt: .distantPast)))
    _ = try fixture.recipes.maintainDeletedRecipes(in: fixture.kitchenID, at: Date())
    XCTAssertEqual(try fixture.recipes.recipeAuthority(id: fixture.recipeID), .pruned)
    let refused = await history.undo()
    XCTAssertEqual(refused, .rejected)
    XCTAssertFalse(try XCTUnwrap(history.session).status.canRedo)
    XCTAssertEqual(try fixture.recipes.recipeAuthority(id: fixture.recipeID), .pruned)
    await history.close()
  }

  private func save(_ title: String, fixture: HistoryFixture, drafts: RecipeDrafts,
                    history: RecipeOrganizationHistory) async throws {
    let draft = try XCTUnwrap(drafts.begin(try fixture.recipes.recipe(id: fixture.recipeID)))
    var contents = draft.session
    contents.title = title
    draft.updateRecipeDetails(from: contents)
    let publication = await drafts.save(draft.id, history: history)
    XCTAssertEqual(publication?.removedDraft, true)
    XCTAssertEqual(try fixture.recipes.recipe(id: fixture.recipeID)?.revision.title, title)
  }
}

extension RecipeAuthorityHistoryTests {
  func testRetainedDraftDoesNotBlockDispositionOrRestoreRecipeWhenSavedHidden() async throws {
    let fixture = try HistoryFixture()
    defer { fixture.removeFiles() }
    let drafts = makeRecipeAuthorityDrafts(fixture)
    let history = makeRecipeAuthorityHistory(fixture, drafts: drafts)
    try await history.open(scope: fixture.scope, historyURL: fixture.historyURL)
    let edited = try XCTUnwrap(drafts.begin(try fixture.recipes.recipe(id: fixture.recipeID)))
    var contents = edited.session
    contents.title = "B"
    edited.updateRecipeDetails(from: contents)
    assertOrganizationHistoryAccepted(try await history.delete(
      RecipeDeleteCommand(kitchenID: fixture.kitchenID, recipeID: fixture.recipeID)))
    assertOrganizationHistoryAccepted(await history.undo())
    XCTAssertEqual(drafts.drafts.first?.session.title, "B")
    assertOrganizationHistoryAccepted(await history.redo())
    let saved = await drafts.save(edited.id, history: history)
    XCTAssertEqual(saved?.removedDraft, true)
    XCTAssertNil(try fixture.recipes.recipe(id: fixture.recipeID))
    let deleted = try XCTUnwrap(fixture.recipes.deletedRecipes(in: fixture.kitchenID).first)
    XCTAssertEqual(deleted.recoverableRecipe?.current.title, "B")
    XCTAssertEqual(try fixture.recipes.revisions(for: fixture.recipeID).count, 2)
    await history.close()
  }

  func testUnreadableDraftStorageWithholdsSaveWithoutRetiringIt() async throws {
    let fixture = try HistoryFixture()
    defer { fixture.removeFiles() }
    let store = FileRecipeEditingStore(url: fixture.directory.appendingPathComponent("draft.json"))
    let drafts = makeRecipeAuthorityDrafts(fixture, store: store)
    let history = makeRecipeAuthorityHistory(fixture, drafts: drafts)
    try await history.open(scope: fixture.scope, historyURL: fixture.historyURL)
    try await save("B", fixture: fixture, drafts: drafts, history: history)
    let readable = try Data(contentsOf: store.url)
    try Data("unreadable".utf8).write(to: store.url)
    XCTAssertTrue(history.withheldActions().undo)
    let refused = await history.undo()
    XCTAssertEqual(refused, .rejected)
    XCTAssertTrue(try XCTUnwrap(history.session).status.canUndo)
    XCTAssertEqual(try Data(contentsOf: store.url), Data("unreadable".utf8))

    try readable.write(to: store.url)
    XCTAssertFalse(history.withheldActions().undo)
    assertOrganizationHistoryAccepted(await history.undo())
    XCTAssertEqual(try fixture.recipes.recipe(id: fixture.recipeID)?.revision.title, "Soup")
    await history.close()
  }
}

@MainActor
func makeRecipeAuthorityDrafts(_ fixture: HistoryFixture,
                               store: any RecipeEditingStoring = VolatileRecipeEditingStore()) -> RecipeDrafts {
  let library = RecipeLibrary(kitchenID: fixture.kitchenID, repository: fixture.recipes,
                              samples: HistorySamples(), importer: RecipeImportService(),
                              sampleFolderName: "Samples", sampleTagName: "samples")
  return RecipeDrafts(library: library, store: store)
}

@MainActor
func makeRecipeAuthorityHistory(_ fixture: HistoryFixture, drafts: RecipeDrafts) -> RecipeOrganizationHistory {
  RecipeOrganizationHistory(repository: fixture.repository, drafts: drafts)
}

@MainActor
private struct HistorySamples: SampleRecipeProviding {
  func recipes(in kitchenID: Kitchen.ID) throws -> [StoredRecipe] { [] }
}

@MainActor
final class HistoryDraftStore: RecipeEditingStoring {
  let file: FileRecipeEditingStore
  var disallowEmpty = false
  var disallowEditable = false

  init(url: URL) { file = FileRecipeEditingStore(url: url) }
  func load() throws -> [RecipeEditingRecord] { try file.load() }
  func save(_ records: [RecipeEditingRecord]) throws {
    if disallowEmpty && records.isEmpty { throw CocoaError(.fileWriteUnknown) }
    if disallowEditable && records.contains(where: { $0.phase == .editing }) {
      throw CocoaError(.fileWriteUnknown)
    }
    try file.save(records)
  }
}
