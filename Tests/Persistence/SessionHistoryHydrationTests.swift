// Kitchen Memory
// Copyright © 2026 the Kitchen Memory contributors.
// SPDX-License-Identifier: MIT

import Foundation
import KitchenKit
import UndoKit
import XCTest

@MainActor
final class SessionHistoryHydrationTests: XCTestCase {
  func testSessionProgressCannotCarryASeparateFolderMutation() async throws {
    let fixture = try ProgressHistoryFixture()
    defer { fixture.base.removeFiles() }
    let repo = fixture.base.repository
    let scope = fixture.base.scope
    let history = RecipeOrganizationHistory(repository: repo)
    try await history.open(scope: scope, historyURL: fixture.base.historyURL)
    let identity = try XCTUnwrap(history.session?.configuration?.scope)
    let change = try XCTUnwrap(repo.prepareHistoryProgress(fixture.id, to: fixture.completed, in: scope))
    let token = HistoryToken(scope: identity, generation: UUID(), sequence: 1, command: UUID())
    let retained = try repo.prepareHistoryDelivery(change, memberID: UUID(), token: token, in: scope)
    let malicious = try repo.load(in: scope.kitchenID).move([fixture.base.recipeID], to: fixture.base.first)
    var envelope = try jsonObject(retained)
    var command = try XCTUnwrap(envelope["command"] as? [String: Any])
    command["folders"] = try XCTUnwrap(jsonObject(malicious)["folders"])
    envelope["command"] = command
    let malformed = try JSONDecoder().decode(RecipeOrganizationHistoryDelivery.self,
      from: JSONSerialization.data(withJSONObject: envelope))
    XCTAssertThrowsError(try repo.acceptHistory(malformed)) { error in
      XCTAssertEqual(error as? RecipeOrganizationHistoryError, .invalidScope)
    }
    XCTAssertNil(try repo.historyReceipt(for: token, in: scope))
    XCTAssertNil(try fixture.base.placement())
    XCTAssertTrue(try fixture.session().progress.isEmpty)
    _ = try repo.acceptHistory(retained)
    XCTAssertEqual(try fixture.progress(), .instruction(.completed))
    XCTAssertNil(try fixture.base.placement())
    await history.close()
  }

  func testReusedRestorationIdentityCannotResolveAnotherAcceptedDeletion() async throws {
    let fixture = try ProgressHistoryFixture()
    defer { fixture.base.removeFiles() }
    let scope = fixture.base.scope
    let repo = fixture.base.repository
    let restorationID = RestoreCookingSessionIntention.ID()
    let target = SessionDeletion.ID()
    let expected = try resolutionGeneratedFor(fixture, deletion: target, command: restorationID)
    let earlier = SessionDeletion.ID()
    let other = try resolutionGeneratedFor(fixture, deletion: earlier, command: .init())
    _ = try fixture.sessions.perform(.delete(.init(deletionID: earlier, sessionID: fixture.id, deletedAt: Date())))
    try fixture.repository.append(.restore([.init(id: expected.id, deletionID: earlier, sessionID: fixture.id,
      kitchenID: scope.kitchenID, restoredAt: other.restoredAt,
      dispositionHeadsFormatVersion: other.dispositionHeadsFormatVersion,
      dispositionHeadsData: other.dispositionHeadsData),
    ]))
    _ = try fixture.sessions.perform(.delete(.init(deletionID: target, sessionID: fixture.id, deletedAt: Date())))
    let history = RecipeOrganizationHistory(repository: repo)
    try await history.open(scope: scope, historyURL: fixture.base.historyURL)
    let identity = try XCTUnwrap(history.session?.configuration?.scope)
    let change = try XCTUnwrap(repo.prepareHistoryDisposition(fixture.id, deleting: false,
      intentionID: restorationID.rawValue, observedDeletionIDs: [target], in: scope))
    let token = HistoryToken(scope: identity, generation: UUID(), sequence: 1, command: UUID())
    let delivery = try repo.prepareHistoryDelivery(change, memberID: UUID(), token: token, in: scope)
    XCTAssertThrowsError(try repo.acceptHistory(delivery)) { error in
      XCTAssertEqual(error as? RecipeOrganizationHistoryError, .ineligible)
    }
    XCTAssertEqual(try fixture.sessions.unresolvedDeletionIDs(for: fixture.id), [target])
    XCTAssertEqual(try fixture.repository.evidence(id: fixture.id)?.restorations.map(\.deletionID), [earlier])
    XCTAssertNil(try repo.historyReceipt(for: token, in: scope))
    await history.close()
  }

  func testOlderDispositionBoundaryCannotReplaceReceiptOfAnUnresolvedNewerDelete() async throws {
    let fixture = try ProgressHistoryFixture()
    defer { fixture.base.removeFiles() }
    let scope = fixture.base.scope
    let boundary = ControlledHistoryRepository(fixture.base.repository)
    let history = RecipeOrganizationHistory(repository: boundary)
    try await history.open(scope: scope, historyURL: fixture.base.historyURL)
    let identity = try XCTUnwrap(history.session?.configuration?.scope)
    let previous = try previousBoundary(fixture, identity: identity)
    boundary.loseNextReply = true
    boundary.withholdReceipts = true
    let result = try await history.disposition(fixture.id, deleting: true)
    guard case .unresolved = result else { XCTFail("Expected a durable operation with no reply"); return }
    XCTAssertEqual(history.pendingSessionID, fixture.id)
    _ = await history.reconcile()
    XCTAssertEqual(history.pendingSessionID, fixture.id)
    let boundaryURL = fixture.base.historyURL.appendingPathExtension("session-disposition.json")
    let oldSidecar = try JSONEncoder().encode(Boundary(version: 1, receipt: previous))
    try oldSidecar.write(to: boundaryURL, options: .atomic)
    boundary.withholdReceipts = false
    let mismatch = await history.reconcile()
    guard case .unresolved? = mismatch else { XCTFail("Expected receipt conflict to remain unresolved"); return }
    XCTAssertEqual(history.pendingSessionID, fixture.id)
    XCTAssertEqual(try Data(contentsOf: boundaryURL), oldSidecar)
    XCTAssertEqual(try fixture.repository.evidence(id: fixture.id)?.deletions.count, 2)
    XCTAssertFalse(try XCTUnwrap(history.session).status.canUndo)
    try FileManager.default.removeItem(at: boundaryURL)
    _ = await history.reconcile()
    XCTAssertNil(history.pendingSessionID)
    XCTAssertEqual(try fixture.repository.evidence(id: fixture.id)?.deletions.count, 2)
    assertOrganizationHistoryAccepted(await history.undo())
    XCTAssertEqual(try fixture.session().disposition, .ordinary)
    await history.close()
  }

  private func previousBoundary(_ fixture: ProgressHistoryFixture, identity: UUID)
    throws -> RecipeOrganizationHistoryReceipt {
    let scope = fixture.base.scope
    let repo = fixture.base.repository
    let deletion = SessionDeletion.ID()
    let previous = try XCTUnwrap(repo.prepareHistoryDisposition(fixture.id, deleting: true,
      intentionID: deletion.rawValue, observedDeletionIDs: [], in: scope))
    let token = HistoryToken(scope: identity, generation: UUID(), sequence: 1, command: UUID())
    let delivery = try repo.prepareHistoryDelivery(previous, memberID: UUID(), token: token, in: scope)
    let receipt = try repo.acceptHistory(delivery)
    _ = try fixture.sessions.perform(.restore(.init(id: .init(), sessionID: fixture.id, restoredAt: Date(),
      observedDeletionIDs: [deletion])))
    return receipt
  }

  private func resolutionGeneratedFor(_ fixture: ProgressHistoryFixture, deletion: SessionDeletion.ID,
                                      command: RestoreCookingSessionIntention.ID)
    throws -> SessionDeletionResolutionEvidence {
    let replica = InMemoryCookingSessionRepository()
    try replica.append(.start(XCTUnwrap(fixture.repository.evidence(id: fixture.id)?.roots.first)))
    let sessions = CookingSessions(kitchenID: fixture.base.kitchenID, recipeRepository: fixture.base.recipes,
      sessionRepository: replica)
    _ = try sessions.perform(.delete(.init(deletionID: deletion, sessionID: fixture.id, deletedAt: Date())))
    _ = try sessions.perform(.restore(.init(id: command, sessionID: fixture.id, restoredAt: Date(),
      observedDeletionIDs: [deletion])))
    return try XCTUnwrap(replica.evidence(id: fixture.id)?.restorations.first)
  }

  private func jsonObject(_ value: some Encodable) throws -> [String: Any] {
    try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(value)) as? [String: Any])
  }

  private struct Boundary: Encodable {
    let version: Int
    let receipt: RecipeOrganizationHistoryReceipt
  }
}
