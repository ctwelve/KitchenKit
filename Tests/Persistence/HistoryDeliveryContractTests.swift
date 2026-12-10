// Kitchen Memory
// Copyright © 2026 the Kitchen Memory contributors.
// SPDX-License-Identifier: MIT

import Foundation
@testable import KitchenKit
import UndoKit
import XCTest

@MainActor
final class HistoryDeliveryContractTests: XCTestCase {
  func testStagedHeroCannotOverwriteAReplacementBeforeDelivery() async throws {
    let fixture = try HistoryFixture()
    defer { fixture.removeFiles() }
    let drafts = RecipeDrafts(library: fixture.makeDraftLibrary(), store: fixture.draftStore)
    let draft = try XCTUnwrap(drafts.begin())
    let host = RecipeDraftHistoryHost(drafts: drafts, scope: fixture.scope,
                                      pendingURL: fixture.directory.appendingPathComponent("pending.json"))
    let request = RecipeDraftHistoryRequest(draftID: draft.id, photo: .addHeroPhoto)
    host.stagedPhotos[request.id] = try XCTUnwrap(RecipeDraftPhotoPreparation(.replaceHero(Data([1])), from: []))
    var corrected = draft.session
    corrected.media = [RecipeMedia(role: .hero, imageData: Data([2]))]
    XCTAssertTrue(draft.updateRecipeDetails(from: corrected))
    let token = HistoryToken(scope: fixture.scope.identity, generation: UUID(), sequence: 1, command: UUID())
    guard case .rejected = await host.apply([(UUID(), request)], context: HistoryOperationContext(token: token))
    else {
      XCTFail("Stale hero admission must be refused")
      return
    }
    XCTAssertEqual(draft.session.media, corrected.media)
    XCTAssertFalse(host.ownsPendingOutcome(for: token))
  }

  func testRetrySameHandlerDeliveryDoesNotAddSecondRowAndRefusesForeignScope() async throws {
    let fixture = try HistoryFixture()
    defer { fixture.removeFiles() }
    let drafts = RecipeDrafts(library: fixture.makeDraftLibrary(), store: fixture.draftStore)
    let draft = try XCTUnwrap(drafts.begin())
    let host = RecipeDraftHistoryHost(drafts: drafts, scope: fixture.scope,
                                      pendingURL: fixture.directory.appendingPathComponent("pending.json"))
    let token = HistoryToken(scope: fixture.scope.identity, generation: UUID(), sequence: 1, command: UUID())
    let context = HistoryOperationContext(token: token)
    let command = RecipeDraftHistoryRequest(draftID: draft.id, command: .addEquipment)
    let commands = [(UUID(), command)]
    guard case .accepted = await host.apply(commands, context: context) else {
      XCTFail("Expected delivery")
      return
    }
    let first = draft.session.equipment
    guard case .accepted = await host.apply(commands, context: context) else {
      XCTFail("Expected the previous delivery receipt")
      return
    }
    XCTAssertEqual(draft.session.equipment, first)
    let foreign = HistoryToken(scope: UUID(), generation: token.generation, sequence: 1, command: UUID())
    guard case .rejected = await host.apply(commands, context: HistoryOperationContext(token: foreign)) else {
      XCTFail("Different scene cannot adopt this draft delivery")
      return
    }
    XCTAssertEqual(draft.session.equipment, first)
  }

  func testNoReceiptAndNoPendingFileProvesNonDeliveryUnlessAnotherFamilyOwnsIt() async throws {
    let fixture = try HistoryFixture()
    defer { fixture.removeFiles() }
    let host = OrganizationHistoryHost(repository: fixture.repository, scope: fixture.scope,
      pendingURL: fixture.directory.appendingPathComponent("pending.json"), sessionAdmission: { _ in true })
    let token = HistoryToken(scope: fixture.scope.identity, generation: UUID(), sequence: 1, command: UUID())
    guard case .rejected = await host.outcome(for: token) else {
      XCTFail("A request that never reached durable preparation cannot have been accepted")
      return
    }
    host.otherFamilyOwnsOutcome = { $0 == token }
    guard case .unresolved = await host.outcome(for: token) else {
      XCTFail("Only the owning history family can decide an outstanding delivery")
      return
    }
  }

  func testBlockedSessionAndMissingPhotoConsentRejectWithoutPublishing() async throws {
    let fixture = try ProgressHistoryFixture()
    defer { fixture.base.removeFiles() }
    let store = SessionPhotoStagingStore(directory: fixture.base.directory.appendingPathComponent("Photos"))
    let item = try SessionPhotoInput(jpeg: makeSessionPhotoJPEGFixture())
    let batch = try store.stage([item], sessionID: fixture.id, failedSelections: 0, at: Date())
    try store.remove(batch.id)
    for allowed in [false, true] {
      let history = RecipeOrganizationHistory(repository: fixture.base.repository, photoStaging: store,
                                               sessionAdmission: { _ in allowed })
      try await history.open(scope: fixture.base.scope, historyURL: fixture.base.historyURL)
      do {
        _ = try await history.photos(fixture.id, operation: .attach(batch))
        XCTFail("Admission and retained consent must both be available")
      } catch {
        XCTAssertEqual(error as? RecipeOrganizationHistoryError, .ineligible)
      }
      await history.close()
    }
    XCTAssertTrue(try fixture.session().photos.isEmpty)
  }
}
