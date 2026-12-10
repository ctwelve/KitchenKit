// Kitchen Memory
// Copyright © 2026 the Kitchen Memory contributors.
// SPDX-License-Identifier: MIT

import Foundation
import KitchenEvidence
import UndoKit

struct RecipeDraftHistoryRequest: Codable, Sendable {
  let id: UUID
  let draftID: UUID
  let command: RecipeDraftHistoryCommand?
  let action: RecipeDraftHistoryAction

  init(draftID: UUID, command: RecipeDraftHistoryCommand) {
    id = UUID()
    self.draftID = draftID
    self.command = command
    action = command.action
  }

  init(draftID: UUID, photo: RecipeDraftHistoryAction) {
    id = UUID()
    self.draftID = draftID
    command = nil
    action = photo
  }
}

/// Only the accepted direction and delivery identity are retained in the draft document.
/// The actionable operation payload lives in UndoKit, not in a second timeline.
struct RecipeDraftHistoryWitness: Codable, Equatable {
  let id: UUID
  let token: OrganizationHistoryToken
  let firstSequence: Int64
  let isForward: Bool
}

@MainActor
final class RecipeDraftHistoryHost: MainActorHistoryOperationHandler {
  typealias Command = RecipeDraftHistoryRequest
  typealias Effect = RecipeDraftHistoryChange

  private struct Delivery: Codable {
    let version: Int
    let token: OrganizationHistoryToken
    let memberID: UUID
    let change: Effect

    func outcome(media: RecipeDraftPhotoStore) -> HistoryTypedOutcome<Effect> {
      .accepted([
        HistoryTypedEffect(memberID: memberID, undo: change.inverse, redo: change,
          resources: media.references(change.mediaKeys)),
      ])
    }
  }

  let drafts: RecipeDrafts
  private let scope: RecipeOrganizationHistoryScope
  private let pendingURL: URL
  private let ownerAdmission: HistoryOwnerAdmission
  private var pending: Delivery?
  let photoStore: RecipeDraftPhotoStore
  var stagedPhotos: [UUID: RecipeDraftPhotoPreparation] = [:]
  var photoFailures: Set<UUID> = []
  var mediaMaintenanceIsRunning = false

  init(drafts: RecipeDrafts, scope: RecipeOrganizationHistoryScope, pendingURL: URL,
       ownerAdmission: HistoryOwnerAdmission = .unrestricted) {
    self.drafts = drafts
    self.scope = scope
    self.pendingURL = pendingURL
    self.ownerAdmission = ownerAdmission
    photoStore = RecipeDraftPhotoStore(
      directory: RecipeDraftPhotoStore.objects(in: pendingURL.deletingLastPathComponent()),
      id: derivedID(namespace: scope.identity, kind: "draft-media", source: scope.identity))
  }

  func operation() throws -> HistoryOperation<Command> {
    if FileManager.default.fileExists(atPath: pendingURL.path) {
      let saved = try JSONDecoder().decode(Delivery.self, from: Data(contentsOf: pendingURL))
      guard saved.version == 1, saved.token.scope == scope.identity else {
        throw RecipeOrganizationHistoryError.invalidScope
      }
      pending = saved
    }
    return try HistoryOperation(operation: "kitchenmemory.recipe-draft", commandCodec: .json(),
      effectCodec: .json(), handler: self, fingerprint: { try OrganizationCoding.digest($0) }, metadata: { requests in
        let payload = requests.first.flatMap { request in
          try? OrganizationCoding.encode(RecipeDraftHistoryPresentation(
            draftID: request.draftID, action: request.action, commandID: request.id))
        }
        return HistoryOperationMetadata(presentation: payload.map {
          HistoryPayload(family: RecipeDraftHistoryPresentation.family, data: $0)
        })
      })
  }

  func apply(_ commands: [(UUID, Command)], context: HistoryOperationContext) async -> HistoryTypedOutcome<Effect> {
    await dispatch(token: context.token) { prepareAndApply(commands, token: context.token) }
  }

  private func prepareAndApply(_ commands: [(UUID, Command)], token: HistoryToken) -> HistoryTypedOutcome<Effect> {
    guard commands.count == 1, let (member, request) = commands.first,
          let draft = drafts.editableDraft(request.draftID) else { return .rejected }
    let change: Effect
    if let command = request.command {
      guard let prepared = Effect.prepare(command, for: draft, id: request.id) else { return .rejected }
      change = prepared
    } else {
      do {
        guard let prepared = try stagedPhotos[request.id]?.prepare(in: draft, store: photoStore)
        else { return .rejected }
        change = Effect(id: request.id, draftID: draft.id, isForward: true, edit: .photo(prepared))
      } catch {
        photoFailures.insert(request.id)
        return .rejected
      }
    }
    return deliver(change, member: member, token: token, inverse: false)
  }

  func undo(_ effects: [(UUID, Effect)], context: HistoryOperationContext) async -> HistoryTypedOutcome<Effect> {
    await dispatch(token: context.token) { compensate(effects, token: context.token) }
  }

  func redo(_ effects: [(UUID, Effect)], context: HistoryOperationContext) async -> HistoryTypedOutcome<Effect> {
    await dispatch(token: context.token) { compensate(effects, token: context.token) }
  }

  func ownsPendingOutcome(for token: HistoryToken) -> Bool {
    pending?.token == OrganizationHistoryToken(token)
  }

  func outcome(for token: HistoryToken) async -> HistoryTypedOutcome<Effect> {
    retainedOutcome(for: token) ?? .unresolved
  }

  private func dispatch(token: HistoryToken, _ operation: () -> HistoryTypedOutcome<Effect>) async
    -> HistoryTypedOutcome<Effect> {
    if !ownerAdmission.isAdmitted || Task.isCancelled,
       let retained = retainedOutcome(for: token), case .accepted = retained { return retained }
    return await ownerAdmission.perform(operation) ?? retainedOutcome(for: token) ?? .rejected
  }

  private func retainedOutcome(for token: HistoryToken) -> HistoryTypedOutcome<Effect>? {
    guard let pending, pending.token == OrganizationHistoryToken(token) else { return nil }
    guard drafts.storageIsAvailable else { return .unresolved }
    let witness = drafts.drafts.first { $0.id == pending.change.draftID }?
      .draftHistoryWitness(id: pending.change.id, scope: pending.token.scope, generation: pending.token.generation)
    return witness?.token == pending.token ? pending.outcome(media: photoStore) : .rejected
  }

  /// A non-executing availability proof. Directional evidence never replaces
  /// operation-specific eligibility checks at actual delivery.
  func isProved(_ presentation: RecipeDraftHistoryPresentation, wasForward: Bool, generation: UUID) -> Bool {
    let witness = drafts.editableDraft(presentation.draftID)?
      .draftHistoryWitness(id: presentation.commandID, scope: scope.identity, generation: generation)
    return witness?.isForward == wasForward
  }

  private func compensate(_ effects: [(UUID, Effect)], token: HistoryToken) -> HistoryTypedOutcome<Effect> {
    guard effects.count == 1, let (member, effect) = effects.first else { return .rejected }
    return deliver(effect, member: member, token: token, inverse: true)
  }

  private func deliver(_ change: Effect, member: UUID, token: HistoryToken,
                       inverse: Bool) -> HistoryTypedOutcome<Effect> {
    let retainedToken = OrganizationHistoryToken(token)
    guard retainedToken.scope == scope.identity, let draft = drafts.editableDraft(change.draftID) else {
      return .rejected
    }
    let previous = draft.draftHistoryWitness(id: change.id, scope: token.scope, generation: token.generation)
    if previous?.token == retainedToken, let pending, pending.token == retainedToken {
      return pending.outcome(media: photoStore)
    }
    if inverse {
      // A finalized UndoKit group alone cannot prove a failed draft write survived relaunch.
      guard let previous, previous.isForward != change.isForward else { return .rejected }
    }
    var edited = draft.session
    guard change.apply(to: &edited, media: photoStore) else { return .rejected }
    let delivery = Delivery(version: 1, token: retainedToken, memberID: member, change: change)
    do {
      try FileManager.default.createDirectory(
        at: pendingURL.deletingLastPathComponent(), withIntermediateDirectories: true)
      try OrganizationCoding.encode(delivery).write(to: pendingURL, options: .atomic)
      pending = delivery
    } catch {
      return .rejected
    }

    // Live draft acceptance is intentional even when its storage is unavailable. The
    // same write covers contents and evidence, so a recovered draft never guesses.
    if !inverse {
      drafts.drafts.forEach { $0.abandonDraftRedoWitnesses(scope: token.scope, generation: token.generation) }
      // Keep newly available reference bytes in the same write as the accepted gallery change.
      stagedPhotos[change.id]?.retainAdoptedReference(in: draft)
    }
    draft.acceptDraftHistory(edited, witness: RecipeDraftHistoryWitness(
      id: change.id, token: retainedToken, firstSequence: previous?.firstSequence ?? token.sequence,
      isForward: change.isForward))
    return delivery.outcome(media: photoStore)
  }
}

extension RecipeDrafts {
  func editableDraft(_ id: UUID) -> RecipeEditingDraft? {
    guard storageIsAvailable, let draft = drafts.first(where: { $0.id == id }),
          draft.pendingSave == nil else { return nil }
    return draft
  }
}
