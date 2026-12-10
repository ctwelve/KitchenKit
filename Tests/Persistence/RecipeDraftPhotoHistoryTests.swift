// Kitchen Memory
// Copyright © 2026 the Kitchen Memory contributors.
// SPDX-License-Identifier: MIT

import Foundation
import KitchenKit
import UndoKit
import XCTest

@MainActor
final class RecipeDraftPhotoHistoryTests: XCTestCase {
  func testRemovingGalleryPhotoRestoresItsAuthoredPositionBeforeAHeroAfterReopen() async throws {
    let gallery = RecipeMedia(role: .gallery, imageData: Data([1]))
    let hero = RecipeMedia(role: .hero, imageData: Data([2]))
    let fixture = try HistoryFixture(draft: RecipeDraft(title: "Soup", media: [gallery, hero]))
    defer { fixture.removeFiles() }
    let library = fixture.makeDraftLibrary()
    let drafts = RecipeDrafts(library: library, store: fixture.draftStore)
    let draft = try XCTUnwrap(drafts.begin(try fixture.recipes.recipe(id: fixture.recipeID)))
    let history = try await fixture.openDraftHistory(drafts)
    assertDraftPhotoAccepted(try await history.editDraftPhoto(draft.id, command: .removeGallery(gallery.id)))
    XCTAssertEqual(draft.session.media, [hero])
    await history.close()

    let reopened = RecipeDrafts(library: library, store: fixture.draftStore)
    let restored = try await fixture.openDraftHistory(reopened)
    assertOrganizationHistoryAccepted(await restored.undo())
    XCTAssertEqual(reopened.drafts.first?.session.media, [gallery, hero])
    assertOrganizationHistoryAccepted(await restored.redo())
    XCTAssertEqual(reopened.drafts.first?.session.media, [hero])
    await restored.close()
  }

  func testReopenedHeroReplacementRestoresExactBytesIdentityAndDescription() async throws {
    let before = RecipeMedia(role: .hero, imageData: Data([1, 3, 5]), accessibilityLabel: "Dish from overhead")
    let fixture = try HistoryFixture(draft: RecipeDraft(title: "Soup", media: [before]))
    defer { fixture.removeFiles() }
    let library = fixture.makeDraftLibrary()
    let drafts = RecipeDrafts(library: library, store: fixture.draftStore)
    let draft = try XCTUnwrap(drafts.begin(try fixture.recipes.recipe(id: fixture.recipeID)))
    let history = try await fixture.openDraftHistory(drafts)
    assertDraftPhotoAccepted(try await history.editDraftPhoto(draft.id, command: .replaceHero(Data([2, 4, 6]))))
    let after = try XCTUnwrap(draft.session.media?.first)
    XCTAssertNotEqual(before.id, after.id)
    XCTAssertEqual(after.imageData, Data([2, 4, 6]))
    await history.close()

    let restored = RecipeDrafts(library: library, store: fixture.draftStore)
    let presented = try await fixture.openDraftHistory(restored)
    assertOrganizationHistoryAccepted(await presented.undo())
    XCTAssertEqual(restored.drafts.first?.session.media, [before])
    assertOrganizationHistoryAccepted(await presented.redo())
    XCTAssertEqual(restored.drafts.first?.session.media, [after])
    await presented.close()
  }

  func testRedoOfAddedHeroKeepsGalleryPhotoAppendedInAnotherSceneAfterIt() async throws {
    let fixture = try HistoryFixture()
    defer { fixture.removeFiles() }
    let drafts = RecipeDrafts(library: fixture.makeDraftLibrary(), store: fixture.draftStore)
    let draft = try XCTUnwrap(drafts.begin())
    let first = try await fixture.openDraftHistory(drafts)
    let second = RecipeOrganizationHistory(repository: fixture.repository, drafts: drafts)
    let secondScope = RecipeOrganizationHistoryScope(ownerID: fixture.scope.ownerID, storeID: fixture.scope.storeID,
      kitchenID: fixture.kitchenID, logicalSceneID: UUID())
    let secondDirectory = fixture.directory.appendingPathComponent("SecondScene", isDirectory: true)
    try FileManager.default.createDirectory(at: secondDirectory, withIntermediateDirectories: true)
    try await second.open(scope: secondScope, historyURL: secondDirectory.appendingPathComponent("History.sqlite"))

    assertDraftPhotoAccepted(try await first.editDraftPhoto(draft.id, command: .replaceHero(Data([1]))))
    let hero = try XCTUnwrap(draft.session.media?.first)
    assertDraftPhotoAccepted(try await second.editDraftPhoto(draft.id, command: .addGallery([Data([2])])))
    let gallery = try XCTUnwrap(draft.session.media?.last)
    XCTAssertEqual(draft.session.media, [hero, gallery])

    assertOrganizationHistoryAccepted(await first.undo())
    XCTAssertEqual(draft.session.media, [gallery])
    assertOrganizationHistoryAccepted(await first.redo())
    XCTAssertEqual(draft.session.media, [hero, gallery])
    await second.close()
    await first.close()
  }

  func testGalleryBatchRefusesAnyChangedMemberButAnOrderOnlyInverseKeepsCorrectedDescription() async throws {
    let fixture = try HistoryFixture()
    defer { fixture.removeFiles() }
    let drafts = RecipeDrafts(library: fixture.makeDraftLibrary(), store: fixture.draftStore)
    let draft = try XCTUnwrap(drafts.begin())
    let history = try await fixture.openDraftHistory(drafts)
    assertDraftPhotoAccepted(try await history.editDraftPhoto(draft.id, command: .addGallery([Data([1]), Data([2])])))
    let batch = try XCTUnwrap(draft.session.media)
    assertDraftPhotoAccepted(try await history.editDraftPhoto(draft.id, command: .moveGallery(batch[0].id, by: 1)))
    var authored = draft.session
    authored.setMediaDescription("Corrected", for: batch[0].id)
    XCTAssertTrue(draft.updateRecipeDetails(from: authored))
    assertOrganizationHistoryAccepted(await history.undo())
    XCTAssertEqual(draft.session.media?.map(\.id), batch.map(\.id))
    XCTAssertEqual(draft.session.media?.first?.accessibilityLabel, "Corrected")
    let refused = await history.undo()
    XCTAssertEqual(refused, .rejected)
    XCTAssertEqual(draft.session.media?.map(\.id), batch.map(\.id))
    await history.close()
  }

  func testGalleryBatchRefusesMemberMovedAcrossAnEarlierPhotoInAnotherWindow() async throws {
    let fixture = try HistoryFixture()
    defer { fixture.removeFiles() }
    let drafts = RecipeDrafts(library: fixture.makeDraftLibrary(), store: fixture.draftStore)
    let draft = try XCTUnwrap(drafts.begin())
    var authored = draft.session
    authored.media = [RecipeMedia(role: .gallery, assetName: "earlier")]
    XCTAssertTrue(draft.updateRecipeDetails(from: authored))
    let history = try await fixture.openDraftHistory(drafts)
    assertDraftPhotoAccepted(try await history.editDraftPhoto(draft.id, command: .addGallery([Data([1]), Data([2])])))
    authored = draft.session
    authored.moveGalleryImage(at: 1, by: -1)
    XCTAssertTrue(draft.updateRecipeDetails(from: authored))
    let refused = await history.undo()
    XCTAssertEqual(refused, .rejected)
    XCTAssertEqual(draft.session.media, authored.media)
    await history.close()
  }

  func testGalleryBatchRoundTripsWithoutMovingALaterUnrelatedAppend() async throws {
    let fixture = try HistoryFixture()
    defer { fixture.removeFiles() }
    let drafts = RecipeDrafts(library: fixture.makeDraftLibrary(), store: fixture.draftStore)
    let draft = try XCTUnwrap(drafts.begin())
    let earlier = RecipeMedia(role: .gallery, assetName: "earlier")
    let later = RecipeMedia(role: .gallery, assetName: "later")
    var authored = draft.session
    authored.media = [earlier]
    XCTAssertTrue(draft.updateRecipeDetails(from: authored))
    let history = try await fixture.openDraftHistory(drafts)
    assertDraftPhotoAccepted(try await history.editDraftPhoto(draft.id, command: .addGallery([Data([1]), Data([2])])))
    authored = draft.session
    authored.media?.append(later)
    XCTAssertTrue(draft.updateRecipeDetails(from: authored))
    assertOrganizationHistoryAccepted(await history.undo())
    XCTAssertEqual(draft.session.media, [earlier, later])
    assertOrganizationHistoryAccepted(await history.redo())
    XCTAssertEqual(draft.session.media, authored.media)
    await history.close()
  }

  func testGalleryBatchRedoRefusesToRelocateABatchWhoseEarlierAnchorWasRemoved() async throws {
    let anchor = RecipeMedia(role: .gallery, assetName: "original-gallery-anchor")
    let replacement = RecipeMedia(role: .gallery, assetName: "later-gallery-photo")
    let fixture = try HistoryFixture(draft: RecipeDraft(title: "Soup", media: [anchor]))
    defer { fixture.removeFiles() }
    let drafts = RecipeDrafts(library: fixture.makeDraftLibrary(), store: fixture.draftStore)
    let draft = try XCTUnwrap(drafts.begin(try fixture.recipes.recipe(id: fixture.recipeID)))
    let history = try await fixture.openDraftHistory(drafts)
    assertDraftPhotoAccepted(try await history.editDraftPhoto(draft.id, command: .addGallery([Data([1]), Data([2])])))
    assertOrganizationHistoryAccepted(await history.undo())
    XCTAssertEqual(draft.session.media, [anchor])

    var authored = draft.session
    authored.media = [replacement]
    XCTAssertTrue(draft.updateRecipeDetails(from: authored))
    let redo = await history.redo()
    XCTAssertEqual(redo, .rejected)
    XCTAssertEqual(draft.session.media, [replacement])
    await history.close()
  }

  func testGalleryRemovalRedoPreservesAPhotoDescriptionCorrectedAfterUndo() async throws {
    let gallery = RecipeMedia(role: .gallery, assetName: "bundled-side-view", accessibilityLabel: "Original")
    let fixture = try HistoryFixture(draft: RecipeDraft(title: "Soup", media: [gallery]))
    defer { fixture.removeFiles() }
    let drafts = RecipeDrafts(library: fixture.makeDraftLibrary(), store: fixture.draftStore)
    let draft = try XCTUnwrap(drafts.begin(try fixture.recipes.recipe(id: fixture.recipeID)))
    let history = try await fixture.openDraftHistory(drafts)
    assertDraftPhotoAccepted(try await history.editDraftPhoto(draft.id, command: .removeGallery(gallery.id)))
    assertOrganizationHistoryAccepted(await history.undo())

    var authored = draft.session
    authored.setMediaDescription("Corrected", for: gallery.id)
    XCTAssertTrue(draft.updateRecipeDetails(from: authored))
    let redo = await history.redo()
    XCTAssertEqual(redo, .rejected)
    XCTAssertEqual(draft.session.media, authored.media)
    await history.close()
  }

  func testGalleryRemovalRefusesAPhotoCorrectedWhileTheCommandIsQueued() async throws {
    let gallery = RecipeMedia(role: .gallery, assetName: "bundled-side-view", accessibilityLabel: "Original")
    let fixture = try HistoryFixture(draft: RecipeDraft(title: "Soup", media: [gallery]))
    defer { fixture.removeFiles() }
    let drafts = RecipeDrafts(library: fixture.makeDraftLibrary(), store: fixture.draftStore)
    let draft = try XCTUnwrap(drafts.begin(try fixture.recipes.recipe(id: fixture.recipeID)))
    let history = try await fixture.openDraftHistory(drafts)
    let session = try XCTUnwrap(history.session)
    var corrected = false
    // An independent draft edit arrives once UndoKit has queued the original gesture.
    let attachment = try session.attach(owner: draft) { draft, status in
      guard status.phase == .busy, !corrected else { return }
      var authored = draft.session
      authored.setMediaDescription("Corrected in another window", for: gallery.id)
      corrected = draft.updateRecipeDetails(from: authored)
    }

    let result = try await history.editDraftPhoto(draft.id, command: .removeGallery(gallery.id))
    XCTAssertTrue(corrected)
    switch result {
    case .unchanged: break
    default: XCTFail("A stale removal must preserve the corrected photo")
    }
    var expected = gallery
    expected.accessibilityLabel = "Corrected in another window"
    XCTAssertEqual(draft.session.media, [expected])
    XCTAssertFalse(session.status.canUndo)
    attachment.disconnect()
    await history.close()
  }

  func testMissingBytesReturnAsSameReferenceAtTheOriginalPlace() async throws {
    let first = RecipeMedia(role: .gallery, assetName: "bundled-first")
    var unavailable = RecipeMedia(role: .gallery, imageData: Data([9]), accessibilityLabel: "Original description")
    unavailable.imageData = nil
    let last = RecipeMedia(role: .gallery, assetName: "bundled-last")
    let fixture = try HistoryFixture(draft: RecipeDraft(title: "Soup", media: [first, unavailable, last]))
    defer { fixture.removeFiles() }
    let drafts = RecipeDrafts(library: fixture.makeDraftLibrary(), store: fixture.draftStore)
    let draft = try XCTUnwrap(drafts.begin(try fixture.recipes.recipe(id: fixture.recipeID)))
    let history = try await fixture.openDraftHistory(drafts)
    assertDraftPhotoAccepted(try await history.editDraftPhoto(draft.id, command: .removeGallery(unavailable.id)))
    assertOrganizationHistoryAccepted(await history.undo())
    XCTAssertEqual(draft.session.media, [first, unavailable, last])
    await history.close()
  }

  func testReopenedUndoRestoresUnavailableHeroAtItsAuthoredPosition() async throws {
    var hero = RecipeMedia(role: .hero, imageData: Data([9]), accessibilityLabel: "Soup from overhead")
    hero.imageData = nil
    let gallery = RecipeMedia(role: .gallery, assetName: "bundled-side-view")
    let fixture = try HistoryFixture(draft: RecipeDraft(title: "Soup", media: [hero, gallery]))
    defer { fixture.removeFiles() }
    let library = fixture.makeDraftLibrary()
    let drafts = RecipeDrafts(library: library, store: fixture.draftStore)
    let draft = try XCTUnwrap(drafts.begin(try fixture.recipes.recipe(id: fixture.recipeID)))
    let history = try await fixture.openDraftHistory(drafts)
    assertDraftPhotoAccepted(try await history.editDraftPhoto(draft.id, command: .removeHero))
    XCTAssertEqual(draft.session.media, [gallery])
    await history.close()

    let restored = RecipeDrafts(library: library, store: fixture.draftStore)
    let presented = try await fixture.openDraftHistory(restored)
    assertOrganizationHistoryAccepted(await presented.undo())
    XCTAssertEqual(restored.drafts.first?.session.media, [hero, gallery])
    assertOrganizationHistoryAccepted(await presented.redo())
    XCTAssertEqual(restored.drafts.first?.session.media, [gallery])
    await presented.close()
  }

  func testAdoptingFinishedSessionPhotoUsesGalleryUndoAndKeepsTheReference() async throws {
    let fixture = try ObservationFixture()
    defer { fixture.remove() }
    let finished = try fixture.finishPhoto()
    let (peer, _) = try fixture.observationPeer(for: finished.projection.id)
    let photo = finished.input.photo
    let drafts = fixture.drafts()
    let draft = try drafts.editFromFinishedSession(finished.projection.id,
      choosing: RecipeSessionObservationSelection(photos: [photo.id]), using: peer)
    let reference = try XCTUnwrap(draft.finishedSessionReferences.first)
    XCTAssertNil(reference.photos.first?.jpeg)
    XCTAssertFalse(draft.containsGalleryPhoto(from: try XCTUnwrap(reference.photos.first)))
    _ = try peer.attachPhotos([finished.input], intention: finished.intention)
    let history = try await fixture.base.openDraftHistory(drafts)

    assertDraftPhotoAccepted(try await history.incorporateSessionPhoto(photo.id, from: reference.id,
      in: draft.id, using: peer))
    let adopted = try XCTUnwrap(draft.session.media?.first)
    XCTAssertEqual(adopted.role, .gallery)
    XCTAssertEqual(adopted.imageData, finished.input.jpeg)
    XCTAssertNil(adopted.accessibilityLabel)
    let sourcePhoto = try XCTUnwrap(draft.finishedSessionReferences.first?.photos.first)
    XCTAssertTrue(draft.containsGalleryPhoto(from: sourcePhoto))

    assertOrganizationHistoryAccepted(await history.undo())
    XCTAssertEqual(draft.session.media, [])
    XCTAssertEqual(draft.finishedSessionReferences.first?.photos.first?.photo, photo)
    XCTAssertEqual(draft.finishedSessionReferences.first?.photos.first?.jpeg, finished.input.jpeg)
    XCTAssertFalse(draft.containsGalleryPhoto(from: sourcePhoto))
    assertOrganizationHistoryAccepted(await history.redo())
    XCTAssertEqual(draft.session.media, [adopted])
    XCTAssertTrue(draft.containsGalleryPhoto(from: sourcePhoto))
    XCTAssertEqual(try fixture.sessions.session(id: finished.projection.id), .session(finished.projection))
    await history.close()
  }

  func testRetentionFailureLeavesHeroUntilExplicitPreparedReplacementIsConfirmed() async throws {
    let before = RecipeMedia(role: .hero, imageData: Data([1]), accessibilityLabel: "Original description")
    let fixture = try HistoryFixture(draft: RecipeDraft(title: "Soup", media: [before]))
    defer { fixture.removeFiles() }
    let drafts = RecipeDrafts(library: fixture.makeDraftLibrary(), store: fixture.draftStore)
    let draft = try XCTUnwrap(drafts.begin(try fixture.recipes.recipe(id: fixture.recipeID)))
    let history = try await fixture.openDraftHistory(drafts)
    let retention = fixture.historyURL.deletingLastPathComponent().appendingPathComponent("DraftMedia")
    try Data("blocked retention directory".utf8).write(to: retention)
    let result = try await history.editDraftPhoto(draft.id, command: .replaceHero(Data([2])))
    guard case .needsConfirmation(let pending) = result else {
      XCTFail("An available original must be preserved when retaining its bytes fails")
      return
    }
    XCTAssertTrue(pending.isReplacement)
    XCTAssertEqual(draft.session.media, [before])
    XCTAssertEqual(history.session?.snapshot.canUndo, false)
    XCTAssertTrue(history.confirmDraftPhoto(pending))
    XCTAssertEqual(draft.session.media?.first?.imageData, Data([2]))
    XCTAssertEqual(history.session?.snapshot.canUndo, false)
    await history.close()
    XCTAssertFalse(history.confirmDraftPhoto(pending))
  }

  func testBranchCleanupReleasesSharedBytesOnlyAfterTheLastGroupIsGone() async throws {
    let fixture = try HistoryFixture()
    defer { fixture.removeFiles() }
    let drafts = RecipeDrafts(library: fixture.makeDraftLibrary(), store: fixture.draftStore)
    let draft = try XCTUnwrap(drafts.begin())
    let history = try await fixture.openDraftHistory(drafts)
    let shared = Data([10, 20, 30])
    let key = String(RecipeMedia(role: .gallery, imageData: shared).assetName.suffix(64))
    let object = fixture.directory.appendingPathComponent("DraftMedia").appendingPathComponent(key)
    for _ in 0..<2 {
      assertDraftPhotoAccepted(try await history.editDraftPhoto(draft.id, command: .addGallery([shared])))
    }
    assertOrganizationHistoryAccepted(await history.undo())
    assertDraftPhotoAccepted(try await history.editDraftPhoto(draft.id, command: .replaceHero(Data([40]))))
    XCTAssertEqual(try Data(contentsOf: object), shared)
    assertOrganizationHistoryAccepted(await history.undo())
    assertOrganizationHistoryAccepted(await history.undo())
    assertOrganizationHistoryAccepted(await history.redo())
    XCTAssertEqual(draft.session.media?.first?.imageData, shared)
    assertOrganizationHistoryAccepted(await history.undo())
    assertDraftPhotoAccepted(try await history.editDraftPhoto(draft.id, command: .replaceHero(Data([50]))))
    XCTAssertFalse(FileManager.default.fileExists(atPath: object.path))
    XCTAssertEqual(draft.session.media?.first?.imageData, Data([50]))
    await history.close()
  }

  func testConfirmedRemoveWithoutUndoDoesNotEraseEarlierSavedRecipeUndo() async throws {
    let original = RecipeMedia(role: .hero, imageData: Data([12, 19]), accessibilityLabel: "Original")
    let fixture = try HistoryFixture(draft: RecipeDraft(title: "Soup", media: [original]))
    defer { fixture.removeFiles() }
    let drafts = RecipeDrafts(library: fixture.makeDraftLibrary(), store: fixture.draftStore)
    let draft = try XCTUnwrap(drafts.begin(try fixture.recipes.recipe(id: fixture.recipeID)))
    let history = try await fixture.openDraftHistory(drafts)
    assertOrganizationHistoryAccepted(try await history.move([fixture.recipeID], to: fixture.first))
    try Data("blocked retention".utf8).write(to: fixture.directory.appendingPathComponent("DraftMedia"))
    let result = try await history.editDraftPhoto(draft.id, command: .removeHero)
    guard case .needsConfirmation(let pending) = result else {
      XCTFail("Removing an available photo without retention must offer explicit confirmation")
      return
    }
    XCTAssertFalse(pending.isReplacement)
    XCTAssertTrue(history.confirmDraftPhoto(pending))
    XCTAssertEqual(draft.session.media, [])
    assertOrganizationHistoryAccepted(await history.undo())
    XCTAssertNil(try fixture.placement())
    XCTAssertEqual(draft.session.media, [])
    await history.close()
  }
}

extension RecipeDraftPhotoHistoryTests {
  func testDispatchedHeroReplacementWaitsForOriginalOwnerBeforeApplyingTheMediaChange() async throws {
    try await replaceHeroWhileOwnerAdmissionIsClosed(readmitted: true)
  }

  func testRetiringTheSceneLeavesItsWaitingHeroReplacementUnapplied() async throws {
    try await replaceHeroWhileOwnerAdmissionIsClosed(readmitted: false)
  }

  private func replaceHeroWhileOwnerAdmissionIsClosed(readmitted: Bool) async throws {
    let before = RecipeMedia(role: .hero, imageData: Data([1]))
    let fixture = try HistoryFixture(draft: RecipeDraft(title: "Soup", media: [before]))
    defer { fixture.removeFiles() }
    let drafts = RecipeDrafts(library: fixture.makeDraftLibrary(), store: fixture.draftStore)
    let draft = try XCTUnwrap(drafts.begin(try fixture.recipes.recipe(id: fixture.recipeID)))
    let waiting = expectation(description: "The draft photo change waits for the owner")
    var admitted = true
    var resume: CheckedContinuation<Bool, Never>?
    let admission = HistoryOwnerAdmission(isAdmitted: { admitted }, waitForAdmission: {
      await withCheckedContinuation {
        resume = $0
        waiting.fulfill()
      }
    })
    let history = RecipeOrganizationHistory(repository: fixture.repository, drafts: drafts, ownerAdmission: admission)
    try await history.open(scope: fixture.scope, historyURL: fixture.historyURL)
    admitted = false
    let replacement = Task { try await history.editDraftPhoto(draft.id, command: .replaceHero(Data([2]))) }

    await fulfillment(of: [waiting], timeout: 2)
    XCTAssertEqual(draft.session.media, [before])
    admitted = readmitted
    resume?.resume(returning: readmitted)

    let result = try await replacement.value
    if readmitted {
      assertDraftPhotoAccepted(result)
      XCTAssertEqual(draft.session.media?.map(\.imageData), [Data([2])])
      assertOrganizationHistoryAccepted(await history.undo())
    } else {
      if case .unchanged = result {} else { XCTFail("Retired work must leave the original draft alone") }
      XCTAssertFalse(try XCTUnwrap(history.session).status.canUndo)
    }
    XCTAssertEqual(draft.session.media, [before])
    await history.close()
  }
}

private func assertDraftPhotoAccepted(
  _ result: RecipeDraftPhotoResult, file: StaticString = #filePath, line: UInt = #line
) {
  guard case .accepted = result else {
    XCTFail("Expected accepted draft photo edit, got \(result)", file: file, line: line)
    return
  }
}
