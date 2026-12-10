// Kitchen Memory
// Copyright © 2026 the Kitchen Memory contributors.
// SPDX-License-Identifier: MIT

import Foundation
import KitchenKit
import UndoKit
import XCTest

@MainActor
final class RecipeDraftPhotoRecoveryBoundaryTests: XCTestCase {
  func testIneffectiveGalleryMoveAndFailedBatchAddDoNotCreateAnUndoOrFallback() async throws {
    let original = RecipeMedia(role: .gallery, assetName: "bundled-loaf")
    let subject = try await DraftCommandFixture.open(RecipeDraft(title: "Bread", media: [original]))
    defer { subject.removeFiles() }
    let ineffective = try await subject.history.editDraftPhoto(subject.draft.id,
      command: .moveGallery(original.id, by: -1))
    guard case .unchanged = ineffective else { XCTFail("A gallery boundary move has no effect"); return }
    let unsuitable = subject.realStore.directory.appendingPathComponent("DraftMedia")
    try Data("not a directory".utf8).write(to: unsuitable)
    let failed = try await subject.history.editDraftPhoto(subject.draft.id,
      command: .addGallery([Data([1, 2]), Data([3, 4])]))
    guard case .retentionFailed = failed else {
      XCTFail("No existing photo is being removed or replaced, so there is no unrecorded fallback")
      return
    }
    XCTAssertEqual(subject.draft.session.media, [original])
    XCTAssertEqual(subject.history.session?.snapshot.canUndo, false)
    await subject.history.close()
  }

  func testUnavailableHeroCanUseMatchingGalleryCopyAndRetiringHistoryLeavesLiveBytes() async throws {
    let exact = Data([3, 8, 21])
    var hero = RecipeMedia(role: .hero, imageData: exact, accessibilityLabel: "Finished loaf")
    hero.imageData = nil
    let subject = try await DraftCommandFixture.open(RecipeDraft(title: "Bread", media: [hero]))
    defer { subject.removeFiles() }
    guard case .accepted = try await subject.history.editDraftPhoto(subject.draft.id, command: .addGallery([exact])),
          case .accepted = try await subject.history.editDraftPhoto(subject.draft.id, command: .removeHero)
    else { XCTFail("Both affected photo actions must be accepted"); return }
    await subject.undo()
    let visible = try XCTUnwrap(subject.draft.session.media?.first { $0.role == .hero })
    XCTAssertEqual(visible.id, hero.id)
    XCTAssertEqual(visible.assetName, hero.assetName)
    XCTAssertEqual(visible.accessibilityLabel, "Finished loaf")
    XCTAssertEqual(visible.imageData, exact)
    await subject.history.close()

    let sceneDirectory = subject.realStore.historyURL.deletingLastPathComponent()
    let objects = sceneDirectory.appendingPathComponent("DraftMedia")
    XCTAssertTrue(FileManager.default.fileExists(atPath: objects.path))
    try RecipeOrganizationHistory.removeRetiredDraftMedia(at: sceneDirectory)
    XCTAssertFalse(FileManager.default.fileExists(atPath: objects.path))
    let recoveredBytes = try subject.realStore.draftStore.load().first?.session.media?.compactMap(\.imageData)
    XCTAssertEqual(recoveredBytes, [exact, exact])
    XCTAssertNil(try subject.realStore.recipes.recipe(id: subject.realStore.recipeID)?.revision.media.first?.imageData)
    do {
      _ = try await subject.history.editDraftPhoto(subject.draft.id, command: .removeHero)
      XCTFail("A closed history must not modify the live draft")
    } catch let failure as RecipeOrganizationHistoryError {
      XCTAssertEqual(failure, .notOpen)
    }
    XCTAssertEqual(subject.draft.session.media?.first { $0.role == .hero }, visible)
  }

  func testGalleryFallbackConsentDoesNotEraseALaterDescriptionCorrection() async throws {
    let photo = RecipeMedia(role: .gallery, imageData: Data([6, 7]), accessibilityLabel: "Original description")
    let subject = try await DraftCommandFixture.open(RecipeDraft(title: "Bread", media: [photo]))
    defer { subject.removeFiles() }
    let unsuitable = subject.realStore.directory.appendingPathComponent("DraftMedia")
    try Data("not a directory".utf8).write(to: unsuitable)
    let result = try await subject.history.editDraftPhoto(subject.draft.id, command: .removeGallery(photo.id))
    guard case .needsConfirmation(let consent) = result else {
      XCTFail("Gallery removal needs explicit consent without a retained copy")
      return
    }
    XCTAssertFalse(consent.isReplacement)
    var newer = subject.draft.session
    newer.setMediaDescription("More precise description", for: photo.id)
    XCTAssertTrue(subject.draft.updateRecipeDetails(from: newer))
    XCTAssertFalse(subject.history.confirmDraftPhoto(consent))
    XCTAssertEqual(subject.draft.session.media, newer.media)
    XCTAssertEqual(subject.history.session?.snapshot.canUndo, false)
    await subject.history.close()
  }

  func testPhotoAdmissionDoesNotCrossAnUnresolvedSavedRecipeDelivery() async throws {
    let realStore = try HistoryFixture(draft: RecipeDraft(title: "Bread"))
    defer { realStore.removeFiles() }
    let drafts = RecipeDrafts(library: realStore.makeDraftLibrary(), store: realStore.draftStore)
    let draft = try XCTUnwrap(drafts.begin())
    let faults = ControlledHistoryRepository(realStore.repository)
    let history = RecipeOrganizationHistory(repository: faults, drafts: drafts)
    try await history.open(scope: realStore.scope, historyURL: realStore.historyURL)
    faults.failNextAcceptance = true
    let uncertain = try await history.move([realStore.recipeID], to: realStore.first)
    guard case .unresolved = uncertain else {
      XCTFail("The injected write failure must leave exact organization delivery unresolved")
      return
    }
    do {
      _ = try await history.editDraftPhoto(draft.id, command: .replaceHero(Data([9, 8])))
      XCTFail("Another history write must not run across the unresolved delivery")
    } catch let failure as RecipeOrganizationHistoryError {
      XCTAssertEqual(failure, .ineligible)
    }
    XCTAssertEqual(draft.session.media, [])
    await history.close()
  }
}
