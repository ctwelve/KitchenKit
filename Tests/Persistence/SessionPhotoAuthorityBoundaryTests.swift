// Kitchen Memory
// Copyright © 2026 the Kitchen Memory contributors.
// SPDX-License-Identifier: MIT

import Foundation
import KitchenKit
import XCTest

@MainActor
final class SessionPhotoAuthorityBoundaryTests: XCTestCase {
  func testPhotoRevisionRetryRequiresTheOriginalIdentityAndExactCaption() throws {
    let fixture = try ProgressHistoryFixture()
    defer { fixture.base.removeFiles() }
    let image = try SessionPhotoInput(jpeg: makeSessionPhotoJPEGFixture(), caption: "Before")
    _ = try fixture.sessions.attachPhotos([image], intention: intention(fixture))
    let edit = intention(fixture)
    let caption = "Cafe\u{301}"
    _ = try fixture.sessions.revisePhoto(image.photo.id, caption: caption, target: fixture.completed.target,
      intention: edit)
    let recovered = try fixture.sessions.revisePhoto(image.photo.id, caption: caption, target: fixture.completed.target,
      intention: edit)
    guard case let .accepted(session) = recovered else {
      XCTFail("Exact caption retry must settle the original Fact")
      return
    }
    XCTAssertEqual(session.photos.first?.caption.map { Data($0.utf8) }, Data(caption.utf8))
    XCTAssertThrowsError(try fixture.sessions.revisePhoto(image.photo.id, caption: "Café",
      target: fixture.completed.target, intention: edit)) { error in
      XCTAssertEqual(error as? CookingSessionLogicError, .intentionIdentityCollision)
    }
    XCTAssertThrowsError(try fixture.sessions.revisePhoto(image.photo.id, caption: "Unknown target",
      target: .ingredient(.init()), intention: intention(fixture)))
    _ = try fixture.sessions.perform(.stop(intention(fixture)))
    let refused = try fixture.sessions.withdrawPhoto(image.photo.id, intention: intention(fixture))
    guard case .attention(.commandNotAllowed(lifecycle: .stopped)) = refused else {
      XCTFail("Stopped Sessions cannot accept a new photo withdrawal")
      return
    }
    XCTAssertEqual(try fixture.repository.evidence(id: fixture.id)?.facts.count, 3)
    XCTAssertEqual(try fixture.sessions.photoBytes(image.photo, sessionID: fixture.id), image.jpeg)
  }

  func testConcurrentCaptionAndWithdrawalDoNotSilentlyElectOrMutateThePhoto() throws {
    let fixture = try ProgressHistoryFixture()
    defer { fixture.base.removeFiles() }
    let input = try SessionPhotoInput(jpeg: makeSessionPhotoJPEGFixture(), caption: "Original")
    _ = try fixture.sessions.attachPhotos([input], intention: intention(fixture))
    let remote = try replica(fixture)
    let localEdit = intention(fixture)
    let remoteEdit = intention(fixture)
    _ = try fixture.sessions.revisePhoto(input.photo.id, caption: "In my Kitchen", target: nil, intention: localEdit)
    _ = try remote.service.withdrawPhoto(input.photo.id, intention: remoteEdit)
    let incoming = try XCTUnwrap(remote.repository.evidence(id: fixture.id)?.facts.last)
    try fixture.repository.append(.activity(incoming))
    let projected = try fixture.session()
    XCTAssertTrue(projected.photos.isEmpty)
    guard case let .photo(id, facts, values)? = projected.conflicts.first else {
      XCTFail("Concurrent accepted edits remain a visible conflict")
      return
    }
    XCTAssertEqual(id, input.photo.id)
    XCTAssertEqual(Set(facts), [localEdit.id, remoteEdit.id])
    XCTAssertEqual(values.compactMap { $0?.caption }, ["In my Kitchen"])
    let refusal = try fixture.sessions.revisePhoto(id, caption: "Silent override", target: nil,
      intention: intention(fixture))
    guard case let .attention(.conflicts(conflicts)) = refusal else {
      XCTFail("Ordinary caption edits cannot resolve unreviewed competing changes")
      return
    }
    XCTAssertEqual(conflicts, projected.conflicts)
    XCTAssertEqual(try fixture.repository.evidence(id: fixture.id)?.facts.count, 3)
    XCTAssertEqual(try fixture.sessions.photoBytes(input.photo, sessionID: fixture.id), input.jpeg)
  }

  func testTwoAttachmentsWithOnePhotoIdentityRemainRecoveryInsteadOfAnImplicitReplacement() throws {
    let fixture = try ProgressHistoryFixture()
    defer { fixture.base.removeFiles() }
    let input = try SessionPhotoInput(jpeg: makeSessionPhotoJPEGFixture())
    let first = intention(fixture)
    let second = intention(fixture)
    let remote = try replica(fixture)
    _ = try fixture.sessions.attachPhotos([input], intention: first)
    _ = try remote.service.attachPhotos([input], intention: second)
    try fixture.repository.append(.activity(XCTUnwrap(remote.repository.evidence(id: fixture.id)?.facts.first)))
    guard case let .recovery(recovery) = try fixture.repository.session(id: fixture.id) else {
      XCTFail("Concurrent attachment identity reuse must not elect a Fact by order")
      return
    }
    XCTAssertEqual(recovery.reasons, [.invalidFact])
    let facts = try XCTUnwrap(fixture.repository.evidence(id: fixture.id)?.facts.map(\.id))
    XCTAssertEqual(Set(facts), [first.id, second.id])
  }

  func testIncomingPhotoRevisionCannotSubstituteItsImmutablePayloadCommitment() throws {
    let fixture = try ProgressHistoryFixture()
    defer { fixture.base.removeFiles() }
    let input = try SessionPhotoInput(jpeg: makeSessionPhotoJPEGFixture())
    let initial = intention(fixture)
    _ = try fixture.sessions.attachPhotos([input], intention: initial)
    let replacement = SessionPhoto(id: input.photo.id, digest: Data(repeating: 0, count: 32), caption: "Wrong pixels")
    let photoOperation = SessionPhotoOperation.change([.init(id: input.photo.id, photo: replacement)])
    let payload = try SessionFactPayloadCodec.encode(.sessionPhoto(photoOperation))
    let heads = CausalHeadsCodec.encode([initial.id.rawValue])
    let incoming = SessionFactEvidence(id: .init(), sessionID: fixture.id, kitchenID: fixture.base.kitchenID,
      kind: SessionFact.Kind.sessionPhoto.rawValue, targetSnapshotElementID: nil, authoredAt: Date(),
      causalHeadsFormatVersion: heads.formatVersion, causalHeadsData: heads.data,
      payloadFormatVersion: payload.formatVersion, payloadData: payload.data, payloadDigest: payload.digest)
    try fixture.repository.append(.activity(incoming))
    guard case let .recovery(recovery) = try fixture.repository.session(id: fixture.id) else {
      XCTFail("Matching transport digests don't authorize changing an attachment's pixels")
      return
    }
    XCTAssertEqual(recovery.reasons, [.invalidFact])
    XCTAssertEqual(try fixture.sessions.photoBytes(input.photo, sessionID: fixture.id), input.jpeg)
    XCTAssertNil(try fixture.sessions.photoBytes(replacement, sessionID: fixture.id))
  }

  func testClosureCommitmentRejectsPhotoBytesUnderTheLegacyFormatAndViceVersa() throws {
    let fixture = try ProgressHistoryFixture()
    defer { fixture.base.removeFiles() }
    let before = try ClosedSessionProjectionCodec.encode(ClosedSessionProjection(fixture.session()))
    let input = try SessionPhotoInput(jpeg: makeSessionPhotoJPEGFixture(), caption: " Sealed ")
    _ = try fixture.sessions.attachPhotos([input], intention: intention(fixture))
    let after = try ClosedSessionProjectionCodec.encode(ClosedSessionProjection(fixture.session()))
    XCTAssertEqual(before.formatVersion, ClosedSessionProjectionCodec.formatVersion)
    XCTAssertEqual(after.formatVersion, ClosedSessionProjectionCodec.photoFormatVersion)
    XCTAssertNotEqual(before.digest, after.digest)
    XCTAssertEqual(try ClosedSessionProjectionCodec.decode(formatVersion: after.formatVersion, data: after.data).photos,
      [input.photo])
    for (version, bytes) in [(before.formatVersion, after.data), (after.formatVersion, before.data)] {
      XCTAssertThrowsError(try ClosedSessionProjectionCodec.decode(formatVersion: version, data: bytes)) { error in
        XCTAssertEqual(error as? SessionCodecError, .noncanonicalData)
      }
    }
  }

  private func intention(_ fixture: ProgressHistoryFixture) -> SessionFactIntention {
    .init(id: .init(), sessionID: fixture.id, authoredAt: Date())
  }

  private func replica(_ fixture: ProgressHistoryFixture) throws
    -> (repository: InMemoryCookingSessionRepository, service: CookingSessions) {
    let repository = InMemoryCookingSessionRepository()
    let retained = try XCTUnwrap(fixture.repository.evidence(id: fixture.id))
    try repository.append(.start(XCTUnwrap(retained.roots.first)))
    for fact in retained.facts { try repository.append(.activity(fact)) }
    return (repository, CookingSessions(kitchenID: fixture.base.kitchenID, recipeRepository: fixture.base.recipes,
      sessionRepository: repository))
  }
}
