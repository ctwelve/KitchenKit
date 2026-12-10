// Kitchen Memory
// Copyright © 2026 the Kitchen Memory contributors.
// SPDX-License-Identifier: MIT

import CoreData
import Foundation

extension CoreDataRecipeOrganizationRepository {
  public func prepareHistoryEntry(
    _ sessionID: CookingSession.ID, operation: SessionEntryHistoryOperation, in scope: RecipeOrganizationHistoryScope
  ) throws -> RecipeOrganizationHistoryChange? {
    let context = container.newSiblingContext()
    try validateHistoryScope(scope, context: context)
    let (evidence, session) = try entryEditableHistorySession(sessionID, scope: scope, context: context)
    let intention = try entryHistoryValues(operation, session: session)
    if let before = intention.before, let after = intention.after, before.hasExactValue(after) { return nil }
    if let entry = intention.after { try validateEntryValue(entry, session: session) }
    return .init(sessionEntry: SessionEntryHistoryChange(sessionID: sessionID, recipeID: evidence.roots[0].recipeID,
      entryID: intention.id, kind: intention.kind, before: intention.before, after: intention.after,
      baseline: try sessionHistoryWitness(evidence), originalSubmission: intention.kind == .submit))
  }

  private func entryHistoryValues(_ operation: SessionEntryHistoryOperation, session: CookingSessionProjection)
    throws -> EntryHistoryValues {
    switch operation {
    case let .submit(id, text, target):
      return .init(id: id, kind: .submit, before: nil, after: .init(id: id, target: target, text: text))
    case let .withdraw(id):
      return .init(id: id, kind: .withdraw, before: try ordinaryEntry(id, session: session), after: nil)
    case let .revise(id, text, target):
      return .init(id: id, kind: .revise, before: try ordinaryEntry(id, session: session),
        after: .init(id: id, target: target, text: text))
    case let .retarget(id, target):
      let before = try ordinaryEntry(id, session: session)
      return .init(id: id, kind: .retarget, before: before, after: .init(id: id, target: target, text: before.text))
    }
  }

  private func ordinaryEntry(_ id: SessionEntry.ID, session: CookingSessionProjection) throws -> SessionEntry {
    guard let entry = session.entries.first(where: { $0.id == id }) else {
      throw RecipeOrganizationHistoryError.ineligible
    }
    return entry
  }

  func entryEditableHistorySession(
    _ id: CookingSession.ID, scope: RecipeOrganizationHistoryScope, context: NSManagedObjectContext
  ) throws -> (SessionEvidence, CookingSessionProjection) {
    let (evidence, session) = try readableHistorySession(id, scope: scope, context: context)
    guard session.lifecycle == .active, session.disposition == .ordinary else {
      throw RecipeOrganizationHistoryError.ineligible
    }
    return (evidence, session)
  }

  func validateSessionEntryHistory(
    _ change: SessionEntryHistoryChange, delivery: RecipeOrganizationHistoryDelivery,
    session: CookingSessionProjection, evidence: SessionEvidence, receipts: [RecipeOrganizationHistoryReceipt]
  ) throws {
    guard !session.conflicts.contains(where: {
      if case let .entry(id, _, _) = $0 { return id == change.entryID }
      return false
    }) else { throw RecipeOrganizationHistoryError.ineligible }
    let current = session.entries.first { $0.id == change.entryID }
    if let before = change.before {
      guard current?.hasExactValue(before) == true else { throw RecipeOrganizationHistoryError.ineligible }
    } else {
      guard current == nil else { throw RecipeOrganizationHistoryError.ineligible }
      if change.originalSubmission {
        guard !evidence.facts.contains(where: { $0.id.rawValue == change.entryID.rawValue }) else {
          throw RecipeOrganizationHistoryError.ineligible
        }
      } else {
        try validateHistoryEntryWithdrawal(change, delivery: delivery, evidence: evidence, receipts: receipts)
      }
    }
    if let after = change.after { try validateEntryValue(after, session: session) }
    guard change.before?.id == change.entryID || change.before == nil,
          change.after?.id == change.entryID || change.after == nil,
          change.before != nil || change.after != nil else { throw RecipeOrganizationHistoryError.invalidEvidence }
  }

  func entryHistoryMeaning(_ change: SessionEntryHistoryChange) -> SessionFactDescription {
    let operation: SessionEntryOperation
    if let after = change.after {
      operation = change.originalSubmission ? .submit(entryID: change.entryID, text: after.text)
        : .revise(entryID: change.entryID, text: after.text)
    } else {
      operation = .withdraw(entryID: change.entryID)
    }
    return SessionFactDescription(kind: .sessionEntry, payload: .sessionEntry(operation),
      target: change.after?.target?.rawIdentifier)
  }

  private func validateHistoryEntryWithdrawal(
    _ change: SessionEntryHistoryChange, delivery: RecipeOrganizationHistoryDelivery, evidence: SessionEvidence,
    receipts: [RecipeOrganizationHistoryReceipt]
  ) throws {
    let previous = receipts.filter {
      $0.delivery.scope == delivery.scope && $0.delivery.token.generation == delivery.token.generation
        && $0.delivery.change.sessionEntry?.sessionID == change.sessionID
        && $0.delivery.change.sessionEntry?.entryID == change.entryID
    }.max { $0.delivery.token.sequence < $1.delivery.token.sequence }
    guard let previous, previous.delivery.change.sessionEntry?.after == nil,
          let frozen = previous.delivery.sessionFact,
          let fact = evidence.facts.first(where: { $0.id == frozen.id }),
          fact.causalHeadsData == frozen.heads, fact.authoredAt == frozen.authoredAt,
          fact.payloadData == frozen.payload?.data, fact.payloadDigest == frozen.payload?.digest,
          case let .sessionEntry(.withdraw(id)) = try SessionFactPayloadCodec.decode(
            formatVersion: fact.payloadFormatVersion, data: fact.payloadData), id == change.entryID else {
      throw RecipeOrganizationHistoryError.ineligible
    }
    // The full witness separately excludes any unaccounted evidence accepted
    // since this withdrawal, including a competing withdrawal or revision.
  }

  private func validateEntryValue(_ entry: SessionEntry, session: CookingSessionProjection) throws {
    guard !entry.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
      throw RecipeOrganizationHistoryError.ineligible
    }
    let valid: Bool
    switch entry.target {
    case .none: valid = true
    case let .ingredient(id):
      valid = session.snapshot.ingredientSections.flatMap(\.ingredients).contains { $0.id == id }
    case let .instruction(id):
      valid = session.snapshot.instructionSections.flatMap(\.steps).contains { $0.id == id }
    }
    guard valid else { throw RecipeOrganizationHistoryError.ineligible }
  }
}

private struct EntryHistoryValues {
  let id: SessionEntry.ID
  let kind: SessionEntryHistoryChange.Kind
  let before: SessionEntry?
  let after: SessionEntry?
}
