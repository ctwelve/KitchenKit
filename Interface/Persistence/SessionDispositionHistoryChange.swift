// Kitchen Memory
// Copyright © 2026 the Kitchen Memory contributors.
// SPDX-License-Identifier: MIT

import Foundation

/// The visibility change is independent of cooking lifecycle. A boundary first
/// accepts domain evidence, then admits the same outcome into a new generation.
struct SessionDispositionHistoryChange: Codable, Equatable, Sendable {
  enum Stage: Codable, Equatable, Sendable {
    case boundary
    case adoption(OrganizationHistoryToken)
    case compensation
  }

  let id: UUID
  let sessionID: CookingSession.ID
  let recipeID: Recipe.ID
  let deleting: Bool
  let observedDeletionIDs: [SessionDeletion.ID]
  let baseline: Data
  let stage: Stage

  var presentationName: String { deleting ? "session-delete" : "session-restore" }

  func evidenceID(for token: OrganizationHistoryToken) -> UUID { stage == .boundary ? id : token.command }

  var inverse: Self { compensating(deleting: !deleting) }
  var replay: Self { compensating(deleting: deleting) }

  private func compensating(deleting: Bool) -> Self {
    Self(id: id, sessionID: sessionID, recipeID: recipeID, deleting: deleting,
      observedDeletionIDs: [], baseline: baseline, stage: .compensation)
  }

  func adopting(_ receipt: RecipeOrganizationHistoryReceipt) -> Self {
    Self(id: id, sessionID: sessionID, recipeID: recipeID, deleting: deleting,
      observedDeletionIDs: observedDeletionIDs, baseline: receipt.afterWitness,
      stage: .adoption(receipt.delivery.token))
  }
}

/// All frontier bytes contributing to the disposition's append-only evidence.
enum SessionDispositionHistoryEvidence: Codable, Equatable, Sendable {
  case delete(sessionHeads: Data, dispositionHeads: Data)
  case restore(deletionIDs: [SessionDeletion.ID], dispositionHeads: Data)
  case adoption
}

extension RecipeOrganizationHistoryChange {
  init(sessionDisposition: SessionDispositionHistoryChange) {
    self.init(anchorID: sessionDisposition.id, recipeID: sessionDisposition.recipeID,
      before: nil, after: nil, baseline: Data(), folderBaseline: Data(), sessionDisposition: sessionDisposition)
  }
}

/// Persistence seam for Session changes beyond progress, scale, and Outcome.
@MainActor
public protocol SessionHistoryRepository: RecipeOrganizationHistoryRepository {
  func prepareHistoryDisposition(_ sessionID: CookingSession.ID, deleting: Bool, intentionID: UUID,
                                 observedDeletionIDs: [SessionDeletion.ID],
                                 in scope: RecipeOrganizationHistoryScope) throws -> RecipeOrganizationHistoryChange?
  func historyHasAdoptedDisposition(_ receipt: RecipeOrganizationHistoryReceipt, generation: UUID,
                                    in scope: RecipeOrganizationHistoryScope) throws -> Bool
  func prepareHistoryEntry(_ sessionID: CookingSession.ID, operation: SessionEntryHistoryOperation,
                           in scope: RecipeOrganizationHistoryScope) throws -> RecipeOrganizationHistoryChange?
}
