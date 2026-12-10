// Kitchen Memory
// Copyright © 2026 the Kitchen Memory contributors.
// SPDX-License-Identifier: MIT

import Foundation

@MainActor
public extension CookingSessions {
  /// Appends one ordered batch, with usable processed bytes in the same local transaction.
  /// Retrying the exact Fact identity may replenish its bytes but cannot add a second batch.
  func attachPhotos(_ inputs: [SessionPhotoInput], intention: SessionFactIntention)
    throws -> CookingSessionCommandResult {
    guard let assets = sessionRepository as? any SessionPhotoPayloadRepository, !inputs.isEmpty,
          Set(inputs.map(\.photo.id)).count == inputs.count else { throw CookingSessionLogicError.invalidIntention }
    let retained = try requiredEvidence(id: intention.sessionID)
    let photos = inputs.map(\.photo)
    let description = SessionFactDescription(kind: .sessionPhoto, payload: .sessionPhoto(.attach(photos)), target: nil)
    let payloads = inputs.map { SessionPhotoPayloadEvidence(kitchenID: kitchenID,
      sessionID: intention.sessionID, input: $0) }
    guard payloads.allSatisfy(\.matchesDigest) else { throw CookingSessionLogicError.invalidIntention }
    if let existing = retained.facts.first(where: { $0.id == intention.id }) {
      guard retained.facts.filter({ $0.id == intention.id }).allSatisfy({ $0 == existing }),
            try commandFactory.matchesRetry(existing, intention: intention, kitchenID: kitchenID,
              description: description) else { throw CookingSessionLogicError.intentionIdentityCollision }
      let missing = try zip(photos, payloads).compactMap { photo, payload in
        try assets.photoBytes(kitchenID: kitchenID, sessionID: intention.sessionID, photo: photo) == nil ? payload : nil
      }
      if !missing.isEmpty { try appendPhotoTransaction(.replenishPhotos(missing)) }
      return try classifiedResult(id: intention.sessionID)
    }
    let projected = SessionEvidenceProjector.project(retained)
    guard case let .session(session) = projected else { return attention(from: projected) }
    guard session.lifecycle == .active, session.disposition == .ordinary else {
      return .attention(.commandNotAllowed(lifecycle: session.lifecycle))
    }
    let fact = try commandFactory.fact(intention: intention, kitchenID: kitchenID,
      description: description, evidence: retained)
    var updated = retained
    updated.facts.append(fact)
    guard case .session = SessionEvidenceProjector.project(updated) else {
      throw CookingSessionLogicError.invalidIntention
    }
    try appendPhotoTransaction(.attachPhotos(fact, payloads))
    return try classifiedResult(id: intention.sessionID)
  }

  /// Resolves exact processed bytes from a retained attachment in this Kitchen.
  /// A missing or invalid payload does not change the attachment's accepted metadata.
  func photoBytes(_ photo: SessionPhoto, sessionID: CookingSession.ID) throws -> Data? {
    let evidence = try requiredEvidence(id: sessionID)
    guard let assets = sessionRepository as? any SessionPhotoPayloadRepository,
          originalPhoto(photo.id, in: evidence)?.digest == photo.digest else { return nil }
    return try assets.photoBytes(kitchenID: kitchenID, sessionID: sessionID, photo: photo)
  }

  /// Changes a present photo's caption and target without modifying its private bytes.
  func revisePhoto(_ id: SessionPhoto.ID, caption: String?, target: SessionProgressTarget?,
                   intention: SessionFactIntention) throws -> CookingSessionCommandResult {
    let evidence = try requiredEvidence(id: intention.sessionID)
    guard var photo = originalPhoto(id, in: evidence) else { throw CookingSessionLogicError.invalidIntention }
    photo.caption = caption
    photo.target = target
    return try performPhotoChange(.init(id: id, photo: photo), intention: intention, evidence: evidence)
  }

  /// Hides a photo without removing its accepted metadata, payload, or preceding Facts.
  func withdrawPhoto(_ id: SessionPhoto.ID, intention: SessionFactIntention) throws -> CookingSessionCommandResult {
    let evidence = try requiredEvidence(id: intention.sessionID)
    guard originalPhoto(id, in: evidence) != nil else { throw CookingSessionLogicError.invalidIntention }
    return try performPhotoChange(.init(id: id, photo: nil), intention: intention, evidence: evidence)
  }

  /// Resolves one reviewed photo conflict outside ordinary Undo while retaining every earlier Fact.
  internal func resolvePhotoConflict(_ resolution: SessionPhotoConflictResolution, intention: SessionFactIntention)
    throws -> CookingSessionCommandResult {
    guard resolution.hasCompetingFacts else { throw CookingSessionLogicError.invalidIntention }
    let evidence = try requiredEvidence(id: intention.sessionID)
    let description = SessionFactDescription(kind: .sessionPhoto,
      payload: .sessionPhoto(.resolve(resolution)), target: nil)
    if try retainedPhotoFact(intention, description: description, evidence: evidence) {
      return try classifiedResult(id: intention.sessionID)
    }
    let projected = SessionEvidenceProjector.project(evidence)
    guard case let .session(session) = projected else { return attention(from: projected) }
    guard session.lifecycle == .active, session.disposition == .ordinary else {
      return .attention(.commandNotAllowed(lifecycle: session.lifecycle))
    }
    let replacement = resolution.replacement
    let conflict = session.conflicts.first {
      if case let .photo(id, _, _) = $0 { return id == replacement.id }
      return false
    }
    guard case let .photo(_, observed, candidates)? = conflict, observed == resolution.observedFactIDs else {
      return .attention(.photoConflictConsentChanged)
    }
    if let photo = replacement.photo, !candidates.contains(photo) { throw CookingSessionLogicError.invalidIntention }
    return try appendPhotoActivity(intention, description: description, evidence: evidence)
  }

  private func originalPhoto(_ id: SessionPhoto.ID, in evidence: SessionEvidence) -> SessionPhoto? {
    for fact in evidence.facts {
      guard fact.kind == SessionFact.Kind.sessionPhoto.rawValue, fact.kitchenID == kitchenID,
            fact.sessionID == evidence.sessionID, SessionDigest.sha256(fact.payloadData) == fact.payloadDigest,
            case let .sessionPhoto(.attach(photos))? = try? SessionFactPayloadCodec.decode(
              formatVersion: fact.payloadFormatVersion, data: fact.payloadData) else { continue }
      if let photo = photos.first(where: { $0.id == id }) { return photo }
    }
    return nil
  }

  private func performPhotoChange(_ change: SessionPhotoReplacement, intention: SessionFactIntention,
                                  evidence: SessionEvidence) throws -> CookingSessionCommandResult {
    let description = SessionFactDescription(kind: .sessionPhoto,
      payload: .sessionPhoto(.change([change])), target: nil)
    if try retainedPhotoFact(intention, description: description, evidence: evidence) {
      return try classifiedResult(id: intention.sessionID)
    }
    let projected = SessionEvidenceProjector.project(evidence)
    guard case let .session(session) = projected else { return attention(from: projected) }
    guard session.lifecycle == .active, session.disposition == .ordinary else {
      return .attention(.commandNotAllowed(lifecycle: session.lifecycle))
    }
    let conflicts = session.conflicts.filter {
      if case let .photo(id, _, _) = $0 { return id == change.id }
      return false
    }
    guard conflicts.isEmpty else { return .attention(.conflicts(conflicts)) }
    let current = session.photos.first { $0.id == change.id }
    guard current != change.photo else { return .accepted(session) }
    guard current != nil else { throw CookingSessionLogicError.invalidIntention }
    return try appendPhotoActivity(intention, description: description, evidence: evidence)
  }

  private func retainedPhotoFact(_ intention: SessionFactIntention, description: SessionFactDescription,
                                 evidence: SessionEvidence) throws -> Bool {
    guard let existing = evidence.facts.first(where: { $0.id == intention.id }) else { return false }
    guard evidence.facts.filter({ $0.id == intention.id }).allSatisfy({ $0 == existing }),
          try commandFactory.matchesRetry(existing, intention: intention, kitchenID: kitchenID,
            description: description) else { throw CookingSessionLogicError.intentionIdentityCollision }
    return true
  }

  private func appendPhotoActivity(_ intention: SessionFactIntention, description: SessionFactDescription,
                                   evidence: SessionEvidence) throws -> CookingSessionCommandResult {
    let fact = try commandFactory.fact(intention: intention, kitchenID: kitchenID,
      description: description, evidence: evidence)
    var updated = evidence
    updated.facts.append(fact)
    guard case .session = SessionEvidenceProjector.project(updated) else {
      throw CookingSessionLogicError.invalidIntention
    }
    try appendPhotoTransaction(.activity(fact))
    return try classifiedResult(id: intention.sessionID)
  }

  private func appendPhotoTransaction(_ transaction: CookingSessionTransaction) throws {
    do { try sessionRepository.append(transaction) } catch { throw CookingSessionLogicError.sessionWriteFailed }
  }
}
