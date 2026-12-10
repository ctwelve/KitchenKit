// Kitchen Memory
// Copyright © 2026 the Kitchen Memory contributors.
// SPDX-License-Identifier: MIT

import CoreData
import Foundation
import UndoKit

extension CoreDataRecipeOrganizationRepository {
  public func historySessionIDs(in scope: RecipeOrganizationHistoryScope, generation: UUID)
    throws -> Set<CookingSession.ID> {
    Set(try historyReceipts(in: scope.kitchenID, context: container.newSiblingContext()).compactMap {
      $0.delivery.scope == scope && $0.delivery.token.generation == generation
        ? $0.delivery.change.sessionID : nil
    })
  }

  public func prepareHistoryProgress(
    _ sessionID: CookingSession.ID, to progress: SessionProgress, in scope: RecipeOrganizationHistoryScope
  ) throws -> RecipeOrganizationHistoryChange? {
    let context = container.newSiblingContext()
    try validateHistoryScope(scope, context: context)
    let (evidence, session) = try editableHistorySession(sessionID, scope: scope, context: context)
    let before = try historyProgress(progress.target, in: session)
    guard before.state != progress.state else { return nil }
    return RecipeOrganizationHistoryChange(sessionProgress: SessionProgressHistoryChange(sessionID: sessionID,
      recipeID: evidence.roots[0].recipeID, before: before, after: progress,
      baseline: try sessionHistoryWitness(evidence)))
  }

  public func prepareHistoryScale(
    _ sessionID: CookingSession.ID, to scale: SessionWorkingScale, in scope: RecipeOrganizationHistoryScope
  ) throws -> RecipeOrganizationHistoryChange? {
    let context = container.newSiblingContext()
    try validateHistoryScope(scope, context: context)
    let (evidence, session) = try editableHistorySession(sessionID, scope: scope, context: context)
    guard let before = session.workingScale else { throw RecipeOrganizationHistoryError.ineligible }
    guard before != scale else { return nil }
    return RecipeOrganizationHistoryChange(sessionScale: SessionScaleHistoryChange(sessionID: sessionID,
      recipeID: evidence.roots[0].recipeID, before: before, after: scale,
      baseline: try sessionHistoryWitness(evidence)))
  }

  public func prepareHistoryOutcome(
    _ sessionID: CookingSession.ID, to outcome: SessionOutcome?, in scope: RecipeOrganizationHistoryScope
  ) throws -> RecipeOrganizationHistoryChange? {
    let context = container.newSiblingContext()
    try validateHistoryScope(scope, context: context)
    let (evidence, session) = try editableHistorySession(sessionID, scope: scope, context: context)
    guard session.outcome != outcome else { return nil }
    return RecipeOrganizationHistoryChange(sessionOutcome: SessionOutcomeHistoryChange(sessionID: sessionID,
      recipeID: evidence.roots[0].recipeID, before: session.outcome, after: outcome,
      baseline: try sessionHistoryWitness(evidence)))
  }

  func prepareSessionHistoryDelivery(_ change: RecipeOrganizationHistoryChange, memberID: UUID,
                                     token: UndoKit.HistoryToken, scope: RecipeOrganizationHistoryScope)
    throws -> RecipeOrganizationHistoryDelivery {
    guard token.scope == scope.identity, let sessionID = change.sessionID else {
      throw RecipeOrganizationHistoryError.invalidScope
    }
    let repository = CoreDataCookingSessionRepository(modelContainer: container)
    guard let evidence = try repository.evidence(id: sessionID) else {
      throw RecipeOrganizationHistoryError.ineligible
    }
    let now = change.sessionPhoto?.batchDate ?? Date()
    let command = RecipeOrganizationCommand(id: token.command, kitchenID: scope.kitchenID,
      authoredAt: now, folders: [], tags: [])
    if let disposition = change.sessionDisposition {
      let receipts = try historyReceipts(in: scope.kitchenID, context: container.newSiblingContext())
      let frozen = try prepareDispositionEvidence(disposition, token: OrganizationHistoryToken(token), command: command,
        evidence: evidence, receipts: receipts)
      return RecipeOrganizationHistoryDelivery(scope: scope, token: OrganizationHistoryToken(token), memberID: memberID,
        change: change, command: command, beforeWitness: try sessionHistoryWitness(evidence),
        sessionDispositionEvidence: frozen)
    }
    let factory = CookingSessionCommandFactory(encoding: CanonicalCookingSessionEncoding())
    let heads = try factory.maximalSessionHeads(evidence)
    let entry = change.sessionEntry
    let photo = change.sessionPhoto
    let initialFactID = entry.flatMap { $0.originalSubmission ? $0.entryID.rawValue : nil } ?? photo?.batchID
    let exactPayload = entry.map { entryHistoryMeaning($0).payload } ?? photo.map { photoHistoryMeaning($0).payload }
    let frozenPayload = try exactPayload.map { SessionHistoryFactPayload(try SessionFactPayloadCodec.encode($0)) }
    return RecipeOrganizationHistoryDelivery(scope: scope, token: OrganizationHistoryToken(token), memberID: memberID,
      change: change, command: command, beforeWitness: try sessionHistoryWitness(evidence),
      sessionFact: SessionProgressHistoryFact(id: .init(rawValue: initialFactID ?? token.command), authoredAt: now,
        heads: CausalHeadsCodec.encode(heads).data, payload: frozenPayload))
  }

  func commitSessionHistory(_ delivery: RecipeOrganizationHistoryDelivery, recovery: Bool,
                            receipts: [RecipeOrganizationHistoryReceipt], context: NSManagedObjectContext,
                            photos: [SessionPhotoInput])
    throws -> RecipeOrganizationHistoryReceipt {
    try validateHistoryScope(delivery.scope, context: context)
    guard let sessionID = delivery.change.sessionID,
          delivery.token.scope == delivery.scope.identity, delivery.command.id == delivery.token.command,
          delivery.command.kitchenID == delivery.scope.kitchenID,
          delivery.command.folders.isEmpty, delivery.command.tags.isEmpty else {
      throw RecipeOrganizationHistoryError.invalidScope
    }
    let (evidence, session) = try readableHistorySession(sessionID, scope: delivery.scope, context: context)
    guard try sessionHistoryWitness(evidence) == delivery.beforeWitness,
          foldedSessionWitness(delivery.change, token: delivery.token, receipts: receipts) == delivery.beforeWitness
    else {
      throw RecipeOrganizationHistoryError.ineligible
    }
    var after = evidence
    if delivery.change.sessionDisposition != nil {
      try applyDispositionHistory(delivery, evidence: &after, session: session,
        receipts: receipts, context: context)
    } else {
      try applySessionHistoryFact(delivery, evidence: &after, session: session,
        transactionContext: (context, receipts), photos: photos)
    }
    return try saveSessionHistoryReceipt(delivery, evidence: after, recovery: recovery, context: context)
  }

  private func applySessionHistoryFact(
    _ delivery: RecipeOrganizationHistoryDelivery, evidence: inout SessionEvidence,
    session: CookingSessionProjection,
    transactionContext: (model: NSManagedObjectContext, receipts: [RecipeOrganizationHistoryReceipt]), photos: [SessionPhotoInput]
  ) throws {
    guard session.lifecycle == .active, session.disposition == .ordinary,
          let frozen = delivery.sessionFact, delivery.sessionDispositionEvidence == nil,
          frozen.authoredAt == delivery.command.authoredAt else {
      throw RecipeOrganizationHistoryError.ineligible
    }
    let (context, receipts) = transactionContext
    let meaning: SessionFactDescription
    if let photo = delivery.change.sessionPhoto {
      guard frozen.id.rawValue == (photo.batchID ?? delivery.token.command) else {
        throw RecipeOrganizationHistoryError.invalidEvidence
      }
      try validatePhotoHistory(delivery, photos: photos, session: session, receipts: receipts, context: context)
      meaning = photoHistoryMeaning(photo)
    } else if let entry = delivery.change.sessionEntry {
      guard frozen.id.rawValue == (entry.originalSubmission ? entry.entryID.rawValue : delivery.token.command) else {
        throw RecipeOrganizationHistoryError.invalidEvidence
      }
      try validateSessionEntryHistory(entry, delivery: delivery, session: session, evidence: evidence,
        receipts: receipts)
      meaning = entryHistoryMeaning(entry)
    } else {
      guard frozen.id.rawValue == delivery.token.command, session.conflicts.isEmpty else {
        throw RecipeOrganizationHistoryError.ineligible
      }
      meaning = try sessionHistoryMeaning(delivery.change, in: session)
    }
    let expected = SessionHistoryFactPayload(try SessionFactPayloadCodec.encode(meaning.payload))
    let payload = frozen.payload ?? expected
    let factory = CookingSessionCommandFactory(encoding: CanonicalCookingSessionEncoding())
    let hasExactPayload = delivery.change.sessionEntry != nil || delivery.change.sessionPhoto != nil
    guard payload == expected, (frozen.payload != nil) == hasExactPayload,
          try CausalHeadsCodec.encode(factory.maximalSessionHeads(evidence)).data == frozen.heads else {
      throw RecipeOrganizationHistoryError.invalidEvidence
    }
    let fact = SessionFactEvidence(id: frozen.id, sessionID: evidence.sessionID, kitchenID: delivery.scope.kitchenID,
      kind: meaning.kind.rawValue, targetSnapshotElementID: meaning.target,
      authoredAt: frozen.authoredAt, causalHeadsFormatVersion: 1, causalHeadsData: frozen.heads,
      payloadFormatVersion: payload.version, payloadData: payload.data, payloadDigest: payload.digest)
    evidence.facts.append(fact)
    guard case let .session(projected) = SessionEvidenceProjector.project(evidence),
          projected.lifecycle == .active, projected.conflicts == session.conflicts else {
      throw RecipeOrganizationHistoryError.ineligible
    }
    let transaction = photos.isEmpty ? CookingSessionTransaction.activity(fact) : .attachPhotos(fact, photos.map {
      SessionPhotoPayloadEvidence(kitchenID: delivery.scope.kitchenID, sessionID: fact.sessionID, input: $0)
    })
    let records = try transaction.records()
    try records.validateForPersistence()
    CoreDataCookingSessionRepository(context: context).insert(records)
  }

  private func saveSessionHistoryReceipt(
    _ delivery: RecipeOrganizationHistoryDelivery, evidence: SessionEvidence, recovery: Bool, context: NSManagedObjectContext
  ) throws -> RecipeOrganizationHistoryReceipt {
    let receipt = RecipeOrganizationHistoryReceipt(delivery: delivery,
      afterWitness: try sessionHistoryWitness(evidence))
    let action = OrganizationAction(id: recovery ? delivery.token.recoveryReceiptID : delivery.token.receiptID,
      authoredAt: delivery.command.authoredAt, observed: [],
      payload: OrganizationHistoryReceiptPayload(version: 1, receipt: receipt))
    try historyReceiptStore(recovery: recovery).append(
      action, in: delivery.scope.kitchenID, context: context
    ) { snapshot in
      guard snapshot.checkpoints.isEmpty else { throw RecipeOrganizationHistoryError.invalidEvidence }
      _ = try OrganizationEvidence(snapshot.actions)
    }
    return receipt
  }

  func sessionHistoryIsEligible(_ change: RecipeOrganizationHistoryChange, scope: RecipeOrganizationHistoryScope,
                                token: OrganizationHistoryToken, receipts: [RecipeOrganizationHistoryReceipt],
                                context: NSManagedObjectContext) throws -> Bool {
    guard let sessionID = change.sessionID else { return false }
    // Same-generation disposition compensation can hide an otherwise intact
    // Session and its later editable groups. Only folded accepted evidence can
    // explain that change. A new Fact still separately requires ordinary Active.
    do {
      let (evidence, _) = try readableHistorySession(sessionID, scope: scope, context: context)
      return try sessionHistoryWitness(evidence) == foldedSessionWitness(change, token: token, receipts: receipts)
    } catch RecipeOrganizationHistoryError.ineligible { return false }
  }

  private func sessionHistoryMeaning(_ change: RecipeOrganizationHistoryChange, in session: CookingSessionProjection)
    throws -> SessionFactDescription {
    if let outcome = change.sessionOutcome {
      guard session.outcome == outcome.before else { throw RecipeOrganizationHistoryError.ineligible }
      let replacement = outcome.after.map(SessionOutcomeChange.set) ?? .clear
      return SessionFactDescription(kind: .sessionOutcome, payload: .sessionOutcome(replacement), target: nil)
    }
    if let scale = change.sessionScale {
      guard session.workingScale == scale.before else { throw RecipeOrganizationHistoryError.ineligible }
      return SessionFactDescription(kind: .workingScale, payload: .workingScale(scale.after), target: nil)
    }
    guard let progress = change.sessionProgress, progress.before.target == progress.after.target else {
      throw RecipeOrganizationHistoryError.invalidScope
    }
    guard try historyProgress(progress.before.target, in: session) == progress.before else {
      throw RecipeOrganizationHistoryError.ineligible
    }
    return SessionFactDescription(kind: .progress, payload: .progress(progress.after.state),
      target: progress.after.target.rawIdentifier)
  }

  private func editableHistorySession(_ id: CookingSession.ID, scope: RecipeOrganizationHistoryScope,
                                      context: NSManagedObjectContext) throws -> (SessionEvidence, CookingSessionProjection) {
    let (evidence, session) = try readableHistorySession(id, scope: scope, context: context)
    guard session.lifecycle == .active, session.disposition == .ordinary, session.conflicts.isEmpty else {
      throw RecipeOrganizationHistoryError.ineligible
    }
    return (evidence, session)
  }

  func readableHistorySession(_ id: CookingSession.ID, scope: RecipeOrganizationHistoryScope,
                              context: NSManagedObjectContext) throws -> (SessionEvidence, CookingSessionProjection) {
    let repository = CoreDataCookingSessionRepository(context: context)
    guard let evidence = try repository.evidence(id: id),
          evidence.roots.allSatisfy({ $0.kitchenID == scope.kitchenID }),
          case let .session(session) = try repository.session(id: id) else {
      throw RecipeOrganizationHistoryError.ineligible
    }
    return (evidence, session)
  }

  private func historyProgress(_ target: SessionProgressTarget, in session: CookingSessionProjection)
    throws -> SessionProgress {
    let initial: SessionProgressState
    switch target {
    case let .ingredient(id):
      guard session.snapshot.ingredientSections.flatMap(\.ingredients).contains(where: { $0.id == id }) else {
        throw RecipeOrganizationHistoryError.ineligible
      }
      initial = .ingredient(.open)
    case let .instruction(id):
      guard session.snapshot.instructionSections.flatMap(\.steps).contains(where: { $0.id == id }) else {
        throw RecipeOrganizationHistoryError.ineligible
      }
      initial = .instruction(.open)
    }
    return session.progress.first { $0.target == target } ?? SessionProgress(target: target, state: initial)
  }

  private func foldedSessionWitness(_ change: RecipeOrganizationHistoryChange, token: OrganizationHistoryToken,
                                    receipts: [RecipeOrganizationHistoryReceipt]) -> Data? {
    var witness = change.sessionBaseline
    for receipt in receipts.filter({ $0.delivery.token.scope == token.scope
      && $0.delivery.token.generation == token.generation }).sorted(by: {
        $0.delivery.token.sequence < $1.delivery.token.sequence
      }) where receipt.delivery.change.sessionID == change.sessionID {
      if receipt.delivery.beforeWitness == witness { witness = receipt.afterWitness }
    }
    return witness
  }

  func sessionHistoryWitness(_ evidence: SessionEvidence) throws -> Data {
    // Immutable identities detect any newly accepted evidence, including a field unrelated to progress.
    let identities: [[UUID]] = [evidence.roots.map(\.id.rawValue), evidence.facts.map(\.id.rawValue),
      evidence.closures.map(\.id.rawValue), evidence.deletions.map(\.id.rawValue),
      evidence.restorations.map(\.id.rawValue),
    ]
    return try OrganizationCoding.encode(identities.map { Set($0).sorted { $0.uuidString < $1.uuidString } })
  }
}
