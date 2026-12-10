// Kitchen Memory
// Copyright © 2026 the Kitchen Memory contributors.
// SPDX-License-Identifier: MIT

import Foundation
import UndoKit

public extension RecipeOrganizationHistory {
  /// Currently attached owner, store, Kitchen, and logical scene.
  var scope: RecipeOrganizationHistoryScope? { host?.scope }

  /// Exact frozen Recipe Save still awaiting delivery or outcome reconciliation.
  var pendingRecipeSaveCommandID: RecipeSaveCommand.ID? {
    host?.pending?.delivery.change.recipeAuthority?.saveCommandID
  }

  /// Canonical acceptance proof exists independently of local draft cleanup.
  func saveWasAccepted(_ command: RecipeSaveCommand) throws -> Bool {
    guard let scope else { throw RecipeOrganizationHistoryError.notOpen }
    return try repository.historySaveWasAccepted(command, in: scope)
  }

  // A finished engine plus absent canonical receipt and outbox proves the
  // original Save was not accepted. Unreadable evidence is never absence.
  internal func saveIsConclusivelyUnaccepted(_ command: RecipeSaveCommand) throws -> Bool {
    guard let session, let host, session.status.phase == .ready, !session.snapshot.hasPending,
          !session.snapshot.isSuspended, host.pending == nil, host.activeSave == nil,
          try OrganizationHistoryHost.readPending(at: host.pendingURL, scope: host.scope) == nil else { return false }
    return try !repository.historySaveWasAccepted(command, in: host.scope)
  }

  internal func proveSaveAcceptedInRetiredScope(_ command: RecipeSaveCommand,
                                                retiredScope: RecipeOrganizationHistoryScope) throws -> Bool {
    guard let scope, scope.ownerID == retiredScope.ownerID, scope.storeID == retiredScope.storeID,
          scope.kitchenID == retiredScope.kitchenID, scope.logicalSceneID != retiredScope.logicalSceneID else {
      throw RecipeOrganizationHistoryError.invalidScope
    }
    return try repository.historySaveWasAccepted(command, in: retiredScope)
  }

  /// Publishes one already-frozen existing Recipe Save and admits its history group.
  /// Retain the exact command in the draft until underlying acceptance and
  /// history finalization are both confirmed.
  func save(_ command: RecipeSaveCommand) async throws -> HistorySubmissionResult {
    guard let session, let host, let operation else { throw RecipeOrganizationHistoryError.notOpen }
    _ = try await invalidateInterference()
    guard host.pending == nil, host.activeSave == nil, !sessionDeliveryIsBlocked else {
      throw RecipeOrganizationHistoryError.ineligible
    }
    if try repository.historySaveWasAccepted(command, in: host.scope) { return .rejected }
    let change = try repository.prepareHistorySave(command, in: host.scope)
    host.activeSave = command
    defer { host.activeSave = nil }
    return await (try session.commands(for: operation)).submit(change)
  }

  /// Records a confirmed single-Recipe deletion in the initiating scene.
  func delete(_ command: RecipeDeleteCommand) async throws -> HistorySubmissionResult {
    try await submitRecipeDisposition { scope in try repository.prepareHistoryDelete(command, in: scope) }
  }

  /// Records a confirmed named restoration without expanding its consent.
  func restore(_ command: RecipeRestoreCommand) async throws -> HistorySubmissionResult {
    try await submitRecipeDisposition { scope in try repository.prepareHistoryRestore(command, in: scope) }
  }

  private func submitRecipeDisposition(
    _ prepare: (RecipeOrganizationHistoryScope) throws -> RecipeOrganizationHistoryChange?
  ) async throws -> HistorySubmissionResult {
    guard let session, let host, let operation else { throw RecipeOrganizationHistoryError.notOpen }
    _ = try await invalidateInterference()
    guard host.pending == nil, !sessionDeliveryIsBlocked else { throw RecipeOrganizationHistoryError.ineligible }
    guard let change = try prepare(host.scope) else { return .rejected }
    return await (try session.commands(for: operation)).submit(change)
  }
}

public extension RecipeOrganizationHistory {
  /// Whether the exact ordinary deletion is waiting for conclusive delivery.
  func isPending(_ command: RecipeDeleteCommand) -> Bool {
    guard host?.pending?.inverse == false,
          case let .delete(retained) = host?.pending?.delivery.recipeAuthorityIntent else { return false }
    return retained == command
  }

  /// Whether the exact named restoration is waiting for conclusive delivery.
  func isPending(_ command: RecipeRestoreCommand) -> Bool {
    guard host?.pending?.inverse == false,
          case let .restore(retained) = host?.pending?.delivery.recipeAuthorityIntent else { return false }
    return retained == command
  }
}
