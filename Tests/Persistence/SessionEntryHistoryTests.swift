// Kitchen Memory
// Copyright © 2026 the Kitchen Memory contributors.
// SPDX-License-Identifier: MIT

import Foundation
import KitchenKit
import UndoKit
import XCTest

@MainActor
final class SessionEntryHistoryTests: XCTestCase {
  func testSubmitUndoRedoReopensOneOriginalEntryWithExactAuthoredText() async throws {
    let fixture = try ProgressHistoryFixture()
    defer { fixture.base.removeFiles() }
    let history = RecipeOrganizationHistory(repository: fixture.base.repository)
    let entryID = SessionEntry.ID()
    let text = "  Cafe\u{301} 🥣\nเพิ่มเกลือ  "
    try await history.open(scope: fixture.base.scope, historyURL: fixture.base.historyURL)
    assertOrganizationHistoryAccepted(try await history.entry(fixture.id,
      operation: .submit(id: entryID, text: text, target: fixture.completed.target)))
    XCTAssertTrue(history.withheldActions(editingSession: fixture.id, editingEntry: entryID).undo)
    XCTAssertFalse(history.withheldActions(editingSession: fixture.id, editingEntry: SessionEntry.ID()).undo)
    XCTAssertNil(history.latestAuthorityReceiptID)
    assertOrganizationHistoryAccepted(await history.undo())
    XCTAssertTrue(history.withheldActions(editingSession: fixture.id, editingEntry: entryID).redo)
    XCTAssertTrue(try fixture.session().entries.isEmpty)
    assertOrganizationHistoryAccepted(await history.redo())
    await history.close()
    try await history.open(scope: fixture.base.scope, historyURL: fixture.base.historyURL)
    let entries = try fixture.session().entries
    XCTAssertEqual(entries.count, 1)
    XCTAssertEqual(entries.first?.id, entryID)
    XCTAssertEqual(entries.first?.target, fixture.completed.target)
    XCTAssertEqual(entries.first.map { Array($0.text.utf8) }, Array(text.utf8))
    var evidence = try XCTUnwrap(fixture.repository.evidence(id: fixture.id))
    XCTAssertEqual(evidence.facts.count, 3)
    evidence.facts.reverse()
    XCTAssertEqual(SessionEvidenceProjector.project(evidence), .session(try fixture.session()))
    await history.close()
  }

  func testIndependentRevisionAndRetargetUndoInReverseOrderAndNoOpRetargetPreservesRedo() async throws {
    let fixture = try ProgressHistoryFixture()
    defer { fixture.base.removeFiles() }
    let history = RecipeOrganizationHistory(repository: fixture.base.repository)
    let id = SessionEntry.ID()
    let target = fixture.completed.target
    try await history.open(scope: fixture.base.scope, historyURL: fixture.base.historyURL)
    assertOrganizationHistoryAccepted(try await history.entry(fixture.id,
      operation: .submit(id: id, text: "10 minutes", target: nil)))
    assertOrganizationHistoryAccepted(try await history.progress(fixture.id, to: fixture.completed))
    assertOrganizationHistoryAccepted(try await history.entry(fixture.id,
      operation: .revise(id, text: "15 minutes", target: nil)))
    assertOrganizationHistoryAccepted(try await history.entry(fixture.id, operation: .retarget(id, target: target)))
    assertOrganizationHistoryAccepted(await history.undo())
    XCTAssertEqual(try fixture.session().entries, [.init(id: id, target: nil, text: "15 minutes")])
    let noOp = try await history.entry(fixture.id, operation: .retarget(id, target: nil))
    XCTAssertEqual(noOp, .rejected)
    XCTAssertTrue(try XCTUnwrap(history.session).status.canRedo)
    assertOrganizationHistoryAccepted(await history.undo())
    XCTAssertEqual(try fixture.session().entries, [.init(id: id, target: nil, text: "10 minutes")])
    assertOrganizationHistoryAccepted(await history.undo())
    XCTAssertEqual(try fixture.progress(), .instruction(.open))
    for _ in 0..<3 { assertOrganizationHistoryAccepted(await history.redo()) }
    XCTAssertEqual(try fixture.session().entries, [.init(id: id, target: target, text: "15 minutes")])
    assertOrganizationHistoryAccepted(try await history.entry(fixture.id,
      operation: .revise(id, text: "20 minutes", target: nil)))
    assertOrganizationHistoryAccepted(await history.undo())
    XCTAssertEqual(try fixture.session().entries, [.init(id: id, target: target, text: "15 minutes")])
    assertOrganizationHistoryAccepted(await history.redo())
    XCTAssertEqual(try fixture.session().entries, [.init(id: id, target: nil, text: "20 minutes")])
    await history.close()
  }

  func testExplicitWithdrawalReopensAndRestoresOnlyTheSelectedEntry() async throws {
    let fixture = try ProgressHistoryFixture()
    defer { fixture.base.removeFiles() }
    let boundary = ControlledHistoryRepository(fixture.base.repository)
    let history = RecipeOrganizationHistory(repository: boundary)
    let first = SessionEntry.ID(), second = SessionEntry.ID()
    try await history.open(scope: fixture.base.scope, historyURL: fixture.base.historyURL)
    for id in [first, second] {
      assertOrganizationHistoryAccepted(try await history.entry(fixture.id,
        operation: .submit(id: id, text: "same wording", target: nil)))
    }
    XCTAssertEqual(Set(try fixture.session().entries.map(\.id)), [first, second])
    boundary.loseNextReply = true
    boundary.withholdReceipts = true
    _ = try await history.entry(fixture.id, operation: .withdraw(first))
    XCTAssertEqual(try fixture.session().entries.map(\.id), [second])
    await history.close()
    boundary.withholdReceipts = false
    try await history.open(scope: fixture.base.scope, historyURL: fixture.base.historyURL)
    XCTAssertEqual(try fixture.repository.evidence(id: fixture.id)?.facts.count, 3)
    assertOrganizationHistoryAccepted(await history.undo())
    XCTAssertEqual(Set(try fixture.session().entries.map(\.id)), [first, second])
    assertOrganizationHistoryAccepted(await history.redo())
    XCTAssertEqual(try fixture.session().entries.map(\.id), [second])
    XCTAssertEqual(try fixture.repository.evidence(id: fixture.id)?.facts.count, 5)
    await history.close()
  }

  func testRetainedWithdrawalCannotOvertakeAnExternalRevisionAfterReopen() async throws {
    let fixture = try ProgressHistoryFixture()
    defer { fixture.base.removeFiles() }
    let boundary = ControlledHistoryRepository(fixture.base.repository)
    let history = RecipeOrganizationHistory(repository: boundary)
    let id = SessionEntry.ID()
    try await history.open(scope: fixture.base.scope, historyURL: fixture.base.historyURL)
    assertOrganizationHistoryAccepted(try await history.entry(fixture.id,
      operation: .submit(id: id, text: "original", target: nil)))
    boundary.failNextAcceptance = true
    let result = try await history.entry(fixture.id, operation: .withdraw(id))
    guard case .unresolved = result else { XCTFail("Expected a retained withdrawal"); return }
    let frozen = try XCTUnwrap(boundary.deliveries.last)
    await history.close()
    _ = try fixture.sessions.perform(.reviseEntry(.init(id: .init(), sessionID: fixture.id, authoredAt: Date()),
      entryID: id, text: "changed elsewhere", target: nil))
    try await history.open(scope: fixture.base.scope, historyURL: fixture.base.historyURL)
    _ = try await history.retryPending()
    _ = await history.reconcile()
    XCTAssertEqual(boundary.deliveries.last, frozen)
    XCTAssertEqual(try fixture.session().entries, [.init(id: id, target: nil, text: "changed elsewhere")])
    XCTAssertEqual(try fixture.repository.evidence(id: fixture.id)?.facts.count, 2)
    XCTAssertFalse(try XCTUnwrap(history.session).status.canUndo)
    XCTAssertFalse(try XCTUnwrap(history.session).status.canRedo)
    await history.close()
  }

  func testOrdinaryHistoryRefusesAnAmbiguousEntryAndExplicitResolutionRetiresThatChain() async throws {
    let fixture = try ProgressHistoryFixture()
    defer { fixture.base.removeFiles() }
    let history = RecipeOrganizationHistory(repository: fixture.base.repository)
    let id = SessionEntry.ID()
    try await history.open(scope: fixture.base.scope, historyURL: fixture.base.historyURL)
    assertOrganizationHistoryAccepted(try await history.entry(fixture.id,
      operation: .submit(id: id, text: "original", target: nil)))
    _ = try fixture.sessions.perform(.reviseEntry(.init(id: .init(), sessionID: fixture.id, authoredAt: Date()),
      entryID: id, text: "one version", target: nil))
    let other = try SessionFactPayloadCodec.encode(.sessionEntry(.revise(entryID: id, text: "another version")))
    let heads = CausalHeadsCodec.encode([id.rawValue])
    try fixture.repository.append(.activity(.init(id: .init(), sessionID: fixture.id, kitchenID: fixture.base.kitchenID,
      kind: SessionFact.Kind.sessionEntry.rawValue, targetSnapshotElementID: nil, authoredAt: Date(),
      causalHeadsFormatVersion: heads.formatVersion, causalHeadsData: heads.data,
      payloadFormatVersion: other.formatVersion, payloadData: other.data, payloadDigest: other.digest)))
    XCTAssertFalse(try fixture.session().conflicts.isEmpty)
    do {
      _ = try await history.entry(fixture.id, operation: .revise(id, text: "one version", target: nil))
      XCTFail("Ordinary history must not choose an arbitrary previous value")
    } catch { XCTAssertEqual(error as? RecipeOrganizationHistoryError, .ineligible) }
    _ = try fixture.sessions.perform(.reviseEntry(.init(id: .init(), sessionID: fixture.id, authoredAt: Date()),
      entryID: id, text: "one version", target: nil))
    _ = await history.reconcile()
    XCTAssertEqual(try fixture.session().entries, [.init(id: id, target: nil, text: "one version")])
    XCTAssertEqual(try fixture.repository.evidence(id: fixture.id)?.facts.count, 4)
    XCTAssertFalse(try XCTUnwrap(history.session).status.canUndo)
    await history.close()
  }
}
