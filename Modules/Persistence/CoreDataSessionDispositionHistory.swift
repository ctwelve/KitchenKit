// Kitchen Memory
// Copyright © 2026 the Kitchen Memory contributors.
// SPDX-License-Identifier: MIT

import CoreData
import Foundation
import KitchenEvidence

extension CoreDataRecipeOrganizationRepository: SessionHistoryRepository {
  public func prepareHistoryDisposition(
    _ sessionID: CookingSession.ID, deleting: Bool, intentionID: UUID,
    observedDeletionIDs: [SessionDeletion.ID], in scope: RecipeOrganizationHistoryScope
  ) throws -> RecipeOrganizationHistoryChange? {
    let context = container.newSiblingContext()
    try validateHistoryScope(scope, context: context)
    let (evidence, session) = try readableHistorySession(sessionID, scope: scope, context: context)
    guard (session.disposition == .ordinary) == deleting else { return nil }
    let observed = observedDeletionIDs.sorted { $0.rawValue.uuidString < $1.rawValue.uuidString }
    guard deleting ? observed.isEmpty : observed == unresolvedDispositionEvidence(evidence).map(\.id) else {
      throw RecipeOrganizationHistoryError.ineligible
    }
    return .init(sessionDisposition: SessionDispositionHistoryChange(id: intentionID, sessionID: sessionID,
      recipeID: evidence.roots[0].recipeID, deleting: deleting, observedDeletionIDs: observed,
      baseline: try sessionHistoryWitness(evidence), stage: .boundary))
  }

  public func historyHasAdoptedDisposition(
    _ receipt: RecipeOrganizationHistoryReceipt, generation: UUID, in scope: RecipeOrganizationHistoryScope
  ) throws -> Bool {
    guard receipt.delivery.scope == scope else { throw RecipeOrganizationHistoryError.invalidScope }
    return try historyReceipts(in: scope.kitchenID, context: container.newSiblingContext()).contains {
      $0.delivery.scope == scope && $0.delivery.token.generation == generation
        && $0.delivery.change.sessionDisposition?.stage == .adoption(receipt.delivery.token)
    }
  }

  func sessionDispositionRetiredGeneration(
    _ scope: RecipeOrganizationHistoryScope, generation: UUID, receipts: [RecipeOrganizationHistoryReceipt]
  ) -> Bool {
    receipts.contains {
      $0.delivery.scope == scope && $0.delivery.token.generation == generation
        && $0.delivery.change.sessionDisposition?.stage == .boundary
    }
  }

  func prepareDispositionEvidence(
    _ change: SessionDispositionHistoryChange, token: OrganizationHistoryToken, command: RecipeOrganizationCommand,
    evidence: SessionEvidence, receipts: [RecipeOrganizationHistoryReceipt]
  ) throws -> SessionDispositionHistoryEvidence {
    if case .adoption = change.stage { return .adoption }
    return try prepareSharedDisposition(change, token: token, command: command, evidence: evidence, receipts: receipts)
      .witness
  }

  private func prepareSharedDisposition(
    _ change: SessionDispositionHistoryChange, token: OrganizationHistoryToken, command: RecipeOrganizationCommand,
    evidence: SessionEvidence, receipts: [RecipeOrganizationHistoryReceipt]
  ) throws -> PreparedSharedDisposition {
    let factory = CookingSessionDispositionFactory(commands: CookingSessionCommandFactory(
      encoding: CanonicalCookingSessionEncoding()))
    if change.deleting {
      let marker = try factory.deletion(intention: .init(deletionID: .init(rawValue: change.evidenceID(for: token)),
        sessionID: change.sessionID, deletedAt: command.authoredAt), kitchenID: command.kitchenID, evidence: evidence)
      return .delete(marker)
    }
    let unresolved = unresolvedDispositionEvidence(evidence)
    let consent = change.stage == .boundary ? change.observedDeletionIDs
      : compensationDeletionIDs(change, token: token, receipts: receipts)
    guard !consent.isEmpty, unresolved.map(\.id) == consent else { throw RecipeOrganizationHistoryError.ineligible }
    let intention = RestoreCookingSessionIntention(id: .init(rawValue: change.evidenceID(for: token)),
      sessionID: change.sessionID, restoredAt: command.authoredAt, observedDeletionIDs: consent)
    let markers = try factory.restorations(intention: intention, kitchenID: command.kitchenID,
      deletions: unresolved, evidence: evidence)
    guard let first = markers.first else { throw RecipeOrganizationHistoryError.ineligible }
    return .restore(markers, heads: first.dispositionHeadsData)
  }

  func applyDispositionHistory(
    _ delivery: RecipeOrganizationHistoryDelivery, evidence: inout SessionEvidence, session: CookingSessionProjection,
    receipts: [RecipeOrganizationHistoryReceipt], context: NSManagedObjectContext
  ) throws {
    guard let change = delivery.change.sessionDisposition, let frozen = delivery.sessionDispositionEvidence,
          delivery.sessionFact == nil else {
      throw RecipeOrganizationHistoryError.invalidEvidence
    }
    if case let .adoption(originalToken) = change.stage {
      try validateDispositionAdoption(change, token: originalToken, delivery: delivery,
        frozen: frozen, receipts: receipts)
      return
    }
    guard (session.disposition == .ordinary) == change.deleting else {
      throw RecipeOrganizationHistoryError.ineligible
    }
    let prepared = try prepareSharedDisposition(change, token: delivery.token, command: delivery.command,
      evidence: evidence, receipts: receipts)
    guard prepared.witness == frozen else { throw RecipeOrganizationHistoryError.ineligible }
    let transaction = try prepared.append(to: &evidence)
    guard case let .session(after) = SessionEvidenceProjector.project(evidence),
          after.lifecycle == session.lifecycle, (after.disposition != .ordinary) == change.deleting else {
      throw RecipeOrganizationHistoryError.ineligible
    }
    let records = try transaction.records()
    try records.validateForPersistence()
    CoreDataCookingSessionRepository(context: context).insert(records)
  }

  private func validateDispositionAdoption(
    _ change: SessionDispositionHistoryChange, token: OrganizationHistoryToken,
    delivery: RecipeOrganizationHistoryDelivery, frozen: SessionDispositionHistoryEvidence,
    receipts: [RecipeOrganizationHistoryReceipt]
  ) throws {
    guard frozen == .adoption, token.generation != delivery.token.generation,
          let original = receipts.first(where: { $0.delivery.token == token && $0.delivery.scope == delivery.scope }),
          let boundary = original.delivery.change.sessionDisposition, boundary.stage == .boundary,
          boundary.adopting(original) == change,
          !receipts.contains(where: { $0.delivery.change.sessionDisposition?.stage == .adoption(token) }),
          delivery.beforeWitness == original.afterWitness else { throw RecipeOrganizationHistoryError.ineligible }
  }

  private func compensationDeletionIDs(
    _ change: SessionDispositionHistoryChange, token: OrganizationHistoryToken,
    receipts: [RecipeOrganizationHistoryReceipt]
  ) -> [SessionDeletion.ID] {
    guard let latest = receipts.filter({ $0.delivery.token.scope == token.scope
      && $0.delivery.token.generation == token.generation
      && $0.delivery.change.sessionDisposition?.id == change.id }).max(by: {
        $0.delivery.token.sequence < $1.delivery.token.sequence
      }), let disposition = latest.delivery.change.sessionDisposition, disposition.deleting else { return [] }
    if case .adoption = disposition.stage { return [.init(rawValue: disposition.id)] }
    return [.init(rawValue: disposition.evidenceID(for: latest.delivery.token))]
  }

  private func unresolvedDispositionEvidence(_ evidence: SessionEvidence) -> [SessionDeletionEvidence] {
    let resolved = Set(evidence.restorations.map(\.deletionID))
    return IdentityCollection.stableUnique(evidence.deletions, id: \.id).filter { !resolved.contains($0.id) }
      .sorted { $0.id.rawValue.uuidString < $1.id.rawValue.uuidString }
  }
}

/// The exact evidence prepared by the disposition factory for a shared write.
private enum PreparedSharedDisposition {
  case delete(SessionDeletionEvidence)
  case restore([SessionDeletionResolutionEvidence], heads: Data)

  var witness: SessionDispositionHistoryEvidence {
    switch self {
    case let .delete(marker):
      .delete(sessionHeads: marker.sessionHeadsData, dispositionHeads: marker.dispositionHeadsData)
    case let .restore(markers, heads):
      .restore(deletionIDs: markers.map(\.deletionID), dispositionHeads: heads)
    }
  }

  func append(to evidence: inout SessionEvidence) throws -> CookingSessionTransaction {
    switch self {
    case let .delete(marker):
      guard !evidence.deletions.contains(where: { $0.id == marker.id }) else {
        throw RecipeOrganizationHistoryError.ineligible
      }
      evidence.deletions.append(marker)
      return .delete(marker)
    case let .restore(markers, _):
      guard !evidence.restorations.contains(where: { existing in markers.contains { $0.id == existing.id } }) else {
        throw RecipeOrganizationHistoryError.ineligible
      }
      evidence.restorations.append(contentsOf: markers)
      return .restore(markers)
    }
  }
}
