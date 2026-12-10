// Kitchen Memory
// Copyright © 2026 the Kitchen Memory contributors.
// SPDX-License-Identifier: MIT

import Foundation
import KitchenKit
import XCTest

@MainActor
final class SessionPublicationEvidenceTests: XCTestCase {
  func testDispositionPublicationRequiresItsOwnMarkerAndCompleteAcceptance() async throws {
    let fixture = try ProgressHistoryFixture()
    defer { fixture.base.removeFiles() }
    let history = RecipeOrganizationHistory(repository: fixture.base.repository)
    try await history.open(scope: fixture.base.scope, historyURL: fixture.base.historyURL)
    let deletionID = UUID()
    XCTAssertFalse(try fixture.sessions.acceptedHistoryDisposition(deletionID, sessionID: fixture.id, deleting: true,
      observedDeletionIDs: []))
    assertOrganizationHistoryAccepted(try await history.disposition(fixture.id,
      deleting: true, intentionID: deletionID))
    let second = SessionDeletion.ID()
    _ = try fixture.sessions.perform(.delete(.init(deletionID: second, sessionID: fixture.id, deletedAt: Date())))
    let consent = try fixture.sessions.unresolvedDeletionIDs(for: fixture.id)
    let restoration = UUID()
    XCTAssertFalse(try fixture.sessions.acceptedHistoryDisposition(restoration, sessionID: fixture.id, deleting: false,
      observedDeletionIDs: consent))
    assertOrganizationHistoryAccepted(try await history.disposition(fixture.id, deleting: false,
      observedDeletionIDs: consent, intentionID: restoration))
    assertOrganizationHistoryAccepted(await history.undo())
    XCTAssertEqual(try fixture.session().disposition, .deleted(needsAttention: false))
    XCTAssertTrue(try fixture.sessions.acceptedHistoryDisposition(deletionID, sessionID: fixture.id, deleting: true,
      observedDeletionIDs: []))
    XCTAssertTrue(try fixture.sessions.acceptedHistoryDisposition(restoration, sessionID: fixture.id, deleting: false,
      observedDeletionIDs: consent))
    XCTAssertFalse(try fixture.sessions.acceptedHistoryDisposition(restoration, sessionID: fixture.id, deleting: false,
      observedDeletionIDs: [second]), "A matching resolution does not prove that the command restored only that marker")
    XCTAssertFalse(try fixture.sessions.acceptedHistoryDisposition(restoration, sessionID: fixture.id, deleting: false,
      observedDeletionIDs: consent + [second]), "Duplicate consent is not the original request")
    XCTAssertFalse(try fixture.sessions.acceptedHistoryDisposition(restoration, sessionID: fixture.id, deleting: false,
      observedDeletionIDs: []))
    XCTAssertFalse(try fixture.sessions.acceptedHistoryDisposition(restoration, sessionID: fixture.id, deleting: false,
      observedDeletionIDs: consent + fixture.sessions.unresolvedDeletionIDs(for: fixture.id)))
    await history.close()
  }

  func testEntryPublicationProofUsesOriginalBytesTargetAndKitchenEvenAfterWithdrawal() async throws {
    let fixture = try ProgressHistoryFixture()
    defer { fixture.base.removeFiles() }
    let history = RecipeOrganizationHistory(repository: fixture.base.repository)
    try await history.open(scope: fixture.base.scope, historyURL: fixture.base.historyURL)
    let id = SessionEntry.ID()
    let text = "  Cafe\u{301} 🥣  "
    let target = fixture.completed.target
    XCTAssertFalse(try fixture.sessions.acceptedHistoryEntrySubmission(id, sessionID: fixture.id, text: text,
      target: target))
    assertOrganizationHistoryAccepted(try await history.entry(fixture.id,
      operation: .submit(id: id, text: text, target: target)))
    assertOrganizationHistoryAccepted(try await history.entry(fixture.id,
      operation: .revise(id, text: "A later correction", target: nil)))
    assertOrganizationHistoryAccepted(try await history.entry(fixture.id, operation: .withdraw(id)))
    XCTAssertTrue(try fixture.session().entries.isEmpty)
    XCTAssertTrue(try fixture.sessions.acceptedHistoryEntrySubmission(id, sessionID: fixture.id, text: text,
      target: target))
    XCTAssertFalse(try fixture.sessions.acceptedHistoryEntrySubmission(id, sessionID: fixture.id, text: "  Café 🥣  ",
      target: target))
    XCTAssertFalse(try fixture.sessions.acceptedHistoryEntrySubmission(id, sessionID: fixture.id,
      text: text, target: nil))
    let foreign = CookingSessions(kitchenID: .init(), recipeRepository: fixture.base.recipes,
      sessionRepository: fixture.repository)
    XCTAssertFalse(try foreign.acceptedHistoryEntrySubmission(id, sessionID: fixture.id, text: text, target: target))
    await history.close()
  }
}
