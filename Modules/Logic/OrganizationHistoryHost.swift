// Kitchen Memory
// Copyright © 2026 the Kitchen Memory contributors.
// SPDX-License-Identifier: MIT

import Foundation
import UndoKit

@MainActor
final class OrganizationHistoryHost: MainActorHistoryOperationHandler, HistoryHostLease {
  typealias Command = RecipeOrganizationHistoryChange
  typealias Effect = RecipeOrganizationHistoryChange

  struct Pending: Codable {
    let version: Int
    let delivery: RecipeOrganizationHistoryDelivery
    let inverse: Bool
    var terminalRejected: Bool
  }

  let scope: RecipeOrganizationHistoryScope
  private let repository: any RecipeOrganizationHistoryRepository
  let pendingURL: URL
  private let sessionAdmission: (CookingSession.ID) -> Bool
  private let ownerAdmission: HistoryOwnerAdmission
  private let drafts: RecipeDrafts?
  private let photoStaging: SessionPhotoStagingStore?
  private(set) var pending: Pending?
  private(set) var latestAuthorityReceiptID: UUID?
  private var sessionEdit: (change: Command, prepared: RecipeOrganizationHistory.PreparedSessionEdit?)?
  var activeSave: RecipeSaveCommand?
  var otherFamilyOwnsOutcome: (HistoryToken) -> Bool = { _ in false }

  init(repository: any RecipeOrganizationHistoryRepository, scope: RecipeOrganizationHistoryScope, pendingURL: URL,
       sessionAdmission: @escaping (CookingSession.ID) -> Bool, drafts: RecipeDrafts? = nil,
       photoStaging: SessionPhotoStagingStore? = nil, ownerAdmission: HistoryOwnerAdmission = .unrestricted) {
    self.repository = repository
    self.scope = scope
    self.pendingURL = pendingURL
    self.sessionAdmission = sessionAdmission
    self.ownerAdmission = ownerAdmission
    self.drafts = drafts
    self.photoStaging = photoStaging
  }

  func open(_ mode: HistoryOpenMode) async throws {
    pending = try Self.readPending(at: pendingURL, scope: scope)
  }

  static func readPending(at url: URL, scope: RecipeOrganizationHistoryScope) throws -> Pending? {
    let data: Data
    do { data = try Data(contentsOf: url) } catch let error as CocoaError
      where [.fileReadNoSuchFile, .fileNoSuchFile].contains(error.code) { return nil }
    let retained = try JSONDecoder().decode(Pending.self, from: data)
    guard retained.version == 1, retained.delivery.scope == scope,
          retained.delivery.token.scope == scope.identity else { throw RecipeOrganizationHistoryError.invalidScope }
    return retained
  }

  func close() async throws {}

  func apply(_ commands: [(UUID, Command)], context: HistoryOperationContext) async -> HistoryTypedOutcome<Effect> {
    await dispatch(commands, context: context, inverse: false)
  }

  func undo(_ effects: [(UUID, Effect)], context: HistoryOperationContext) async -> HistoryTypedOutcome<Effect> {
    await dispatch(effects, context: context, inverse: true)
  }

  func redo(_ effects: [(UUID, Effect)], context: HistoryOperationContext) async -> HistoryTypedOutcome<Effect> {
    await dispatch(effects, context: context, inverse: true)
  }

  func outcome(for token: HistoryToken) async -> HistoryTypedOutcome<Effect> {
    do {
      guard let receipt = try repository.historyReceipt(for: token, in: scope) else {
        // UndoKit asks every registered family about this token. Only its sidecar
        // owner may prove acceptance or rejection when there is no organization receipt.
        if otherFamilyOwnsOutcome(token) { return .unresolved }
        if let pending {
          return pending.terminalRejected && pending.delivery.token == OrganizationHistoryToken(token)
            ? .rejected : .unresolved
        }
        // Authority is never called before the sidecar is durable. With neither
        // a receipt nor a sidecar, the prepared token was not delivered.
        return try Self.readPending(at: pendingURL, scope: scope) == nil ? .rejected : .unresolved
      }
      return try finishAcceptance(receipt)
    } catch { return .unresolved }
  }

  func clearPending() throws {
    if FileManager.default.fileExists(atPath: pendingURL.path) { try FileManager.default.removeItem(at: pendingURL) }
    pending = nil
  }

  func retryPending() async -> HistoryTypedOutcome<Effect> {
    guard let pending else { return .unresolved }
    return await dispatch([(pending.delivery.memberID, pending.delivery.change)],
      context: HistoryOperationContext(token: pending.delivery.token.value),
      inverse: pending.inverse, retainRejection: true)
  }

  func submitSessionEdit(_ change: Command, using commands: HistoryCommands<Command>,
                         preparedEdit: RecipeOrganizationHistory.PreparedSessionEdit?) async throws
    -> HistorySubmissionResult {
    guard sessionEdit == nil else { throw RecipeOrganizationHistoryError.ineligible }
    // Keep the observer reserved for this exact forward change while the engine supplies its token.
    sessionEdit = (change, preparedEdit)
    defer { sessionEdit = nil }
    return await commands.submit(change)
  }

  private func freeze(changes change: Effect, memberID: UUID, context: HistoryOperationContext,
                      inverse: Bool) throws -> Pending {
    // New submissions are withheld while pending; retryPending supplies the
    // retained delivery itself, including its member, token and exact payload.
    if let pending {
      guard pending.delivery.token == OrganizationHistoryToken(context.token),
            pending.delivery.change == change, pending.delivery.memberID == memberID,
            pending.inverse == inverse else { throw RecipeOrganizationHistoryError.invalidEvidence }
      return pending
    }
    let delivery = try repository.prepareHistoryDelivery(change, memberID: memberID, token: context.token, in: scope)
    let retained = Pending(version: 1, delivery: delivery, inverse: inverse, terminalRejected: false)
    try FileManager.default.createDirectory(
      at: pendingURL.deletingLastPathComponent(), withIntermediateDirectories: true)
    try OrganizationCoding.encode(retained).write(to: pendingURL, options: .atomic)
    pending = retained
    if !inverse, sessionEdit?.change == change, let prepared = sessionEdit?.prepared {
      sessionEdit?.prepared = nil
      prepared { [repository, pendingURL] in
        let current = try Self.readPending(at: pendingURL, scope: delivery.scope)
        guard current?.delivery.token != delivery.token else { return nil }
        return try repository.historyReceipt(for: delivery.token.value, in: delivery.scope)?.delivery == delivery
      }
    }
    return retained
  }

  func admitsSessionDelivery(_ change: Effect, token: HistoryToken) throws -> Bool {
    var affected = try repository.historySessionIDs(in: scope, generation: token.generation)
    if let sessionID = change.sessionID { affected.insert(sessionID) }
    return affected.allSatisfy(sessionAdmission)
  }

  func admitsRecipeCompensation(_ change: Effect) -> Bool {
    if let merge = change.componentMerge {
      return merge.plan.affected.allSatisfy { drafts?.permitsHistorySaveCompensation(for: $0) ?? true }
    }
    guard let authority = change.recipeAuthority, authority.isSelection else { return true }
    return drafts?.permitsHistorySaveCompensation(for: authority.recipeID) ?? true
  }

  private func frozenSave(recipeID: Recipe.ID, commandID: RecipeSaveCommand.ID) -> RecipeSaveCommand? {
    if let activeSave, activeSave.recipe.id == recipeID, activeSave.id == commandID { return activeSave }
    return drafts?.historySaveCommand(recipeID: recipeID, commandID: commandID)
  }

  private func finishAcceptance(_ receipt: RecipeOrganizationHistoryReceipt) throws -> HistoryTypedOutcome<Effect> {
    if receipt.delivery.change.recipeAuthority != nil || receipt.delivery.change.componentMerge != nil {
      latestAuthorityReceiptID = receipt.delivery.token.receiptID
    }
    try retainSessionDispositionBoundary(receipt)
    if let batch = receipt.delivery.change.sessionPhoto?.batchID { try photoStaging?.remove(batch) }
    if pending?.delivery.token == receipt.delivery.token { try clearPending() }
    return receipt.outcome
  }

  private func recordRejection(inverse: Bool) -> HistoryTypedOutcome<Effect> {
    do {
      if inverse, var retained = pending {
        retained.terminalRejected = true
        try OrganizationCoding.encode(retained).write(to: pendingURL, options: .atomic)
        pending = retained
      } else { try clearPending() }
      return .rejected
    } catch { return .unresolved }
  }

  private func accept(_ delivery: RecipeOrganizationHistoryDelivery) throws -> HistoryTypedOutcome<Effect> {
    if let photo = delivery.change.sessionPhoto, let batchID = photo.batchID {
      guard let repository = repository as? any SessionPhotoHistoryRepository,
            let photoStaging, let batch = try photoStaging.load().first(where: { $0.id == batchID }),
            batch.sessionID == photo.sessionID, batch.authoredAt == photo.batchDate,
            batch.photos == photo.after.compactMap(\.photo) else { return .unresolved }
      return try finishAcceptance(repository.acceptPhotoHistory(delivery, inputs: photoStaging.inputs(for: batch)))
    }
    if let authority = delivery.change.recipeAuthority, let commandID = authority.saveCommandID {
      guard let command = frozenSave(recipeID: authority.recipeID, commandID: commandID) else { return .unresolved }
      return try finishAcceptance(repository.acceptHistory(delivery, save: command))
    }
    return try finishAcceptance(repository.acceptHistory(delivery))
  }

  private func dispatch(_ changes: [(UUID, Effect)], context: HistoryOperationContext,
                        inverse: Bool, retainRejection: Bool = false) async -> HistoryTypedOutcome<Effect> {
    // Previously accepted work can settle independently of admission to dispatch.
    if !ownerAdmission.isAdmitted || Task.isCancelled {
      do {
        if let receipt = try repository.historyReceipt(for: context.token, in: scope) {
          return try finishAcceptance(receipt)
        }
      } catch { return .unresolved }
    }
    return await ownerAdmission.perform {
      execute(changes, context: context, inverse: inverse, retainRejection: retainRejection)
    } ?? (pending == nil ? .rejected : .unresolved)
  }

  private func execute(_ changes: [(UUID, Effect)], context: HistoryOperationContext,
                       inverse: Bool, retainRejection: Bool = false) -> HistoryTypedOutcome<Effect> {
    guard changes.count == 1, let (memberID, change) = changes.first else { return .rejected }
    do {
      if let receipt = try repository.historyReceipt(for: context.token, in: scope) {
        return try finishAcceptance(receipt)
      }
      if pending == nil, let boundary = try sessionDispositionBoundary(),
         change.sessionDisposition?.stage != .adoption(boundary.delivery.token) { return .rejected }
      if pending == nil, try !admitsSessionDelivery(change, token: context.token) { return .rejected }
      let retained = try freeze(changes: change, memberID: memberID, context: context, inverse: inverse)
      if retained.terminalRejected { return .rejected }
      guard try admitsSessionDelivery(change, token: context.token) else { return .unresolved }
      let touchesRecipeCompensation = inverse || change.componentMerge != nil
      if touchesRecipeCompensation, !admitsRecipeCompensation(change) {
        return recordRejection(inverse: inverse)
      }
      return try accept(retained.delivery)
    } catch RecipeOrganizationHistoryError.ineligible {
      return recordRejection(inverse: inverse || retainRejection)
    } catch RecipeOrganizationHistoryError.invalidScope {
      return recordRejection(inverse: inverse || retainRejection)
    } catch { return .unresolved }
  }
}
