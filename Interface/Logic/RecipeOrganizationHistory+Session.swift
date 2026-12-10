// Kitchen Memory
// Copyright © 2026 the Kitchen Memory contributors.
// SPDX-License-Identifier: MIT

import Foundation
import UndoKit

@MainActor
extension RecipeOrganizationHistory {
  /// Reads exact acceptance across history reopen. Nil means the forward sidecar remains retained.
  public typealias SessionEditOutcome = @MainActor () throws -> Bool?
  /// Receives the lookup once the exact forward delivery is durable and before it reaches authority.
  public typealias PreparedSessionEdit = @MainActor (@escaping SessionEditOutcome) -> Void

  /// Runs one deliberate photo action in the same scene timeline as Entry, progress, and Outcome.
  public func photos(_ sessionID: CookingSession.ID, operation photoOperation: SessionPhotoHistoryOperation,
                     preparedEdit: PreparedSessionEdit? = nil) async throws -> HistorySubmissionResult {
    guard let session, let host, let operation else { throw RecipeOrganizationHistoryError.notOpen }
    _ = try await invalidateInterference()
    guard host.pending == nil, !sessionDeliveryIsBlocked, sessionAdmission(sessionID),
          let repository = repository as? any SessionPhotoHistoryRepository else {
      throw RecipeOrganizationHistoryError.ineligible
    }
    if case let .attach(batch) = photoOperation {
      guard let photoStaging, try photoStaging.load().contains(batch) else {
        throw RecipeOrganizationHistoryError.ineligible
      }
    }
    guard let change = try repository.prepareHistoryPhoto(sessionID, operation: photoOperation, in: host.scope)
    else { return .rejected }
    return try await host.submitSessionEdit(change, using: session.commands(for: operation), preparedEdit: preparedEdit)
  }

  /// Submits one deliberate ordinary change to a single Active Session Entry.
  /// A save changing both text and target is one group.
  public func entry(_ sessionID: CookingSession.ID, operation entryOperation: SessionEntryHistoryOperation,
                     preparedEdit: PreparedSessionEdit? = nil) async throws -> HistorySubmissionResult {
    guard let session, let host, let operation else { throw RecipeOrganizationHistoryError.notOpen }
    _ = try await invalidateInterference()
    guard host.pending == nil, !sessionDeliveryIsBlocked, sessionAdmission(sessionID),
          let repository = repository as? any SessionHistoryRepository else {
      throw RecipeOrganizationHistoryError.ineligible
    }
    guard let change = try repository.prepareHistoryEntry(sessionID, operation: entryOperation, in: host.scope)
    else { return .rejected }
    return try await host.submitSessionEdit(change, using: session.commands(for: operation), preparedEdit: preparedEdit)
  }

  /// Accepts a new visibility action. Restore must carry the complete frontier
  /// originally shown for consent, not a replacement observed during retry.
  public func disposition(_ sessionID: CookingSession.ID, deleting: Bool,
                          observedDeletionIDs: [SessionDeletion.ID] = [], intentionID: UUID = UUID())
    async throws -> HistorySubmissionResult {
    guard let session, let host, let operation else { throw RecipeOrganizationHistoryError.notOpen }
    _ = try await invalidateInterference()
    guard host.pending == nil, !sessionDeliveryIsBlocked, sessionAdmission(sessionID),
          let repository = repository as? any SessionHistoryRepository else {
      throw RecipeOrganizationHistoryError.ineligible
    }
    guard let change = try repository.prepareHistoryDisposition(sessionID, deleting: deleting, intentionID: intentionID,
      observedDeletionIDs: observedDeletionIDs, in: host.scope) else { return .rejected }
    let result = await (try session.commands(for: operation)).submit(change)
    if case .accepted = result {
      // Domain acceptance wins even if subsequent interference prevents adoption.
      // An interrupted retirement/adoption remains discoverable in the sidecar.
      if let adoption = try await finishSessionDispositionBoundary(), case .accepted = adoption {
        return adoption
      }
    }
    return result
  }
}
