// Kitchen Memory
// Copyright © 2026 the Kitchen Memory contributors.
// SPDX-License-Identifier: MIT

import Foundation
import KitchenKit
import UndoKit
import XCTest

@MainActor
final class SessionDispositionHistoryTests: XCTestCase {
  func testRestoreCanUndoAcrossLaterUndoneEntryWithoutRetiringItsOwnRedo() async throws {
    let fixture = try ProgressHistoryFixture()
    defer { fixture.base.removeFiles() }
    let history = RecipeOrganizationHistory(repository: fixture.base.repository)
    try await history.open(scope: fixture.base.scope, historyURL: fixture.base.historyURL)
    assertOrganizationHistoryAccepted(try await history.disposition(fixture.id, deleting: true))
    let consent = try fixture.sessions.unresolvedDeletionIDs(for: fixture.id)
    assertOrganizationHistoryAccepted(try await history.disposition(fixture.id, deleting: false,
      observedDeletionIDs: consent))
    let entryID = SessionEntry.ID()
    assertOrganizationHistoryAccepted(try await history.entry(fixture.id,
      operation: .submit(id: entryID, text: "after Restore", target: nil)))
    assertOrganizationHistoryAccepted(await history.undo())
    assertOrganizationHistoryAccepted(await history.undo())
    XCTAssertEqual(try fixture.session().disposition, .deleted(needsAttention: false))
    assertOrganizationHistoryAccepted(await history.redo())
    assertOrganizationHistoryAccepted(await history.redo())
    XCTAssertEqual(try fixture.session().entries.map(\.id), [entryID])
    await history.close()
  }

  func testMissingSessionAndPendingAdmissionCannotCreateDispositionEvidence() async throws {
    let fixture = try ProgressHistoryFixture()
    defer { fixture.base.removeFiles() }
    var pending = true
    let history = RecipeOrganizationHistory(repository: fixture.base.repository, sessionAdmission: { _ in !pending })
    try await history.open(scope: fixture.base.scope, historyURL: fixture.base.historyURL)
    do {
      _ = try await history.disposition(fixture.id, deleting: true)
      XCTFail("Earlier work must be resolved before Delete")
    } catch { XCTAssertEqual(error as? RecipeOrganizationHistoryError, .ineligible) }
    pending = false
    do {
      _ = try await history.disposition(.init(), deleting: true)
      XCTFail("Visibility history cannot invent a missing or pruned Session")
    } catch { XCTAssertEqual(error as? RecipeOrganizationHistoryError, .ineligible) }
    XCTAssertEqual(try fixture.repository.evidence(id: fixture.id)?.deletions.count, 0)
    XCTAssertFalse(try XCTUnwrap(history.session).status.canUndo)
    await history.close()
  }

  func testStoppedAndFinishedVisibilityCyclesKeepLifecycleAndClosure() async throws {
    for lifecycle: SessionLifecycle in [.stopped, .finished] {
      let fixture = try ProgressHistoryFixture()
      defer { fixture.base.removeFiles() }
      if lifecycle == .stopped {
        _ = try fixture.sessions.perform(.stop(.init(id: .init(), sessionID: fixture.id, authoredAt: Date())))
      } else {
        _ = try fixture.sessions.perform(.finish(.init(closureID: .init(), sessionID: fixture.id,
          finishedAt: Date(), hasMeaningfulDraft: false)))
      }
      let original = try fixture.session()
      let history = RecipeOrganizationHistory(repository: fixture.base.repository)
      try await history.open(scope: fixture.base.scope, historyURL: fixture.base.historyURL)
      assertOrganizationHistoryAccepted(try await history.disposition(fixture.id, deleting: true))
      let consent = try fixture.sessions.unresolvedDeletionIDs(for: fixture.id)
      assertOrganizationHistoryAccepted(try await history.disposition(fixture.id, deleting: false,
        observedDeletionIDs: consent))
      XCTAssertEqual(try fixture.session(), original)
      let noOp = try await history.disposition(fixture.id, deleting: false, observedDeletionIDs: consent)
      XCTAssertEqual(noOp, .rejected)
      for _ in 0..<2 {
        assertOrganizationHistoryAccepted(await history.undo())
        XCTAssertEqual(try fixture.session().lifecycle, lifecycle)
        XCTAssertEqual(try fixture.session().selectedClosureID, original.selectedClosureID)
        XCTAssertEqual(try fixture.session().disposition, .deleted(needsAttention: false))
        XCTAssertFalse(try XCTUnwrap(history.session).status.canUndo)
        assertOrganizationHistoryAccepted(await history.redo())
        XCTAssertEqual(try fixture.session(), original)
      }
      await history.close()
    }
  }

  func testChangedRestoreConsentRefusesAndCompleteConsentResolvesEveryDeletion() async throws {
    let fixture = try ProgressHistoryFixture()
    defer { fixture.base.removeFiles() }
    let history = RecipeOrganizationHistory(repository: fixture.base.repository)
    try await history.open(scope: fixture.base.scope, historyURL: fixture.base.historyURL)
    assertOrganizationHistoryAccepted(try await history.disposition(fixture.id, deleting: true))
    let consent = try fixture.sessions.unresolvedDeletionIDs(for: fixture.id)
    _ = try fixture.sessions.perform(.delete(.init(deletionID: .init(), sessionID: fixture.id, deletedAt: Date())))
    do {
      _ = try await history.disposition(fixture.id, deleting: false, observedDeletionIDs: consent)
      XCTFail("Restore accepted an incomplete frontier")
    } catch { XCTAssertEqual(error as? RecipeOrganizationHistoryError, .ineligible) }
    XCTAssertEqual(try fixture.repository.evidence(id: fixture.id)?.restorations.count, 0)
    let complete = try fixture.sessions.unresolvedDeletionIDs(for: fixture.id)
    XCTAssertEqual(complete.count, 2)
    assertOrganizationHistoryAccepted(try await history.disposition(fixture.id, deleting: false,
      observedDeletionIDs: complete))
    XCTAssertEqual(try fixture.repository.evidence(id: fixture.id)?.restorations.count, 2)
    assertOrganizationHistoryAccepted(await history.undo())
    assertOrganizationHistoryAccepted(await history.redo())
    XCTAssertEqual(try fixture.repository.evidence(id: fixture.id)?.restorations.count, 3)
    await history.close()
  }

  func testLostRepliesBeforeAndAfterRetirementDoNotDuplicateDeletionOrReinstateOldActions() async throws {
    for interruptedAcceptance in [1, 2] {
      let fixture = try ProgressHistoryFixture()
      defer { fixture.base.removeFiles() }
      let boundary = ControlledHistoryRepository(fixture.base.repository)
      let history = RecipeOrganizationHistory(repository: boundary)
      try await history.open(scope: fixture.base.scope, historyURL: fixture.base.historyURL)
      assertOrganizationHistoryAccepted(try await history.move([fixture.base.recipeID], to: fixture.base.first))
      boundary.loseReplyAfterAcceptances = interruptedAcceptance
      _ = try await history.disposition(fixture.id, deleting: true)
      XCTAssertEqual(try fixture.repository.evidence(id: fixture.id)?.deletions.count, 1)
      XCTAssertEqual(try RecipeOrganizationHistory.pendingSessionID(in: fixture.base.scope,
        historyURL: fixture.base.historyURL), fixture.id)
      await history.close()
      boundary.withholdReceipts = false
      try await history.open(scope: fixture.base.scope, historyURL: fixture.base.historyURL)
      XCTAssertNil(history.pendingSessionID)
      XCTAssertEqual(try fixture.repository.evidence(id: fixture.id)?.deletions.count, 1)
      assertOrganizationHistoryAccepted(await history.undo())
      XCTAssertFalse(try XCTUnwrap(history.session).status.canUndo)
      XCTAssertEqual(try fixture.base.placement(), fixture.base.first)
      await history.close()
    }
  }

  func testDeleteRetiresInterleavedSceneHistoryWithoutChangingTheSession() async throws {
    let fixture = try ProgressHistoryFixture()
    defer { fixture.base.removeFiles() }
    let history = RecipeOrganizationHistory(repository: fixture.base.repository)
    try await history.open(scope: fixture.base.scope, historyURL: fixture.base.historyURL)
    let tag = Tag.ID()
    try fixture.base.repository.accept(fixture.base.repository.load(in: fixture.base.kitchenID).prepare(
      tag: .create(id: tag, name: "Dinner")))
    assertOrganizationHistoryAccepted(try await history.move([fixture.base.recipeID], to: fixture.base.first))
    assertOrganizationHistoryAccepted(try await history.progress(fixture.id, to: fixture.completed))
    assertOrganizationHistoryAccepted(try await history.classify([fixture.base.recipeID], tagID: tag, adding: true))
    assertOrganizationHistoryAccepted(try await history.scale(fixture.id,
      to: SessionWorkingScale(exactScale: RationalQuantity(numerator: 2))))
    assertOrganizationHistoryAccepted(try await history.outcome(fixture.id, to: .coarse(.great)))
    let original = try fixture.session()
    let preceding = history.session?.snapshot.generation

    assertOrganizationHistoryAccepted(try await history.disposition(fixture.id, deleting: true))
    XCTAssertNotEqual(history.session?.snapshot.generation, preceding)
    XCTAssertFalse(try fixture.base.repository.historyIsEligible(in: fixture.base.scope,
      generation: XCTUnwrap(preceding)))
    XCTAssertEqual(try fixture.session().disposition, .deleted(needsAttention: false))
    assertOrganizationHistoryAccepted(await history.undo())
    XCTAssertEqual(try fixture.session(), original)
    XCTAssertFalse(try XCTUnwrap(history.session).status.canUndo)
    XCTAssertEqual(try fixture.base.placement(), fixture.base.first)
    assertOrganizationHistoryAccepted(await history.redo())
    assertOrganizationHistoryAccepted(await history.undo())
    XCTAssertEqual(try fixture.session(), original)
    XCTAssertEqual(try fixture.repository.evidence(id: fixture.id)?.deletions.count, 2)
    XCTAssertEqual(try fixture.repository.evidence(id: fixture.id)?.restorations.count, 2)
    await history.close()
  }
}
