// Kitchen Memory
// Copyright © 2026 the Kitchen Memory contributors.
// SPDX-License-Identifier: MIT

import Foundation
import KitchenEvidence

@MainActor
extension CookingSessions {
  /// Proves ordinary disposition acceptance by its exact immutable identity,
  /// independently of any subsequent visibility change.
  public func acceptedHistoryDisposition(_ id: UUID, sessionID: CookingSession.ID, deleting: Bool,
                                         observedDeletionIDs: [SessionDeletion.ID]) throws -> Bool {
    guard let evidence = try retainedEvidence(id: sessionID), evidenceBelongsToKitchen(evidence) else { return false }
    if deleting {
      return evidence.deletions.contains { $0.id.rawValue == id && $0.kitchenID == kitchenID }
    }
    let observed = Set(observedDeletionIDs)
    guard !observed.isEmpty, observed.count == observedDeletionIDs.count else { return false }
    let commandID = RestoreCookingSessionIntention.ID(rawValue: id)
    // Each resolution ID commits to both the command and the resolved deletion.
    // Recover the command's whole accepted set before comparing, not a subset.
    let accepted = evidence.restorations.filter { resolution in
      resolution.sessionID == sessionID && resolution.kitchenID == kitchenID
        && resolution.id == dispositionFactory.resolutionID(commandID: commandID, deletionID: resolution.deletionID)
    }
    return Set(accepted.map(\.deletionID)) == observed
  }

  /// Proves the exact authored submission even if a later Fact hides or revises it.
  public func acceptedHistoryEntrySubmission(_ id: SessionEntry.ID, sessionID: CookingSession.ID,
                                             text: String, target: SessionProgressTarget?) throws -> Bool {
    guard let evidence = try retainedEvidence(id: sessionID), evidenceBelongsToKitchen(evidence),
          let fact = evidence.facts.first(where: { $0.id.rawValue == id.rawValue }),
          fact.kitchenID == kitchenID, fact.kind == SessionFact.Kind.sessionEntry.rawValue,
          fact.targetSnapshotElementID == target?.rawIdentifier,
          case let .sessionEntry(.submit(entryID, authoredText)) = try SessionFactPayloadCodec.decode(
            formatVersion: fact.payloadFormatVersion, data: fact.payloadData) else { return false }
    return entryID == id && authoredText.utf8.elementsEqual(text.utf8)
  }

  func performDelete(
    _ intention: DeleteCookingSessionIntention
  ) throws -> CookingSessionCommandResult {
    let evidence = try requiredEvidence(id: intention.sessionID)
    if let existing = evidence.deletions.first(where: { $0.id == intention.deletionID }) {
      guard evidence.deletions.filter({ $0.id == intention.deletionID }).allSatisfy({
        $0 == existing
      }),
        existing.sessionID == intention.sessionID,
        existing.kitchenID == kitchenID,
        existing.deletedAt == intention.deletedAt
      else { throw CookingSessionLogicError.intentionIdentityCollision }
      return try classifiedResult(id: intention.sessionID)
    }
    let projected = SessionEvidenceProjector.project(evidence)
    guard case .session = projected else { return attention(from: projected) }
    let deletion = try dispositionFactory.deletion(
      intention: intention,
      kitchenID: kitchenID,
      evidence: evidence
    )
    do {
      try sessionRepository.append(.delete(deletion))
    } catch {
      throw CookingSessionLogicError.sessionWriteFailed
    }
    return try classifiedResult(id: intention.sessionID)
  }

  func performRestore(
    _ intention: RestoreCookingSessionIntention
  ) throws -> CookingSessionCommandResult {
    let evidence = try requiredEvidence(id: intention.sessionID)
    guard !intention.observedDeletionIDs.isEmpty,
          Set(intention.observedDeletionIDs).count == intention.observedDeletionIDs.count
    else { throw CookingSessionLogicError.invalidIntention }
    let factory = dispositionFactory
    let observed = Set(intention.observedDeletionIDs)
    let retried = intention.observedDeletionIDs.compactMap { deletionID
      -> SessionDeletionResolutionEvidence? in
      let identifier = factory.resolutionID(commandID: intention.id, deletionID: deletionID)
      return evidence.restorations.first { $0.id == identifier }
    }
    if !retried.isEmpty {
      guard retried.count == intention.observedDeletionIDs.count,
            retried.allSatisfy({ resolution in
        resolution.sessionID == intention.sessionID
          && resolution.kitchenID == kitchenID
          && resolution.restoredAt == intention.restoredAt
          && observed.contains(resolution.deletionID)
      }) else { throw CookingSessionLogicError.intentionIdentityCollision }
      return try classifiedResult(id: intention.sessionID)
    }
    let projected = SessionEvidenceProjector.project(evidence)
    guard case let .session(session) = projected else { return attention(from: projected) }
    guard case .deleted = session.disposition else { return .attention(.restoreNotNeeded) }
    let resolved = Set(evidence.restorations.map(\.deletionID))
    let unresolved = IdentityCollection.stableUnique(evidence.deletions, id: \.id)
      .filter { !resolved.contains($0.id) }
      .sorted { $0.id.rawValue.uuidString < $1.id.rawValue.uuidString }
    guard !unresolved.isEmpty else { return .attention(.restoreNotNeeded) }
    guard unresolved.map(\.id) == intention.observedDeletionIDs else {
      return .attention(.competingDeletions(unresolved.map(\.id)))
    }
    let restorations = try factory.restorations(
      intention: intention,
      kitchenID: kitchenID,
      deletions: unresolved,
      evidence: evidence
    )
    do {
      try sessionRepository.append(.restore(restorations))
    } catch {
      throw CookingSessionLogicError.sessionWriteFailed
    }
    return try classifiedResult(id: intention.sessionID)
  }
}
