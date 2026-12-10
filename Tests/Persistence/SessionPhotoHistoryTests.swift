// Kitchen Memory
// Copyright © 2026 the Kitchen Memory contributors.
// SPDX-License-Identifier: MIT

import Foundation
import KitchenKit
import UndoKit
import XCTest

@MainActor
final class SessionPhotoHistoryTests: XCTestCase {
  func testCaptionObserverIsPreparedBeforeAcceptanceAndOutlivesItsSidecar() async throws {
    let fixture = try ProgressHistoryFixture()
    defer { fixture.base.removeFiles() }
    let input = try SessionPhotoInput(jpeg: makeSessionPhotoJPEGFixture(), caption: "Before")
    _ = try fixture.sessions.attachPhotos([input], intention: .init(id: .init(),
      sessionID: fixture.id, authoredAt: Date()))
    let history = RecipeOrganizationHistory(repository: fixture.base.repository)
    try await history.open(scope: fixture.base.scope, historyURL: fixture.base.historyURL)
    var recorded: (@MainActor () throws -> Bool?)?
    let edit = SessionPhotoHistoryOperation.changeCaption(input.photo.id, from: "Before", replacement: "Saved")
    let result = try await history.photos(fixture.id, operation: edit, preparedEdit: { lookup in
      recorded = lookup
      do {
        let outcome = try lookup()
        let photos = try fixture.session().photos
        XCTAssertNil(outcome)
        XCTAssertEqual(photos, [input.photo])
      } catch {
        XCTFail("Could not read the prepared edit before authority: \(error)")
      }
    })
    assertOrganizationHistoryAccepted(result)
    XCTAssertNil(history.pendingSessionID)
    let lookup = try XCTUnwrap(recorded)
    await history.close()

    XCTAssertTrue(try XCTUnwrap(lookup()))
    XCTAssertEqual(try fixture.session().photos.first?.caption, "Saved")
  }

  func testStoppedCookMustResumeBeforeResolvingTwoVersionsByWithdrawal() throws {
    let fixture = try ProgressHistoryFixture()
    defer { fixture.base.removeFiles() }
    let photo = try SessionPhotoInput(jpeg: makeSessionPhotoJPEGFixture(), caption: "Original")
    let attachment = SessionFactIntention(id: .init(), sessionID: fixture.id, authoredAt: Date())
    _ = try fixture.sessions.attachPhotos([photo], intention: attachment)
    let variants = try ["First caption", "Second caption"].map { caption in
      var revision = photo.photo
      revision.caption = caption
      return try concurrentPhotoFact(.init(id: revision.id, photo: revision), fixture: fixture, after: attachment.id)
    }
    for fact in variants { try fixture.repository.append(.activity(fact)) }
    let heads = CausalHeadsCodec.encode([attachment.id.rawValue])
    for value: SessionOutcome.CoarseValue in [.great, .unsuccessful] {
      let payload = try SessionFactPayloadCodec.encode(.sessionOutcome(.set(.coarse(value))))
      try fixture.repository.append(.activity(.init(id: .init(), sessionID: fixture.id,
        kitchenID: fixture.base.kitchenID, kind: SessionFact.Kind.sessionOutcome.rawValue,
        targetSnapshotElementID: nil, authoredAt: Date(), causalHeadsFormatVersion: heads.formatVersion,
        causalHeadsData: heads.data, payloadFormatVersion: payload.formatVersion, payloadData: payload.data,
        payloadDigest: payload.digest)))
    }
    let outcomeConflicts = try fixture.session().conflicts.filter {
      if case .outcome = $0 { return true }
      return false
    }
    XCTAssertEqual(outcomeConflicts.count, 1)
    let attempt = SessionFactIntention(id: .init(), sessionID: fixture.id, authoredAt: Date())
    let withdrawal = SessionPhotoConflictResolution(replacement: .init(id: photo.photo.id, photo: nil),
      observedFactIDs: variants.map(\.id))
    let command = CookingSessionIntention.resolvePhotoConflict(attempt, withdrawal)

    _ = try fixture.sessions.perform(.stop(.init(id: .init(), sessionID: fixture.id, authoredAt: Date())))
    XCTAssertEqual(try fixture.sessions.perform(command), .attention(.commandNotAllowed(lifecycle: .stopped)))
    _ = try fixture.sessions.perform(.resume(.init(id: .init(), sessionID: fixture.id, authoredAt: Date())))
    XCTAssertEqual(try fixture.repository.evidence(id: fixture.id)?.facts.count, 7)
    guard case let .accepted(resolved) = try fixture.sessions.perform(command) else {
      XCTFail("Expected the explicitly reviewed withdrawal")
      return
    }
    XCTAssertEqual(resolved.conflicts, outcomeConflicts)
    XCTAssertTrue(resolved.photos.isEmpty)
    XCTAssertEqual(try fixture.sessions.photoBytes(photo.photo, sessionID: fixture.id), photo.jpeg)
    XCTAssertEqual(try fixture.repository.evidence(id: fixture.id)?.facts.count, 8)
  }

  func testPhotoResolutionCannotClaimARevisionOutsideItsCausalCone() throws {
    let fixture = try ProgressHistoryFixture()
    defer { fixture.base.removeFiles() }
    let input = try SessionPhotoInput(jpeg: makeSessionPhotoJPEGFixture())
    let attach = SessionFactIntention(id: .init(), sessionID: fixture.id, authoredAt: Date())
    _ = try fixture.sessions.attachPhotos([input], intention: attach)
    var captioned = input.photo
    captioned.caption = "Reviewed caption"
    let present = SessionPhotoReplacement(id: input.photo.id, photo: captioned)
    let absent = SessionPhotoReplacement(id: input.photo.id, photo: nil)
    let left = try concurrentPhotoFact(present, fixture: fixture, after: attach.id)
    let right = try concurrentPhotoFact(absent, fixture: fixture, after: attach.id)
    try fixture.repository.append(.activity(left))
    try fixture.repository.append(.activity(right))
    let resolution = SessionPhotoConflictResolution(replacement: present, observedFactIDs: [left.id, right.id])
    let heads = CausalHeadsCodec.encode([left.id.rawValue])
    let payload = try SessionFactPayloadCodec.encode(.sessionPhoto(.resolve(resolution)))
    var evidence = try XCTUnwrap(fixture.repository.evidence(id: fixture.id))
    evidence.facts.append(.init(id: .init(), sessionID: fixture.id, kitchenID: fixture.base.kitchenID,
      kind: SessionFact.Kind.sessionPhoto.rawValue, targetSnapshotElementID: nil, authoredAt: Date(),
      causalHeadsFormatVersion: heads.formatVersion, causalHeadsData: heads.data,
      payloadFormatVersion: payload.formatVersion, payloadData: payload.data, payloadDigest: payload.digest))

    guard case let .recovery(recovery) = SessionEvidenceProjector.project(evidence) else {
      XCTFail("A resolution cannot claim to have reviewed a fact outside its causal history")
      return
    }
    XCTAssertEqual(recovery.reasons, [.invalidFact])
  }

  func testPhotoResolutionRequiresTheExactCompetingFrontierAndPreservesFactAndByteOwnership() async throws {
    let fixture = try ProgressHistoryFixture()
    defer { fixture.base.removeFiles() }
    let input = try SessionPhotoInput(jpeg: makeSessionPhotoJPEGFixture(), caption: "Original")
    let attachment = SessionFactIntention(id: .init(), sessionID: fixture.id, authoredAt: Date())
    _ = try fixture.sessions.attachPhotos([input], intention: attachment)
    let history = RecipeOrganizationHistory(repository: fixture.base.repository)
    try await history.open(scope: fixture.base.scope, historyURL: fixture.base.historyURL)
    assertOrganizationHistoryAccepted(try await history.progress(fixture.id, to: fixture.completed))
    let photoID = input.photo.id
    var chosen = input.photo
    chosen.caption = "First version"
    let revision = try concurrentPhotoFact(.init(id: photoID, photo: chosen), fixture: fixture, after: attachment.id)
    let withdrawn = try concurrentPhotoFact(.init(id: photoID, photo: nil), fixture: fixture, after: attachment.id)
    try fixture.repository.append(.activity(revision))
    try fixture.repository.append(.activity(withdrawn))
    let firstFrontier = SessionPhotoConflictResolution(replacement: .init(id: photoID, photo: chosen),
      observedFactIDs: [revision.id, withdrawn.id])
    XCTAssertTrue(try fixture.session().photos.isEmpty)

    var other = input.photo
    other.target = fixture.completed.target
    let retarget = try concurrentPhotoFact(.init(id: photoID, photo: other), fixture: fixture, after: attachment.id)
    try fixture.repository.append(.activity(retarget))
    let resolution = SessionFactIntention(id: .init(), sessionID: fixture.id, authoredAt: Date())
    XCTAssertEqual(try fixture.sessions.perform(.resolvePhotoConflict(resolution, firstFrontier)),
      .attention(.photoConflictConsentChanged))
    XCTAssertEqual(try fixture.repository.evidence(id: fixture.id)?.facts.count, 5)

    let reviewed = SessionPhotoConflictResolution(replacement: .init(id: photoID, photo: chosen),
      observedFactIDs: [retarget.id, revision.id, withdrawn.id])
    let accepted = try fixture.sessions.perform(.resolvePhotoConflict(resolution, reviewed))
    XCTAssertEqual(try fixture.sessions.perform(.resolvePhotoConflict(resolution, reviewed)), accepted)
    XCTAssertEqual(try fixture.session().photos, [chosen])
    XCTAssertTrue(try fixture.session().conflicts.isEmpty)
    XCTAssertEqual(try fixture.sessions.photoBytes(chosen, sessionID: fixture.id), input.jpeg)
    let evidence = try XCTUnwrap(fixture.repository.evidence(id: fixture.id))
    XCTAssertEqual(evidence.facts.count, 6)
    XCTAssertTrue([revision, withdrawn, retarget].allSatisfy { evidence.facts.contains($0) })
    _ = await history.reconcile()
    XCTAssertFalse(try XCTUnwrap(history.session).status.canUndo)
    XCTAssertFalse(try XCTUnwrap(history.session).status.canRedo)
    await history.close()
  }

  func testIndependentPhotoEditsPreserveOtherFieldsAndRequireObservedFieldConsent() async throws {
    let fixture = try ProgressHistoryFixture()
    defer { fixture.base.removeFiles() }
    let original = try SessionPhotoInput(jpeg: makeSessionPhotoJPEGFixture(), caption: "Original")
    _ = try fixture.sessions.attachPhotos([original], intention: .init(id: .init(),
      sessionID: fixture.id, authoredAt: Date()))
    let history = RecipeOrganizationHistory(repository: fixture.base.repository)
    try await history.open(scope: fixture.base.scope, historyURL: fixture.base.historyURL)
    let id = original.photo.id
    let target = fixture.completed.target
    let retarget = SessionPhotoHistoryOperation.changeTarget(id, from: nil, replacement: target)
    let save = SessionPhotoHistoryOperation.changeCaption(id, from: "Original", replacement: "Saved")
    assertOrganizationHistoryAccepted(try await history.photos(fixture.id, operation: retarget))
    assertOrganizationHistoryAccepted(try await history.photos(fixture.id, operation: save))
    XCTAssertEqual(try fixture.session().photos.first?.caption, "Saved")
    XCTAssertEqual(try fixture.session().photos.first?.target, target)

    let secondRetarget = SessionPhotoHistoryOperation.changeTarget(id, from: target, replacement: nil)
    assertOrganizationHistoryAccepted(try await history.photos(fixture.id,
      operation: .changeCaption(id, from: "Saved", replacement: "Later")))
    assertOrganizationHistoryAccepted(try await history.photos(fixture.id, operation: secondRetarget))
    XCTAssertEqual(try fixture.session().photos.first?.caption, "Later")
    XCTAssertNil(try fixture.session().photos.first?.target)

    for stale in [save, secondRetarget] {
      do {
        _ = try await history.photos(fixture.id, operation: stale)
        XCTFail("An unseen field change requires new consent")
      } catch let error as RecipeOrganizationHistoryError {
        XCTAssertEqual(error, .photoMetadataConsentChanged)
      }
    }
    XCTAssertEqual(try fixture.repository.evidence(id: fixture.id)?.facts.count, 5)
    await history.close()
  }

  func testLostReplyUsesReceiptBeforeRemovingTheStagedBatch() async throws {
    let fixture = try ProgressHistoryFixture()
    defer { fixture.base.removeFiles() }
    let boundary = ControlledHistoryRepository(fixture.base.repository)
    let store = SessionPhotoStagingStore(directory: fixture.base.directory.appendingPathComponent("PhotoStage"))
    let initial = try SessionPhotoInput(jpeg: makeSessionPhotoJPEGFixture(), caption: "Recipe correction")
    let batch = try store.stage([initial], sessionID: fixture.id, failedSelections: 1, at: Date())
    let history = RecipeOrganizationHistory(repository: boundary, photoStaging: store)
    try await history.open(scope: fixture.base.scope, historyURL: fixture.base.historyURL)
    boundary.loseNextReply = true
    boundary.withholdReceipts = true
    var captured: RecipeOrganizationHistory.SessionEditOutcome?
    let unresolved = try await history.photos(fixture.id, operation: .attach(batch), preparedEdit: { captured = $0 })
    guard case .unresolved = unresolved else {
      XCTFail("The acceptance reply was lost")
      return
    }
    XCTAssertEqual(try store.load(), [batch])
    XCTAssertEqual(try fixture.repository.evidence(id: fixture.id)?.facts.count, 1)
    let outcome = try XCTUnwrap(captured)
    XCTAssertNil(try outcome())
    await history.close()
    boundary.withholdReceipts = false
    try await history.open(scope: fixture.base.scope, historyURL: fixture.base.historyURL)
    XCTAssertEqual(try outcome(), true)
    XCTAssertTrue(try store.load().isEmpty)
    XCTAssertEqual(try fixture.repository.evidence(id: fixture.id)?.facts.count, 1)
    XCTAssertEqual(try fixture.session().photos, [initial.photo])
    assertOrganizationHistoryAccepted(await history.undo())
    XCTAssertTrue(try fixture.session().photos.isEmpty)
    await history.close()
  }

  func testExternalPhotoCaptionRetiresEarlierInterleavedHistoryWithoutOverwritingItsChange() async throws {
    let fixture = try ProgressHistoryFixture()
    defer { fixture.base.removeFiles() }
    let store = SessionPhotoStagingStore(directory: fixture.base.directory.appendingPathComponent("PhotoStage"))
    let input = try SessionPhotoInput(jpeg: makeSessionPhotoJPEGFixture(), caption: "Original")
    let batch = try store.stage([input], sessionID: fixture.id, failedSelections: 0, at: Date())
    let history = RecipeOrganizationHistory(repository: fixture.base.repository, photoStaging: store)
    try await history.open(scope: fixture.base.scope, historyURL: fixture.base.historyURL)
    assertOrganizationHistoryAccepted(try await history.photos(fixture.id, operation: .attach(batch)))
    assertOrganizationHistoryAccepted(try await history.progress(fixture.id, to: fixture.completed))
    assertOrganizationHistoryAccepted(try await history.photos(fixture.id,
      operation: .revise(input.photo.id, caption: "In this scene", target: nil)))
    _ = try fixture.sessions.revisePhoto(input.photo.id, caption: "On another device", target: nil,
      intention: .init(id: .init(), sessionID: fixture.id, authoredAt: Date()))
    let refused = await history.undo()
    XCTAssertEqual(refused, .rejected)
    XCTAssertFalse(try XCTUnwrap(history.session).status.canRedo)
    XCTAssertEqual(try fixture.session().photos.first?.caption, "On another device")
    XCTAssertEqual(try fixture.progress(), .instruction(.completed))
    await history.close()
  }

  func testBatchOwnsOneGroupAndRecoversExactOwnersAcrossReopen() async throws {
    let fixture = try ProgressHistoryFixture()
    defer { fixture.base.removeFiles() }
    let store = SessionPhotoStagingStore(directory: fixture.base.directory.appendingPathComponent("PhotoStage"))
    let jpeg = try makeSessionPhotoJPEGFixture()
    let first = try SessionPhotoInput(jpeg: jpeg, caption: "  Café  ", target: fixture.completed.target)
    let second = try SessionPhotoInput(jpeg: jpeg)
    let batch = try store.stage([first, second], sessionID: fixture.id, failedSelections: 0, at: Date())
    let history = RecipeOrganizationHistory(repository: fixture.base.repository, photoStaging: store)
    try await history.open(scope: fixture.base.scope, historyURL: fixture.base.historyURL)
    assertOrganizationHistoryAccepted(try await history.photos(fixture.id, operation: .attach(batch)))
    XCTAssertTrue(history.withheldActions(editingPhotoSession: fixture.id, editingPhoto: second.photo.id).undo)
    XCTAssertFalse(history.withheldActions(editingPhotoSession: fixture.id, editingPhoto: .init()).undo)
    XCTAssertFalse(history.withheldActions(editingPhotoSession: .init(), editingPhoto: first.photo.id).undo)
    assertOrganizationHistoryAccepted(try await history.photos(fixture.id,
      operation: .revise(first.photo.id, caption: "Changed", target: nil)))
    assertOrganizationHistoryAccepted(await history.undo())
    XCTAssertEqual(Set(try fixture.session().photos.map(\.id)), [first.photo.id, second.photo.id])
    assertOrganizationHistoryAccepted(await history.undo())
    XCTAssertTrue(try fixture.session().photos.isEmpty)
    XCTAssertEqual(try fixture.repository.evidence(id: fixture.id)?.facts.count, 4)
    await history.close()
    try await history.open(scope: fixture.base.scope, historyURL: fixture.base.historyURL)
    assertOrganizationHistoryAccepted(await history.redo())
    XCTAssertTrue(try fixture.session().photos.contains(first.photo))
    XCTAssertEqual(try fixture.sessions.photoBytes(first.photo, sessionID: fixture.id), jpeg)
    XCTAssertEqual(try fixture.sessions.photoBytes(second.photo, sessionID: fixture.id), jpeg)
    assertOrganizationHistoryAccepted(await history.redo())
    XCTAssertEqual(try fixture.session().photos.first { $0.id == first.photo.id }?.caption, "Changed")
    await history.close()
  }
}

@MainActor
private func concurrentPhotoFact(_ replacement: SessionPhotoReplacement, fixture: ProgressHistoryFixture,
                                 after attachment: SessionFact.ID) throws -> SessionFactEvidence {
  let heads = CausalHeadsCodec.encode([attachment.rawValue])
  let payload = try SessionFactPayloadCodec.encode(.sessionPhoto(.change([replacement])))
  return .init(id: .init(), sessionID: fixture.id, kitchenID: fixture.base.kitchenID,
    kind: SessionFact.Kind.sessionPhoto.rawValue, targetSnapshotElementID: nil, authoredAt: Date(),
    causalHeadsFormatVersion: heads.formatVersion, causalHeadsData: heads.data,
    payloadFormatVersion: payload.formatVersion, payloadData: payload.data, payloadDigest: payload.digest)
}

extension ControlledHistoryRepository: SessionPhotoHistoryRepository {
  func prepareHistoryPhoto(_ sessionID: CookingSession.ID, operation: SessionPhotoHistoryOperation,
                           in scope: RecipeOrganizationHistoryScope) throws -> RecipeOrganizationHistoryChange? {
    try base.prepareHistoryPhoto(sessionID, operation: operation, in: scope)
  }

  func acceptPhotoHistory(_ delivery: RecipeOrganizationHistoryDelivery, inputs: [SessionPhotoInput])
    throws -> RecipeOrganizationHistoryReceipt {
    let receipt = try base.acceptPhotoHistory(delivery, inputs: inputs)
    if loseNextReply { loseNextReply = false; throw CocoaError(.fileReadUnknown) }
    return receipt
  }
}
