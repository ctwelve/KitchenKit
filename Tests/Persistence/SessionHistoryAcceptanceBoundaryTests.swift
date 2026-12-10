// Kitchen Memory
// Copyright © 2026 the Kitchen Memory contributors.
// SPDX-License-Identifier: MIT

import Foundation
@testable import KitchenKit
import UndoKit
import XCTest

@MainActor
final class SessionHistoryAcceptanceBoundaryTests: XCTestCase {
  func testUnreadableDispositionGenerationDoesNotEraseAcceptedEvidence() throws {
    let fixture = try ProgressHistoryFixture()
    defer { fixture.base.removeFiles() }
    let repo = fixture.base.repository
    let scope = fixture.base.scope
    let change = try XCTUnwrap(repo.prepareHistoryDisposition(fixture.id, deleting: true, intentionID: UUID(),
      observedDeletionIDs: [], in: scope))
    let retained = try freeze(change, fixture: fixture)
    let receipt = try repo.acceptHistory(retained)
    let marker = fixture.base.historyURL.appendingPathExtension("session-disposition.json")
    let unsupported = try JSONEncoder().encode(FutureDispositionBoundary(version: 99, receipt: receipt))
    try unsupported.write(to: marker)
    XCTAssertThrowsError(try RecipeOrganizationHistory.pendingSessionID(in: scope,
      historyURL: fixture.base.historyURL)) { error in
        XCTAssertEqual(error as? RecipeOrganizationHistoryError, .invalidEvidence)
      }
    XCTAssertEqual(try Data(contentsOf: marker), unsupported)
    XCTAssertEqual(try repo.historyReceipt(for: retained.token.value, in: scope), receipt)
    XCTAssertEqual(try fixture.session().disposition, .deleted(needsAttention: false))
  }

  func testRejectingReuseOfRetiredDeletionIdentityPreservesAnEligibleRedo() async throws {
    let fixture = try ProgressHistoryFixture()
    defer { fixture.base.removeFiles() }
    let history = RecipeOrganizationHistory(repository: fixture.base.repository)
    try await history.open(scope: fixture.base.scope, historyURL: fixture.base.historyURL)
    let original = UUID()
    assertOrganizationHistoryAccepted(try await history.disposition(fixture.id, deleting: true, intentionID: original))
    assertOrganizationHistoryAccepted(await history.undo())
    let reused = try await history.disposition(fixture.id, deleting: true, intentionID: original)
    XCTAssertEqual(reused, .rejected)
    XCTAssertEqual(try fixture.repository.evidence(id: fixture.id)?.deletions.count, 1)
    XCTAssertEqual(try fixture.session().disposition, .ordinary)
    XCTAssertTrue(try XCTUnwrap(history.session).status.canRedo)
    assertOrganizationHistoryAccepted(await history.redo())
    XCTAssertEqual(try fixture.repository.evidence(id: fixture.id)?.deletions.count, 2)
    await history.close()
  }

  func testEditingAnUnambiguousEntryLeavesAnUnrelatedOutcomeConflictIntact() async throws {
    let fixture = try ProgressHistoryFixture()
    defer { fixture.base.removeFiles() }
    let heads = CausalHeadsCodec.encode([fixture.id.rawValue])
    for outcome: SessionOutcome.CoarseValue in [.great, .unsuccessful] {
      let payload = try SessionFactPayloadCodec.encode(.sessionOutcome(.set(.coarse(outcome))))
      try fixture.repository.append(.activity(.init(id: .init(), sessionID: fixture.id,
        kitchenID: fixture.base.kitchenID,
        kind: SessionFact.Kind.sessionOutcome.rawValue, targetSnapshotElementID: nil, authoredAt: Date(),
        causalHeadsFormatVersion: heads.formatVersion, causalHeadsData: heads.data,
        payloadFormatVersion: payload.formatVersion, payloadData: payload.data, payloadDigest: payload.digest)))
    }
    let conflict = try fixture.session().conflicts
    XCTAssertFalse(conflict.isEmpty)
    let history = RecipeOrganizationHistory(repository: fixture.base.repository)
    try await history.open(scope: fixture.base.scope, historyURL: fixture.base.historyURL)
    let id = SessionEntry.ID()
    assertOrganizationHistoryAccepted(try await history.entry(fixture.id,
      operation: .submit(id: id, text: "note beside an unresolved assessment", target: nil)))
    XCTAssertEqual(try fixture.session().entries.map(\.id), [id])
    XCTAssertEqual(try fixture.session().conflicts, conflict)
    assertOrganizationHistoryAccepted(await history.undo())
    XCTAssertTrue(try fixture.session().entries.isEmpty)
    XCTAssertEqual(try fixture.session().conflicts, conflict)
    await history.close()
  }

  func testEntryPreparationRequiresActiveSessionMeaningfulTextAndAnOwnedTarget() throws {
    let fixture = try ProgressHistoryFixture()
    defer { fixture.base.removeFiles() }
    let repo = fixture.base.repository
    let scope = fixture.base.scope
    XCTAssertThrowsError(try repo.prepareHistoryEntry(fixture.id,
      operation: .submit(id: .init(), text: " \n\t ", target: nil), in: scope))
    XCTAssertThrowsError(try repo.prepareHistoryEntry(fixture.id,
      operation: .submit(id: .init(), text: "note", target: .ingredient(.init())), in: scope))
    let ingredient = try XCTUnwrap(fixture.session().snapshot.ingredientSections.first?.ingredients.first)
    let operation = SessionEntryHistoryOperation.submit(id: .init(), text: "note", target: .ingredient(ingredient.id))
    XCTAssertNotNil(try repo.prepareHistoryEntry(fixture.id, operation: operation, in: scope))
    _ = try fixture.sessions.perform(.stop(.init(id: .init(), sessionID: fixture.id, authoredAt: Date())))
    XCTAssertThrowsError(try repo.prepareHistoryEntry(fixture.id, operation: operation, in: scope))
    XCTAssertTrue(try fixture.session().entries.isEmpty)
    XCTAssertEqual(try fixture.repository.evidence(id: fixture.id)?.facts.count, 1)
  }

  func testEntryReceiptDoesNotAcceptAChangedFactIdentityOrHead() throws {
    let fixture = try ProgressHistoryFixture()
    defer { fixture.base.removeFiles() }
    let repo = fixture.base.repository
    let entryID = SessionEntry.ID()
    let change = try XCTUnwrap(repo.prepareHistoryEntry(fixture.id,
      operation: .submit(id: entryID, text: "retained intent", target: nil), in: fixture.base.scope))
    let retained = try freeze(change, fixture: fixture)
    let fact = try XCTUnwrap(retained.sessionFact)
    var changedID = retained
    changedID.sessionFact = .init(id: .init(), authoredAt: fact.authoredAt, heads: fact.heads, payload: fact.payload)
    XCTAssertThrowsError(try repo.acceptHistory(changedID)) { error in
      XCTAssertEqual(error as? RecipeOrganizationHistoryError, .invalidEvidence)
    }
    var changedHead = retained
    changedHead.sessionFact = .init(id: fact.id, authoredAt: fact.authoredAt,
      heads: CausalHeadsCodec.encode([UUID()]).data, payload: fact.payload)
    XCTAssertThrowsError(try repo.acceptHistory(changedHead)) { error in
      XCTAssertEqual(error as? RecipeOrganizationHistoryError, .invalidEvidence)
    }
    XCTAssertEqual(try fixture.repository.evidence(id: fixture.id)?.facts.count, 0)
    _ = try repo.acceptHistory(retained)
    XCTAssertEqual(try fixture.session().entries.map(\.id), [entryID])
  }

  func testEntryCannotReuseTheIdentityOfAnAlreadyAcceptedDifferentFact() throws {
    let fixture = try ProgressHistoryFixture()
    defer { fixture.base.removeFiles() }
    let repo = fixture.base.repository
    let id = SessionFact.ID()
    _ = try fixture.sessions.perform(.progress(.init(id: id, sessionID: fixture.id, authoredAt: Date()),
      fixture.completed))
    let change = try XCTUnwrap(repo.prepareHistoryEntry(fixture.id, operation: .submit(
      id: .init(rawValue: id.rawValue), text: "note", target: nil), in: fixture.base.scope))
    XCTAssertThrowsError(try repo.acceptHistory(freeze(change, fixture: fixture))) { error in
      XCTAssertEqual(error as? RecipeOrganizationHistoryError, .ineligible)
    }
    XCTAssertTrue(try fixture.session().entries.isEmpty)
    XCTAssertEqual(try fixture.repository.evidence(id: fixture.id)?.facts.map(\.id), [id])
  }

  func testEntryRestoreCannotAttachToWithdrawalOutsideItsAcceptedHistory() throws {
    let fixture = try ProgressHistoryFixture()
    defer { fixture.base.removeFiles() }
    let repo = fixture.base.repository
    let id = SessionEntry.ID()
    _ = try fixture.sessions.perform(.submitEntry(.init(id: .init(rawValue: id.rawValue),
      sessionID: fixture.id, authoredAt: Date()), text: "original", target: nil))
    _ = try fixture.sessions.perform(.withdrawEntry(.init(id: .init(), sessionID: fixture.id, authoredAt: Date()),
      entryID: id))
    let current = try XCTUnwrap(repo.prepareHistoryProgress(fixture.id, to: fixture.completed, in: fixture.base.scope))
    let baseline = try XCTUnwrap(current.sessionBaseline)
    let restore = RecipeOrganizationHistoryChange(sessionEntry: .init(sessionID: fixture.id,
      recipeID: fixture.base.recipeID, entryID: id, kind: .withdraw, before: nil,
      after: .init(id: id, target: nil, text: "original"), baseline: baseline, originalSubmission: false))
    XCTAssertThrowsError(try repo.acceptHistory(freeze(restore, fixture: fixture))) { error in
      XCTAssertEqual(error as? RecipeOrganizationHistoryError, .ineligible)
    }
    XCTAssertTrue(try fixture.session().entries.isEmpty)
    XCTAssertEqual(try fixture.repository.evidence(id: fixture.id)?.facts.count, 2)
  }

  func testDispositionRejectsMissingOrModifiedFrozenEvidence() throws {
    let fixture = try ProgressHistoryFixture()
    defer { fixture.base.removeFiles() }
    let repo = fixture.base.repository
    let change = try XCTUnwrap(repo.prepareHistoryDisposition(fixture.id, deleting: true, intentionID: UUID(),
      observedDeletionIDs: [], in: fixture.base.scope))
    let correct = try freeze(change, fixture: fixture)
    var missing = correct
    missing.sessionDispositionEvidence = nil
    XCTAssertThrowsError(try repo.acceptHistory(missing)) { error in
      XCTAssertEqual(error as? RecipeOrganizationHistoryError, .invalidEvidence)
    }
    var changed = correct
    changed.sessionDispositionEvidence = .delete(sessionHeads: Data(), dispositionHeads: Data())
    XCTAssertThrowsError(try repo.acceptHistory(changed)) { error in
      XCTAssertEqual(error as? RecipeOrganizationHistoryError, .ineligible)
    }
    XCTAssertEqual(try fixture.repository.evidence(id: fixture.id)?.deletions.count, 0)
    _ = try repo.acceptHistory(correct)
    XCTAssertEqual(try fixture.session().disposition, .deleted(needsAttention: false))
  }

  func testBlockedEntryDoesNotPublishOrConsumeHistoryUntilAdmitted() async throws {
    let fixture = try ProgressHistoryFixture()
    defer { fixture.base.removeFiles() }
    let history = RecipeOrganizationHistory(repository: fixture.base.repository, sessionAdmission: { _ in false })
    try await history.open(scope: fixture.base.scope, historyURL: fixture.base.historyURL)
    do {
      _ = try await history.entry(fixture.id, operation: .submit(id: .init(), text: "note", target: nil))
      XCTFail("A competing Session delivery owns admission")
    } catch RecipeOrganizationHistoryError.ineligible {}
    XCTAssertTrue(try fixture.session().entries.isEmpty)
    XCTAssertFalse(try XCTUnwrap(history.session).status.canUndo)
    await history.close()
  }

  func testProgressDeliveryRejectsReassignedIdentityWithoutWritingTheFact() throws {
    let fixture = try ProgressHistoryFixture()
    defer { fixture.base.removeFiles() }
    let repo = fixture.base.repository
    let change = try XCTUnwrap(repo.prepareHistoryProgress(fixture.id, to: fixture.completed, in: fixture.base.scope))
    let delivery = try freeze(change, fixture: fixture)
    let fact = try XCTUnwrap(delivery.sessionFact)
    var reassigned = delivery
    reassigned.sessionFact = .init(id: .init(), authoredAt: fact.authoredAt, heads: fact.heads, payload: fact.payload)
    XCTAssertThrowsError(try repo.acceptHistory(reassigned)) { error in
      XCTAssertEqual(error as? RecipeOrganizationHistoryError, .ineligible)
    }
    XCTAssertEqual(try fixture.repository.evidence(id: fixture.id)?.facts.count, 0)
    _ = try repo.acceptHistory(delivery)
    XCTAssertEqual(try fixture.repository.evidence(id: fixture.id)?.facts.count, 1)
  }

  private func freeze(_ change: RecipeOrganizationHistoryChange, fixture: ProgressHistoryFixture)
    throws -> RecipeOrganizationHistoryDelivery {
    let scope = fixture.base.scope
    let token = HistoryToken(scope: scope.identity, generation: UUID(), sequence: 1, command: UUID())
    return try fixture.base.repository.prepareHistoryDelivery(change, memberID: UUID(), token: token, in: scope)
  }
}

private struct FutureDispositionBoundary: Encodable {
  let version: Int
  let receipt: RecipeOrganizationHistoryReceipt
}
