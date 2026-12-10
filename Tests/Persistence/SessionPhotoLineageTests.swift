// Kitchen Memory
// Copyright © 2026 the Kitchen Memory contributors.
// SPDX-License-Identifier: MIT

import Foundation
import KitchenKit
import XCTest

@MainActor
final class SessionPhotoLineageTests: XCTestCase {
  func testIncomingPhotoFactWithUnrelatedSourceRemainsRecoveryEvidence() throws {
    let fixture = try ProgressHistoryFixture()
    defer { fixture.base.removeFiles() }
    let input = try SessionPhotoInput(jpeg: makeSessionPhotoJPEGFixture(), sourceSessionID: .init())
    let payload = try SessionFactPayloadCodec.encode(.sessionPhoto(.attach([input.photo])))
    let heads = CausalHeadsCodec.encode([fixture.id.rawValue])
    let fact = SessionFactEvidence(id: .init(), sessionID: fixture.id, kitchenID: fixture.base.kitchenID,
      kind: SessionFact.Kind.sessionPhoto.rawValue, targetSnapshotElementID: nil, authoredAt: Date(),
      causalHeadsFormatVersion: heads.formatVersion, causalHeadsData: heads.data,
      payloadFormatVersion: payload.formatVersion, payloadData: payload.data, payloadDigest: payload.digest)
    try fixture.repository.append(.activity(fact))
    guard case let .recovery(recovery) = try fixture.repository.session(id: fixture.id) else {
      XCTFail("A valid payload digest cannot authorize unrelated photo lineage")
      return
    }
    XCTAssertEqual(recovery.reasons, [.invalidFact])
    XCTAssertEqual(try fixture.repository.evidence(id: fixture.id)?.facts, [fact])
  }

  func testAnAttachmentCanOnlyClaimItsOwnContinuationSource() throws {
    let fixture = try ProgressHistoryFixture()
    defer { fixture.base.removeFiles() }
    let jpeg = try makeSessionPhotoJPEGFixture()
    let wrongSource = CookingSession.ID()
    let unrelated = try SessionPhotoInput(jpeg: jpeg, sourceSessionID: wrongSource)
    let first = SessionFactIntention(id: .init(), sessionID: fixture.id, authoredAt: Date())
    XCTAssertThrowsError(try fixture.sessions.attachPhotos([unrelated], intention: first))
    XCTAssertTrue(try fixture.session().photos.isEmpty)
    XCTAssertEqual(try fixture.repository.evidence(id: fixture.id)?.facts.count, 0)

    _ = try fixture.sessions.perform(.finish(.init(closureID: .init(), sessionID: fixture.id,
      finishedAt: Date(), hasMeaningfulDraft: false)))
    let continuationID = CookingSession.ID()
    _ = try fixture.sessions.perform(.continueSession(.init(sessionID: continuationID,
      sourceSessionID: fixture.id, startedAt: Date())))
    let next = SessionFactIntention(id: .init(), sessionID: continuationID, authoredAt: Date())
    XCTAssertThrowsError(try fixture.sessions.attachPhotos([unrelated], intention: next))
    XCTAssertEqual(try fixture.repository.evidence(id: continuationID)?.facts.count, 0)
    let transferred = try SessionPhotoInput(jpeg: jpeg, sourceSessionID: fixture.id)
    guard case let .accepted(session) = try fixture.sessions.attachPhotos([transferred], intention: next) else {
      XCTFail("The verified parent Session is a valid photo source")
      return
    }
    XCTAssertEqual(session.photos, [transferred.photo])
  }
}
