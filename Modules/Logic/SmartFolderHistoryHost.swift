// Kitchen Memory
// Copyright © 2026 the Kitchen Memory contributors.
// SPDX-License-Identifier: MIT

import Foundation
import KitchenEvidence
import UndoKit

struct SmartFolderHistoryRequest: Codable, Sendable {
  let group: UUID
  let command: SmartFolderCommand
}

struct SmartFolderHistoryEffect: Codable, Sendable {
  let folderID: SmartFolder.ID
  let group: UUID
  let anchor: SmartFolderOperation.ID
  let before: [SmartFolderOperation.Choice]
  let after: [SmartFolderOperation.Choice]
  var forward: Bool

  func direction(_ value: Bool) -> Self {
    var result = self
    result.forward = value
    return result
  }

  func operation(
    id: SmartFolderOperation.ID, evidence: SmartFolderEvidence, timeline: UUID, member: UUID
  ) -> SmartFolderOperation? {
    let own = evidence.operations.filter { $0.history?.group == group && $0.history?.timeline == timeline }
    let latest = evidence.graph.maximalNodes(among: own.map(\.id))
    let competing = evidence.operations.filter {
      $0.history?.group != group && !evidence.graph.isAncestor($0.id, of: anchor)
    }
    guard !evidence.folder.evidenceIncomplete,
          own.contains(where: { $0.id == anchor }), latest.count == 1,
          own.first(where: { $0.id == latest[0] })?.history?.forward != forward,
          !competing.contains(where: { !evidence.graph.isAncestor(anchor, of: $0.id) }),
          followsLocalHistory(competing, evidence: evidence, timeline: timeline),
          evidence.folder.variants == (forward ? before : after) else { return nil }
    return SmartFolderOperation(id: id, folderID: folderID, parents: evidence.folder.frontier,
      choices: forward ? after : before,
      history: .init(group: group, timeline: timeline, forward: forward, member: member, anchor: anchor))
  }

  private func followsLocalHistory(
    _ competing: [SmartFolderOperation], evidence: SmartFolderEvidence, timeline: UUID
  ) -> Bool {
    let baseline = evidence.operations.filter { evidence.graph.isAncestor($0.id, of: anchor) }
    return competing.allSatisfy { operation in
      guard let stamp = operation.history, stamp.timeline == timeline,
            let current = direction(for: stamp.group, in: evidence.operations, evidence: evidence, timeline: timeline)
      else { return false }
      return current == (direction(for: stamp.group, in: baseline, evidence: evidence, timeline: timeline) ?? false)
    }
  }

  private func direction(for group: UUID, in operations: [SmartFolderOperation],
                         evidence: SmartFolderEvidence, timeline: UUID) -> Bool? {
    let group = operations.filter { $0.history?.group == group && $0.history?.timeline == timeline }
    let latest = evidence.graph.maximalNodes(among: group.map(\.id))
    guard latest.count == 1 else { return nil }
    return group.first(where: { $0.id == latest[0] })?.history?.forward
  }
}

@MainActor
final class SmartFolderHistoryHost: MainActorHistoryOperationHandler {
  typealias Command = SmartFolderHistoryRequest
  typealias Effect = SmartFolderHistoryEffect

  private struct Delivery: Codable {
    var version = 1
    let token: OrganizationHistoryToken
    let member: UUID
    let operation: SmartFolderOperation
    let effect: Effect

    var outcome: HistoryTypedOutcome<Effect> {
      .accepted([HistoryTypedEffect(memberID: member, undo: effect.direction(false), redo: effect.direction(true))])
    }
  }

  private let service: SmartFolders
  private let scope: RecipeOrganizationHistoryScope
  private let url: URL
  private let ownerAdmission: HistoryOwnerAdmission
  private var pending: Delivery?
  private(set) var latestReceiptID: UUID?

  init(service: SmartFolders, scope: RecipeOrganizationHistoryScope, url: URL,
       ownerAdmission: HistoryOwnerAdmission = .unrestricted) {
    self.service = service
    self.scope = scope
    self.url = url
    self.ownerAdmission = ownerAdmission
  }

  func operation() throws -> HistoryOperation<Command> {
    guard service.kitchenID == scope.kitchenID else { throw RecipeOrganizationHistoryError.invalidScope }
    do {
      let delivery = try JSONDecoder().decode(Delivery.self, from: Data(contentsOf: url))
      guard delivery.version == 1, delivery.token.scope == scope.identity,
            delivery.operation.id.rawValue == delivery.token.receiptID,
            delivery.operation.folderID == delivery.effect.folderID else {
        throw RecipeOrganizationHistoryError.invalidScope
      }
      pending = delivery
    } catch let error as CocoaError where error.code == .fileReadNoSuchFile {}
    return try HistoryOperation(operation: "kitchenmemory.smart-folder", commandCodec: .json(), effectCodec: .json(),
      handler: self, fingerprint: { try OrganizationCoding.digest($0) }, metadata: { requests in
        let payload = requests.first.map { Data($0.command.action.rawValue.utf8) }
        return HistoryOperationMetadata(presentation: payload.map {
          HistoryPayload(family: RecipeOrganizationHistory.smartFolderPresentationFamily, data: $0)
        })
      })
  }

  func apply(_ commands: [(UUID, Command)], context: HistoryOperationContext) async -> HistoryTypedOutcome<Effect> {
    guard commands.count == 1, let (member, request) = commands.first else { return .rejected }
    do {
      return try await dispatch(context.token) { token in
        let id = SmartFolderOperation.ID(rawValue: token.receiptID)
        let command = request.command
        let retained = try service.repository.operations(for: command.id, in: scope.kitchenID)
        let stamp = SmartFolderOperation.History(group: request.group, timeline: context.token.generation,
                                                 forward: true, member: member, anchor: id)
        guard let change = try service.prepare(command, id: id, history: stamp, retained: retained)
        else { return .rejected }
        let effect = Effect(folderID: command.id, group: stamp.group, anchor: id,
                            before: change.before, after: change.operation.choices, forward: true)
        return try deliver(operation: change.operation, effect: effect, member: member, token: token)
      }
    } catch SmartFolderError.stale { return .rejected } catch { return .unresolved }
  }

  func undo(_ effects: [(UUID, Effect)], context: HistoryOperationContext) async -> HistoryTypedOutcome<Effect> {
    await compensate(effects, token: context.token)
  }

  func redo(_ effects: [(UUID, Effect)], context: HistoryOperationContext) async -> HistoryTypedOutcome<Effect> {
    await compensate(effects, token: context.token)
  }

  func ownsPendingOutcome(for token: HistoryToken) -> Bool {
    let delivery = OrganizationHistoryToken(token)
    guard delivery.scope == scope.identity else { return false }
    if pending?.token == delivery { return true }
    do {
      return try operation(for: delivery) != nil
    } catch {
      return true
    }
  }

  func outcome(for token: HistoryToken) async -> HistoryTypedOutcome<Effect> {
    do {
      return try retainedOutcome(OrganizationHistoryToken(token)) ?? .unresolved
    } catch {
      return .unresolved
    }
  }

  private func compensate(_ effects: [(UUID, Effect)], token: HistoryToken) async -> HistoryTypedOutcome<Effect> {
    guard effects.count == 1, let (member, effect) = effects.first else { return .rejected }
    do {
      return try await dispatch(token) { tokenValue in
        let retained = try service.repository.operations(for: effect.folderID, in: scope.kitchenID)
        let evidence = try SmartFolderEvidence(id: effect.folderID, operations: retained)
        let id = SmartFolderOperation.ID(rawValue: tokenValue.receiptID)
        guard let operation = effect.operation(
          id: id, evidence: evidence, timeline: token.generation, member: member
        ) else { return .rejected }
        return try deliver(operation: operation, effect: effect, member: member, token: tokenValue)
      }
    } catch { return .unresolved }
  }

  private func dispatch(_ token: HistoryToken, _ operation: (OrganizationHistoryToken) throws
    -> HistoryTypedOutcome<Effect>) async throws -> HistoryTypedOutcome<Effect> {
    let delivery = OrganizationHistoryToken(token)
    if !ownerAdmission.isAdmitted || Task.isCancelled,
       let retained = try retainedOutcome(delivery) { return retained }
    return try await ownerAdmission.perform {
      if let retained = try retainedOutcome(delivery) { return retained }
      return try operation(delivery)
    } ?? .rejected
  }

  private func retainedOutcome(_ token: OrganizationHistoryToken) throws -> HistoryTypedOutcome<Effect>? {
    guard let pending, pending.token == token else { return try reconstructOutcome(token) }
    let operations = try service.repository.operations(for: pending.operation.folderID, in: scope.kitchenID)
    let accepted = operations.filter { $0.id == pending.operation.id }
    guard !accepted.isEmpty else { return .rejected }
    guard accepted.allSatisfy({ $0 == pending.operation }) else { return .unresolved }
    latestReceiptID = pending.operation.id.rawValue
    return pending.outcome
  }

  private func operation(for token: OrganizationHistoryToken) throws -> SmartFolderOperation? {
    guard token.scope == scope.identity else { return nil }
    return try service.repository.operation(id: .init(rawValue: token.receiptID), in: scope.kitchenID)
  }

  /// The immutable operation is the authority. Its linked anchor can reconstruct
  /// typed Undo evidence if the local sidecar was lost or replaced by a later delivery.
  private func reconstructOutcome(_ token: OrganizationHistoryToken) throws -> HistoryTypedOutcome<Effect>? {
    guard let accepted = try operation(for: token) else { return nil }
    guard let stamp = accepted.history, stamp.timeline == token.value.generation,
          let member = stamp.member, let anchorID = stamp.anchor else { return .unresolved }
    let operations = try service.repository.operations(for: accepted.folderID, in: scope.kitchenID)
    let evidence = try SmartFolderEvidence(id: accepted.folderID, operations: operations)
    guard evidence.operations.contains(accepted),
          let anchor = evidence.operations.first(where: { $0.id == anchorID }),
          anchor.history?.group == stamp.group, anchor.history?.timeline == stamp.timeline,
          anchor.id == accepted.id || evidence.graph.isAncestor(anchor.id, of: accepted.id)
    else { return .unresolved }
    let baseline = evidence.operations.filter { evidence.graph.isAncestor($0.id, of: anchor.id) }
    let before = baseline.isEmpty ? [.deleted]
      : try SmartFolderEvidence(id: accepted.folderID, operations: baseline).folder.variants
    guard accepted.choices == (stamp.forward ? anchor.choices : before) else { return .unresolved }
    let effect = Effect(folderID: accepted.folderID, group: stamp.group, anchor: anchor.id,
                        before: before, after: anchor.choices, forward: stamp.forward)
    latestReceiptID = accepted.id.rawValue
    return Delivery(token: token, member: member, operation: accepted, effect: effect).outcome
  }

  private func deliver(operation: SmartFolderOperation, effect: Effect, member: UUID, token: OrganizationHistoryToken)
    throws -> HistoryTypedOutcome<Effect> {
    guard token.scope == scope.identity else { throw RecipeOrganizationHistoryError.invalidScope }
    let delivery = Delivery(token: token, member: member, operation: operation, effect: effect)
    try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    try OrganizationCoding.encode(delivery).write(to: url, options: .atomic)
    pending = delivery
    try service.repository.append(operation, in: scope.kitchenID)
    latestReceiptID = operation.id.rawValue
    return delivery.outcome
  }
}
