// Kitchen Memory
// Copyright © 2026 the Kitchen Memory contributors.
// SPDX-License-Identifier: MIT

import CoreGraphics
import Foundation
import ImageIO
import KitchenKit
import XCTest

@MainActor
final class SessionPhotoTests: XCTestCase {
  func testStagingReopensExactApprovedPayloadAndRetainsItAfterDetachment() throws {
    let fixture = try ProgressHistoryFixture()
    defer { fixture.base.removeFiles() }
    let directory = fixture.base.directory.appendingPathComponent("PendingPhotos")
    let first = SessionPhotoStagingStore(directory: directory)
    let input = try SessionPhotoInput(jpeg: makeSessionPhotoJPEGFixture())
    let staged = try first.stage([input], sessionID: fixture.id, failedSelections: 1, at: Date())
    XCTAssertEqual(staged.phase, .review)
    XCTAssertEqual(staged.failedSelections, 1)
    try first.edit(staged.id, photoID: input.photo.id, caption: " exact ", target: fixture.completed.target)
    try first.approve(staged.id)
    let relaunched = SessionPhotoStagingStore(directory: directory)
    let approved = try XCTUnwrap(relaunched.load().first)
    XCTAssertEqual(approved.intention, staged.intention)
    XCTAssertEqual(approved.phase, .approved)
    let recovered = try XCTUnwrap(relaunched.inputs(for: approved).first)
    XCTAssertEqual(recovered.photo.id, input.photo.id)
    XCTAssertEqual(recovered.photo.caption, " exact ")
    XCTAssertEqual(recovered.photo.target, fixture.completed.target)
    XCTAssertEqual(recovered.jpeg, input.jpeg)
    try relaunched.detach(approved.id)
    XCTAssertEqual(try relaunched.load().first?.phase, .detached)
    XCTAssertEqual(try relaunched.inputs(for: XCTUnwrap(relaunched.load().first)), [recovered])
  }

  func testDelayedBytesDoNotWithholdSealedPhotoMetadataAndContinuationDoesNotCopyAcceptedPhotos() throws {
    let fixture = try ProgressHistoryFixture()
    defer { fixture.base.removeFiles() }
    let input = try SessionPhotoInput(jpeg: makeSessionPhotoJPEGFixture(), caption: "Original caption")
    let intention = SessionFactIntention(id: .init(), sessionID: fixture.id, authoredAt: Date())
    _ = try fixture.sessions.attachPhotos([input], intention: intention)
    _ = try fixture.sessions.perform(.finish(.init(closureID: .init(), sessionID: fixture.id,
      finishedAt: Date(), hasMeaningfulDraft: false)))
    let original = try XCTUnwrap(fixture.repository.evidence(id: fixture.id))
    let isolated = InMemoryCookingSessionRepository()
    try isolated.append(.start(XCTUnwrap(original.roots.first)))
    try isolated.append(.activity(XCTUnwrap(original.facts.first)))
    try isolated.append(.finish(XCTUnwrap(original.closures.first)))
    let reader = CookingSessions(kitchenID: fixture.base.kitchenID, recipeRepository: fixture.base.recipes,
      sessionRepository: isolated)
    XCTAssertNil(try reader.photoBytes(input.photo, sessionID: fixture.id))
    guard case let .session(projected)? = try reader.session(id: fixture.id) else {
      XCTFail("Missing photo bytes must not withhold the finished Session")
      return
    }
    XCTAssertEqual(projected.photos, [input.photo])
    _ = try reader.attachPhotos([input], intention: intention)
    XCTAssertEqual(try reader.photoBytes(input.photo, sessionID: fixture.id), input.jpeg)
    let next = CookingSession.ID()
    _ = try reader.perform(.continueSession(.init(sessionID: next, sourceSessionID: fixture.id, startedAt: Date())))
    guard case let .session(continued)? = try reader.session(id: next) else {
      XCTFail("Expected Continuation")
      return
    }
    XCTAssertTrue(continued.photos.isEmpty)
  }

  func testPhotoRevisionWithdrawalAndFinishKeepAcceptedEvidence() throws {
    let fixture = try ProgressHistoryFixture()
    defer { fixture.base.removeFiles() }
    let image = try makeSessionPhotoJPEGFixture()
    let input = try SessionPhotoInput(jpeg: image, caption: "Original")
    _ = try fixture.sessions.attachPhotos([input],
      intention: .init(id: .init(), sessionID: fixture.id, authoredAt: Date()))
    _ = try fixture.sessions.revisePhoto(input.photo.id, caption: "Revised", target: fixture.completed.target,
      intention: .init(id: .init(), sessionID: fixture.id, authoredAt: Date()))
    let revised = try XCTUnwrap(fixture.session().photos.first)
    XCTAssertEqual(revised.id, input.photo.id)
    XCTAssertEqual(revised.caption, "Revised")
    XCTAssertEqual(revised.target, fixture.completed.target)
    XCTAssertEqual(try fixture.sessions.photoBytes(revised, sessionID: fixture.id), image)
    let other = try SessionPhotoInput(jpeg: image)
    _ = try fixture.sessions.attachPhotos([other],
      intention: .init(id: .init(), sessionID: fixture.id, authoredAt: Date()))
    _ = try fixture.sessions.withdrawPhoto(other.photo.id,
      intention: .init(id: .init(), sessionID: fixture.id, authoredAt: Date()))
    XCTAssertEqual(try fixture.session().photos, [revised])
    XCTAssertEqual(try fixture.sessions.photoBytes(other.photo, sessionID: fixture.id), image)
    _ = try fixture.sessions.perform(.finish(.init(closureID: .init(), sessionID: fixture.id,
      finishedAt: Date(), hasMeaningfulDraft: false)))
    let closed = try fixture.session()
    XCTAssertEqual(closed.lifecycle, .finished)
    XCTAssertEqual(closed.photos, [revised])
    XCTAssertEqual(try fixture.repository.evidence(id: fixture.id)?.closures.first?.projectionFormatVersion,
      ClosedSessionProjectionCodec.photoFormatVersion)
    XCTAssertEqual(try fixture.repository.evidence(id: fixture.id)?.facts.count, 4)
  }

  func testOneBatchRetainsOriginalReferencesAndBytesAfterExactRetry() throws {
    let fixture = try ProgressHistoryFixture()
    defer { fixture.base.removeFiles() }
    let image = try makeSessionPhotoJPEGFixture()
    let first = try SessionPhotoInput(jpeg: image, caption: "  Cafe\u{301}  ", target: fixture.completed.target)
    let second = try SessionPhotoInput(jpeg: image)
    let intention = SessionFactIntention(id: .init(), sessionID: fixture.id, authoredAt: Date())
    _ = try fixture.sessions.attachPhotos([first, second], intention: intention)
    _ = try fixture.sessions.attachPhotos([first, second], intention: intention)
    XCTAssertEqual(try fixture.repository.evidence(id: fixture.id)?.facts.count, 1)
    let projected = try fixture.session()
    XCTAssertEqual(Set(projected.photos.map(\.id)), [first.photo.id, second.photo.id])
    XCTAssertEqual(projected.photos.first(where: { $0.id == first.photo.id })?.target, fixture.completed.target)
    XCTAssertEqual(try fixture.sessions.photoBytes(first.photo, sessionID: fixture.id), image)
    XCTAssertEqual(try fixture.sessions.photoBytes(second.photo, sessionID: fixture.id), image)
  }
}

func makeSessionPhotoJPEGFixture(red: CGFloat = 0.5) throws -> Data {
  let colorSpace = CGColorSpaceCreateDeviceRGB()
  let context = try XCTUnwrap(CGContext(data: nil, width: 1, height: 1, bitsPerComponent: 8,
    bytesPerRow: 4, space: colorSpace, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
  context.setFillColor(red: red, green: 0.25, blue: 0.1, alpha: 1)
  context.fill(CGRect(x: 0, y: 0, width: 1, height: 1))
  let output = NSMutableData()
  let writer = try XCTUnwrap(CGImageDestinationCreateWithData(output, "public.jpeg" as CFString, 1, nil))
  CGImageDestinationAddImage(writer, try XCTUnwrap(context.makeImage()), nil)
  XCTAssertTrue(CGImageDestinationFinalize(writer))
  return output as Data
}
