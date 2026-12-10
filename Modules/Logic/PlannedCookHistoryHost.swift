// Kitchen Memory
// Copyright © 2026 the Kitchen Memory contributors.
// SPDX-License-Identifier: MIT

import Foundation
import UndoKit

@MainActor
final class PlannedCookHistoryHost: MainActorHistoryOperationHandler {
  typealias Command = PlannedCookHistoryRequest
  typealias Effect = PlannedCookHistoryEffect

  private struct Delivery: Codable {
    let version: Int
    let token: OrganizationHistoryToken
    let member: UUID
    let operation: PlannedCookOperation
    let effect: Effect

    var outcome: HistoryTypedOutcome<Effect> {
      .accepted([HistoryTypedEffect(memberID: member, undo: effect.undo, redo: effect.redo)])
    }
  }

  private let service: PlannedCooks
  private let scope: RecipeOrganizationHistoryScope
  private let pendingURL: URL
  private let ownerAdmission: HistoryOwnerAdmission
  private var pending: Delivery?
  private(set) var latestReceiptID: UUID?

  init(service: PlannedCooks, scope: RecipeOrganizationHistoryScope, pendingURL: URL,
       ownerAdmission: HistoryOwnerAdmission = .unrestricted) {
    self.service = service
    self.scope = scope
    self.pendingURL = pendingURL
    self.ownerAdmission = ownerAdmission
  }

  func operation() throws -> HistoryOperation<Command> {
    guard service.kitchenID == scope.kitchenID else { throw RecipeOrganizationHistoryError.invalidScope }
    if FileManager.default.fileExists(atPath: pendingURL.path) {
      let delivery = try JSONDecoder().decode(Delivery.self, from: Data(contentsOf: pendingURL))
      guard delivery.version == 1, delivery.token.scope == scope.identity else {
        throw RecipeOrganizationHistoryError.invalidScope
      }
      pending = delivery
    }
    return try HistoryOperation(operation: "kitchenmemory.planned-cook", commandCodec: .json(), effectCodec: .json(),
      handler: self, fingerprint: { try OrganizationCoding.digest($0) }, metadata: { requests in
        let payload = requests.first?.action.flatMap {
          try? OrganizationCoding.encode(PlannedCookHistoryPresentation(action: $0))
        }
        return HistoryOperationMetadata(presentation: payload.map {
          HistoryPayload(family: PlannedCookHistoryPresentation.family, data: $0)
        })
      })
  }

  func apply(_ commands: [(UUID, Command)], context: HistoryOperationContext) async -> HistoryTypedOutcome<Effect> {
    guard commands.count == 1, let (member, command) = commands.first else { return .rejected }
    return await dispatch(context.token) { token in
      let id = PlannedCookOperation.ID(rawValue: token.receiptID)
      guard let (operation, effect) = try service.prepareHistory(command, first: id, timeline: context.token.generation)
      else { return .rejected }
      return try deliver(operation: operation, effect: effect, member: member, token: token)
    }
  }

  func undo(_ effects: [(UUID, Effect)], context: HistoryOperationContext) async -> HistoryTypedOutcome<Effect> {
    await compensate(effects, token: context.token)
  }

  func redo(_ effects: [(UUID, Effect)], context: HistoryOperationContext) async -> HistoryTypedOutcome<Effect> {
    await compensate(effects, token: context.token)
  }

  func ownsPendingOutcome(for token: HistoryToken) -> Bool {
    pending?.token == OrganizationHistoryToken(token)
  }

  func outcome(for token: HistoryToken) async -> HistoryTypedOutcome<Effect> {
    do {
      return try retainedOutcome(OrganizationHistoryToken(token)) ?? .unresolved
    } catch { return .unresolved }
  }

  private func compensate(_ effects: [(UUID, Effect)], token: HistoryToken) async -> HistoryTypedOutcome<Effect> {
    guard effects.count == 1, let (member, effect) = effects.first else { return .rejected }
    return await dispatch(token) { retainedToken in
      let id = PlannedCookOperation.ID(rawValue: retainedToken.receiptID)
      guard let operation = try service.compensatingHistory(effect, id: id, timeline: token.generation)
      else { return .rejected }
      return try deliver(operation: operation, effect: effect, member: member, token: retainedToken)
    }
  }

  private func dispatch(_ token: HistoryToken, _ operation: (OrganizationHistoryToken) throws
    -> HistoryTypedOutcome<Effect>) async -> HistoryTypedOutcome<Effect> {
    let delivery = OrganizationHistoryToken(token)
    do {
      if !ownerAdmission.isAdmitted || Task.isCancelled,
         let retained = try retainedOutcome(delivery) { return retained }
      return try await ownerAdmission.perform {
        if let retained = try retainedOutcome(delivery) { return retained }
        return try operation(delivery)
      } ?? .rejected
    } catch let error as PlannedCookError {
      return error == .invalidRetainedEvidence ? .unresolved : .rejected
    } catch { return .unresolved }
  }

  private func retainedOutcome(_ token: OrganizationHistoryToken) throws -> HistoryTypedOutcome<Effect>? {
    guard let pending, pending.token == token else { return nil }
    let evidence = try service.repository.operations(for: pending.operation.planID, in: scope.kitchenID)
    let matching = evidence.filter { $0.id == pending.operation.id }
    guard !matching.isEmpty else { return .rejected }
    guard matching.allSatisfy({ $0 == pending.operation }) else { return .unresolved }
    latestReceiptID = pending.operation.id.rawValue
    return pending.outcome
  }

  private func deliver(
    operation: PlannedCookOperation, effect: Effect, member: UUID, token: OrganizationHistoryToken
  ) throws -> HistoryTypedOutcome<Effect> {
    guard token.scope == scope.identity else { throw RecipeOrganizationHistoryError.invalidScope }
    guard operation.isStructurallyValid else { return .rejected }
    let delivery = Delivery(
      version: 1, token: token, member: member, operation: operation, effect: effect
    )
    try FileManager.default.createDirectory(
      at: pendingURL.deletingLastPathComponent(), withIntermediateDirectories: true
    )
    try OrganizationCoding.encode(delivery).write(to: pendingURL, options: .atomic)
    pending = delivery
    try service.repository.append(operation, in: scope.kitchenID)
    latestReceiptID = operation.id.rawValue
    return delivery.outcome
  }
}
