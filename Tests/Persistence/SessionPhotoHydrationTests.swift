// Kitchen Memory
// Copyright © 2026 the Kitchen Memory contributors.
// SPDX-License-Identifier: MIT

import CoreGraphics
import Foundation
import ImageIO
import KitchenKit
import UndoKit
import XCTest

@MainActor
final class SessionPhotoHydrationTests: XCTestCase {
  func testRemoteMetadataWithMissingBytesCannotBeRestoredByHistory() async throws {
    let fixture = try ProgressHistoryFixture()
    defer { fixture.base.removeFiles() }
    let input = try SessionPhotoInput(jpeg: makeSessionPhotoJPEGFixture(), caption: "Unavailable pixels")
    let intention = SessionFactIntention(id: .init(), sessionID: fixture.id, authoredAt: Date())
    let source = try independentReplica(of: fixture)
    _ = try source.sessions.attachPhotos([input], intention: intention)
    let attach = try XCTUnwrap(source.repository.evidence(id: fixture.id)?.facts.first)
    try fixture.repository.append(.activity(attach))
    XCTAssertEqual(try fixture.session().photos, [input.photo])
    XCTAssertNil(try fixture.sessions.photoBytes(input.photo, sessionID: fixture.id))

    let history = RecipeOrganizationHistory(repository: fixture.base.repository)
    try await history.open(scope: fixture.base.scope, historyURL: fixture.base.historyURL)
    assertOrganizationHistoryAccepted(try await history.photos(fixture.id, operation: .withdraw(input.photo.id)))
    let refused = await history.undo()
    XCTAssertEqual(refused, .rejected)
    XCTAssertFalse(try XCTUnwrap(history.session).status.canRedo)
    XCTAssertTrue(try fixture.session().photos.isEmpty)
    XCTAssertEqual(try fixture.repository.evidence(id: fixture.id)?.facts.count, 2)

    _ = try fixture.sessions.attachPhotos([input], intention: intention)
    XCTAssertEqual(try fixture.sessions.photoBytes(input.photo, sessionID: fixture.id), input.jpeg)
    XCTAssertTrue(try fixture.session().photos.isEmpty)
    XCTAssertEqual(try fixture.repository.evidence(id: fixture.id)?.facts.count, 2)
    await history.close()
  }

  func testRemoteFinishPreservesExactPendingBatchUntilConfirmedContinuationTransfer() throws {
    let fixture = try ProgressHistoryFixture()
    defer { fixture.base.removeFiles() }
    let store = SessionPhotoStagingStore(directory: fixture.base.directory.appendingPathComponent("Pending"))
    let first = try SessionPhotoInput(jpeg: makeSessionPhotoJPEGFixture(), caption: "  Simmer  ",
      target: fixture.completed.target)
    let second = try SessionPhotoInput(jpeg: first.jpeg, caption: "Overall")
    let batch = try store.stage([first, second], sessionID: fixture.id, failedSelections: 1, at: Date())
    let unrelated = try independentReplica(of: fixture)
    guard case let .session(unrelatedSession) = try unrelated.repository.session(id: fixture.id) else {
      XCTFail("Expected unrelated active session")
      return
    }
    XCTAssertThrowsError(try store.transfer(batch.id, into: unrelatedSession, at: Date()))
    try store.approve(batch.id)
    _ = try fixture.sessions.perform(.finish(.init(closureID: .init(), sessionID: fixture.id,
      finishedAt: Date(), hasMeaningfulDraft: false)))
    let result = try fixture.sessions.attachPhotos(try store.inputs(for: batch), intention: batch.intention)
    guard case .attention(.commandNotAllowed(lifecycle: .finished)) = result else {
      XCTFail("Finish must win before pending local acceptance")
      return
    }
    try store.detach(batch.id)
    XCTAssertEqual(try store.inputs(for: XCTUnwrap(store.load().first)), [first, second])

    let next = CookingSession.ID()
    guard case let .accepted(continuation) = try fixture.sessions.perform(.continueSession(.init(sessionID: next,
      sourceSessionID: fixture.id, startedAt: Date()))) else {
      XCTFail("Expected an accepted Continuation")
      return
    }
    XCTAssertTrue(continuation.photos.isEmpty)
    try store.transfer(batch.id, into: continuation, at: Date())
    let moved = try XCTUnwrap(store.load().first)
    XCTAssertNotEqual(moved.id, batch.id)
    XCTAssertEqual(moved.sessionID, next)
    XCTAssertEqual(moved.phase, .review)
    XCTAssertEqual(moved.failedSelections, 1)
    XCTAssertEqual(moved.photos.map(\.id), [first.photo.id, second.photo.id])
    XCTAssertEqual(moved.photos.map(\.sourceSessionID), [fixture.id, fixture.id])
    let mapping = try XCTUnwrap(continuation.snapshot.continuationBaseline?.targetMappings.first {
      $0.sourceTarget == fixture.completed.target
    })
    XCTAssertEqual(moved.photos.map(\.target), [mapping.target, nil])
    XCTAssertEqual(try store.inputs(for: moved).map(\.jpeg), [first.jpeg, second.jpeg])
    _ = try fixture.sessions.attachPhotos(try store.inputs(for: moved), intention: moved.intention)
    XCTAssertTrue(try fixture.session().photos.isEmpty)
    XCTAssertEqual(try fixture.sessions.photoBytes(moved.photos[0], sessionID: next), first.jpeg)
    XCTAssertNil(try fixture.sessions.photoBytes(moved.photos[0], sessionID: fixture.id))
  }

  func testStagedByteLossNeverPublishesPartOfTheConsentedBatch() async throws {
    let fixture = try ProgressHistoryFixture()
    defer { fixture.base.removeFiles() }
    let directory = fixture.base.directory.appendingPathComponent("PhotoStage")
    let store = SessionPhotoStagingStore(directory: directory)
    let jpeg = try makeSessionPhotoJPEGFixture()
    let first = try SessionPhotoInput(jpeg: jpeg)
    let second = try SessionPhotoInput(jpeg: jpeg)
    let batch = try store.stage([first, second], sessionID: fixture.id, failedSelections: 0, at: Date())
    let fields = try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
    let target = try XCTUnwrap(fields.first {
      $0.deletingPathExtension().lastPathComponent == second.photo.id.rawValue.uuidString
    })
    try Data("unreadable image".utf8).write(to: target, options: .atomic)
    XCTAssertThrowsError(try store.inputs(for: batch))
    let history = RecipeOrganizationHistory(repository: fixture.base.repository, photoStaging: store)
    try await history.open(scope: fixture.base.scope, historyURL: fixture.base.historyURL)
    let attempt = try await history.photos(fixture.id, operation: .attach(batch))
    if case .accepted = attempt { XCTFail("A consented batch is indivisible") }
    XCTAssertTrue(try fixture.session().photos.isEmpty)
    XCTAssertEqual(try fixture.repository.evidence(id: fixture.id)?.facts.count, 0)
    XCTAssertEqual(try store.load(), [batch])
    try jpeg.write(to: target, options: .atomic)
    XCTAssertEqual(try store.inputs(for: batch), [first, second])
    await history.close()
    try await history.open(scope: fixture.base.scope, historyURL: fixture.base.historyURL)
    XCTAssertEqual(history.pendingSessionID, fixture.id)
    _ = try await history.retryPending()
    XCTAssertNil(history.pendingSessionID)
    XCTAssertEqual(Set(try fixture.session().photos.map(\.id)), [first.photo.id, second.photo.id])
    XCTAssertTrue(try store.load().isEmpty)
    XCTAssertEqual(try fixture.repository.evidence(id: fixture.id)?.facts.count, 1)
    await history.close()
  }

  func testPhotoProcessingDropsLocationAndExifAndRejectsInvalidInput() throws {
    let input = try makeSessionPhotoJPEGFixture()
    let source = try XCTUnwrap(CGImageSourceCreateWithData(input as CFData, nil))
    let image = try XCTUnwrap(CGImageSourceCreateImageAtIndex(source, 0, nil))
    let buffer = NSMutableData()
    let writer = try XCTUnwrap(CGImageDestinationCreateWithData(buffer, "public.jpeg" as CFString, 1, nil))
    let metadata: [CFString: Any] = [
      kCGImagePropertyGPSDictionary: [kCGImagePropertyGPSLatitude: 48.0, kCGImagePropertyGPSLongitude: 11.0],
      kCGImagePropertyExifDictionary: [kCGImagePropertyExifDateTimeOriginal: "2025:02:03 04:05:06"],
    ]
    CGImageDestinationAddImage(writer, image, metadata as CFDictionary)
    XCTAssertTrue(CGImageDestinationFinalize(writer))
    let privateSource = try XCTUnwrap(CGImageSourceCreateWithData(buffer, nil))
    let original = try XCTUnwrap(CGImageSourceCopyPropertiesAtIndex(privateSource, 0, nil) as NSDictionary?)
    XCTAssertNotNil(original[kCGImagePropertyGPSDictionary])
    XCTAssertNotNil(original[kCGImagePropertyExifDictionary])

    let prepared = try PrivatePhotoProcessing.normalizedJPEG(buffer as Data)
    let encoded = try XCTUnwrap(CGImageSourceCreateWithData(prepared as CFData, nil))
    let properties = try XCTUnwrap(CGImageSourceCopyPropertiesAtIndex(encoded, 0, nil) as NSDictionary?)
    XCTAssertNil(properties[kCGImagePropertyGPSDictionary])
    let exif = properties[kCGImagePropertyExifDictionary] as? NSDictionary
    XCTAssertNil(exif?[kCGImagePropertyExifDateTimeOriginal])
    XCTAssertNoThrow(try SessionPhotoInput(jpeg: prepared))
    XCTAssertThrowsError(try PrivatePhotoProcessing.normalizedJPEG(Data()))
    XCTAssertThrowsError(try PrivatePhotoProcessing.normalizedJPEG(Data("not an image".utf8)))
    XCTAssertThrowsError(try PrivatePhotoProcessing.normalizedJPEG(
      Data(count: PrivatePhotoProcessing.maximumInputBytes + 1)))
  }

  private func independentReplica(of fixture: ProgressHistoryFixture) throws
    -> (repository: InMemoryCookingSessionRepository, sessions: CookingSessions) {
    let repository = InMemoryCookingSessionRepository()
    let root = try XCTUnwrap(fixture.repository.evidence(id: fixture.id)?.roots.first)
    try repository.append(.start(root))
    return (repository, CookingSessions(kitchenID: fixture.base.kitchenID, recipeRepository: fixture.base.recipes,
      sessionRepository: repository))
  }
}
