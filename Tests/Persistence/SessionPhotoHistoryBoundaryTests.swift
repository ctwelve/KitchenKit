// Kitchen Memory
// Copyright © 2026 the Kitchen Memory contributors.
// SPDX-License-Identifier: MIT

import Foundation
import KitchenKit
import UndoKit
import XCTest

@MainActor
final class SessionPhotoHistoryBoundaryTests: XCTestCase {
  func testFrozenAttachRejectsMalformedReplacementAndNonmatchingBatchBeforeAnyWrite() async throws {
    let fixture = try ProgressHistoryFixture()
    defer { fixture.base.removeFiles() }
    let store = SessionPhotoStagingStore(directory: fixture.base.directory.appendingPathComponent("PhotoStage"))
    let jpeg = try makeSessionPhotoJPEGFixture()
    let first = try SessionPhotoInput(jpeg: jpeg, caption: "First")
    let second = try SessionPhotoInput(jpeg: jpeg, caption: "Second")
    let batch = try store.stage([first, second], sessionID: fixture.id, failedSelections: 0, at: Date())
    let repo = fixture.base.repository
    let scope = fixture.base.scope
    let history = RecipeOrganizationHistory(repository: repo, photoStaging: store)
    try await history.open(scope: scope, historyURL: fixture.base.historyURL)
    let token = try historyToken(history)
    let original = try XCTUnwrap(repo.prepareHistoryPhoto(fixture.id, operation: .attach(batch), in: scope))
    let malformed = try droppingPreviousPhotoReplacements(original)
    let wrong = try repo.prepareHistoryDelivery(malformed, memberID: UUID(), token: token, in: scope)
    XCTAssertThrowsError(try repo.acceptPhotoHistory(wrong, inputs: [first, second])) { error in
      XCTAssertEqual(error as? RecipeOrganizationHistoryError, .invalidEvidence)
    }
    let retained = try repo.prepareHistoryDelivery(original, memberID: UUID(), token: token, in: scope)
    for inputs in [[first], [second, first]] {
      XCTAssertThrowsError(try repo.acceptPhotoHistory(retained, inputs: inputs)) { error in
        XCTAssertEqual(error as? RecipeOrganizationHistoryError, .invalidEvidence)
      }
      XCTAssertTrue(try fixture.session().photos.isEmpty)
      XCTAssertNil(try repo.historyReceipt(for: token, in: scope))
    }
    _ = try repo.acceptPhotoHistory(retained, inputs: [first, second])
    XCTAssertEqual(Set(try fixture.session().photos.map(\.id)), [first.photo.id, second.photo.id])
    XCTAssertEqual(try fixture.sessions.photoBytes(first.photo, sessionID: fixture.id), jpeg)
    XCTAssertEqual(try fixture.sessions.photoBytes(second.photo, sessionID: fixture.id), jpeg)
    await history.close()
  }

  func testPhotoPreparationRefusesDetachedDraftsUnknownPhotosAndUnchangedMetadata() throws {
    let fixture = try ProgressHistoryFixture()
    defer { fixture.base.removeFiles() }
    let repo = fixture.base.repository
    let scope = fixture.base.scope
    let store = SessionPhotoStagingStore(directory: fixture.base.directory.appendingPathComponent("PhotoStage"))
    let photo = try SessionPhotoInput(jpeg: makeSessionPhotoJPEGFixture(), caption: "Exact")
    let staged = try store.stage([photo], sessionID: fixture.id, failedSelections: 0, at: Date())
    XCTAssertThrowsError(try repo.prepareHistoryPhoto(fixture.id, operation: .withdraw(photo.photo.id), in: scope))
    try store.approve(staged.id)
    try store.detach(staged.id)
    let detached = try XCTUnwrap(store.load().first)
    XCTAssertThrowsError(try repo.prepareHistoryPhoto(fixture.id, operation: .attach(detached), in: scope))
    _ = try fixture.sessions.attachPhotos([photo], intention: staged.intention)
    XCTAssertNil(try repo.prepareHistoryPhoto(fixture.id,
      operation: .revise(photo.photo.id, caption: "Exact", target: nil), in: scope))
    XCTAssertNotNil(try repo.prepareHistoryPhoto(fixture.id,
      operation: .revise(photo.photo.id, caption: "Exact", target: fixture.completed.target), in: scope))
    XCTAssertEqual(try fixture.session().photos, [photo.photo])
    XCTAssertEqual(try fixture.repository.evidence(id: fixture.id)?.facts.count, 1)
  }

  func testNewAttachmentCannotOverwriteAnExistingPhotoButMayFollowOtherEvidence() async throws {
    let fixture = try ProgressHistoryFixture()
    defer { fixture.base.removeFiles() }
    let repo = fixture.base.repository
    let scope = fixture.base.scope
    let store = SessionPhotoStagingStore(directory: fixture.base.directory.appendingPathComponent("PhotoStage"))
    let photo = try SessionPhotoInput(jpeg: makeSessionPhotoJPEGFixture())
    let original = SessionFactIntention(id: .init(), sessionID: fixture.id, authoredAt: Date())
    _ = try fixture.sessions.attachPhotos([photo], intention: original)
    // An unrelated conflict stays visible and does not authorize reusing a photo identity.
    for outcome: SessionOutcome.CoarseValue in [.great, .unsuccessful] {
      let incoming = try outcomeFact(outcome, fixture: fixture, after: original.id)
      try fixture.repository.append(.activity(incoming))
    }
    let conflict = try fixture.session().conflicts
    XCTAssertEqual(conflict.count, 1)
    let history = RecipeOrganizationHistory(repository: repo, photoStaging: store)
    try await history.open(scope: scope, historyURL: fixture.base.historyURL)
    let duplicate = try store.stage([photo], sessionID: fixture.id, failedSelections: 0, at: Date())
    let refused = try await history.photos(fixture.id, operation: .attach(duplicate))
    XCTAssertEqual(refused, .rejected)
    XCTAssertEqual(try fixture.session().photos, [photo.photo])
    XCTAssertEqual(try store.load(), [duplicate])
    try store.remove(duplicate.id)
    let different = try SessionPhotoInput(jpeg: photo.jpeg, caption: "New identity")
    let batch = try store.stage([different], sessionID: fixture.id, failedSelections: 0, at: Date())
    assertOrganizationHistoryAccepted(try await history.photos(fixture.id, operation: .attach(batch)))
    XCTAssertEqual(try fixture.session().conflicts, conflict)
    XCTAssertEqual(Set(try fixture.session().photos.map(\.id)), [photo.photo.id, different.photo.id])
    let count = try fixture.repository.evidence(id: fixture.id)?.facts.count
    let same = SessionFactIntention(id: .init(), sessionID: fixture.id, authoredAt: Date())
    _ = try fixture.sessions.revisePhoto(photo.photo.id, caption: nil, target: nil, intention: same)
    XCTAssertEqual(try fixture.repository.evidence(id: fixture.id)?.facts.count, count)
    await history.close()
  }

  private func outcomeFact(_ outcome: SessionOutcome.CoarseValue, fixture: ProgressHistoryFixture,
                           after photo: SessionFact.ID) throws -> SessionFactEvidence {
    let heads = CausalHeadsCodec.encode([photo.rawValue])
    let payload = try SessionFactPayloadCodec.encode(.sessionOutcome(.set(.coarse(outcome))))
    return .init(id: .init(), sessionID: fixture.id, kitchenID: fixture.base.kitchenID,
      kind: SessionFact.Kind.sessionOutcome.rawValue, targetSnapshotElementID: nil, authoredAt: Date(),
      causalHeadsFormatVersion: heads.formatVersion, causalHeadsData: heads.data,
      payloadFormatVersion: payload.formatVersion, payloadData: payload.data, payloadDigest: payload.digest)
  }

  private func historyToken(_ history: RecipeOrganizationHistory) throws -> HistoryToken {
    let scope = try XCTUnwrap(history.session?.configuration?.scope)
    return .init(scope: scope, generation: UUID(), sequence: 1, command: UUID())
  }

  private func droppingPreviousPhotoReplacements(_ change: RecipeOrganizationHistoryChange)
    throws -> RecipeOrganizationHistoryChange {
    var document = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(change)) as? [String: Any])
    var photo = try XCTUnwrap(document["sessionPhoto"] as? [String: Any])
    photo["before"] = []
    document["sessionPhoto"] = photo
    return try JSONDecoder().decode(RecipeOrganizationHistoryChange.self,
      from: JSONSerialization.data(withJSONObject: document))
  }
}
