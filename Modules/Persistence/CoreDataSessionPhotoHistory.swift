// Kitchen Memory
// Copyright © 2026 the Kitchen Memory contributors.
// SPDX-License-Identifier: MIT

import CoreData
import Foundation

extension CoreDataRecipeOrganizationRepository: SessionPhotoHistoryRepository {
  public func prepareHistoryPhoto(_ sessionID: CookingSession.ID, operation: SessionPhotoHistoryOperation,
                                  in scope: RecipeOrganizationHistoryScope) throws -> RecipeOrganizationHistoryChange? {
    let context = container.newSiblingContext()
    try validateHistoryScope(scope, context: context)
    let (evidence, session) = try entryEditableHistorySession(sessionID, scope: scope, context: context)
    let baseline = try sessionHistoryWitness(evidence)
    let recipeID = evidence.roots[0].recipeID
    let before: SessionPhoto
    let after: SessionPhoto?
    let name: String
    switch operation {
    case let .attach(batch):
      guard batch.sessionID == sessionID, !batch.photos.isEmpty, batch.phase != .detached,
            Set(batch.photos.map(\.id)).count == batch.photos.count else {
        throw RecipeOrganizationHistoryError.ineligible
      }
      return .init(sessionPhoto: .init(sessionID: sessionID, recipeID: recipeID,
        before: batch.photos.map { .init(id: $0.id, photo: nil) },
        after: batch.photos.map { .init(id: $0.id, photo: $0) },
        baseline: baseline, name: "session-photo-attach", batchID: batch.id, batchDate: batch.authoredAt))
    case let .revise(id, caption, target):
      before = try presentPhoto(id, session: session)
      var revised = before
      revised.caption = caption
      revised.target = target
      after = revised
      name = target != before.target ? "session-photo-target" : "session-photo-caption"
    case let .changeCaption(id, observed, caption):
      before = try presentPhoto(id, session: session)
      guard before.caption.map({ Data($0.utf8) }) == observed.map({ Data($0.utf8) }) else {
        throw RecipeOrganizationHistoryError.photoMetadataConsentChanged
      }
      var revised = before
      revised.caption = caption
      after = revised
      name = "session-photo-caption"
    case let .changeTarget(id, observed, target):
      before = try presentPhoto(id, session: session)
      guard before.target == observed else { throw RecipeOrganizationHistoryError.photoMetadataConsentChanged }
      var revised = before
      revised.target = target
      after = revised
      name = "session-photo-target"
    case let .withdraw(id):
      before = try presentPhoto(id, session: session)
      after = nil
      name = "session-photo-withdraw"
    }
    guard before != after else { return nil }
    return .init(sessionPhoto: .init(sessionID: sessionID, recipeID: recipeID,
      before: [.init(id: before.id, photo: before)], after: [.init(id: before.id, photo: after)],
      baseline: baseline, name: name, batchID: nil, batchDate: nil))
  }

  private func presentPhoto(_ id: SessionPhoto.ID, session: CookingSessionProjection) throws -> SessionPhoto {
    guard let photo = session.photos.first(where: { $0.id == id }) else {
      throw RecipeOrganizationHistoryError.ineligible
    }
    return photo
  }

  func photoHistoryMeaning(_ change: SessionPhotoHistoryChange) -> SessionFactDescription {
    let effect: SessionPhotoOperation = change.batchID == nil
      ? .change(change.after) : .attach(change.after.compactMap(\.photo))
    return SessionFactDescription(kind: .sessionPhoto, payload: .sessionPhoto(effect), target: nil)
  }

  func validatePhotoHistory(_ delivery: RecipeOrganizationHistoryDelivery, photos: [SessionPhotoInput],
                            session: CookingSessionProjection, receipts: [RecipeOrganizationHistoryReceipt],
                            context: NSManagedObjectContext) throws {
    guard let change = delivery.change.sessionPhoto, !change.before.isEmpty,
          change.before.map(\.id) == change.after.map(\.id),
          Set(change.after.map(\.id)).count == change.after.count else {
      throw RecipeOrganizationHistoryError.invalidEvidence
    }
    if change.batchID != nil {
      guard change.batchDate == delivery.command.authoredAt, !photos.isEmpty,
            photos.map(\.photo) == change.after.compactMap(\.photo),
            photos.count == change.after.count, change.before.allSatisfy({ $0.photo == nil }) else {
        throw RecipeOrganizationHistoryError.invalidEvidence
      }
    } else if !photos.isEmpty { throw RecipeOrganizationHistoryError.invalidEvidence }
    for (before, after) in zip(change.before, change.after) {
      guard !session.conflicts.contains(where: {
        if case let .photo(id, _, _) = $0 { return id == before.id }
        return false
      }), session.photos.first(where: { $0.id == before.id }) == before.photo else {
        throw RecipeOrganizationHistoryError.ineligible
      }
      if before.photo == nil, let restored = after.photo, change.batchID == nil {
        try requirePhotoWithdrawal(restored, delivery: delivery, receipts: receipts, context: context)
      }
    }
  }

  private func requirePhotoWithdrawal(_ photo: SessionPhoto, delivery: RecipeOrganizationHistoryDelivery,
                                      receipts: [RecipeOrganizationHistoryReceipt], context: NSManagedObjectContext) throws {
    let previous = receipts.filter {
      $0.delivery.scope == delivery.scope && $0.delivery.token.generation == delivery.token.generation
        && $0.delivery.change.sessionPhoto?.sessionID == delivery.change.sessionID
        && $0.delivery.change.sessionPhoto?.after.contains(where: { $0.id == photo.id }) == true
    }.max { $0.delivery.token.sequence < $1.delivery.token.sequence }
    guard let withdrawn = previous?.delivery.change.sessionPhoto?.after.first(where: { $0.id == photo.id }),
          withdrawn.photo == nil, let sessionID = delivery.change.sessionID,
          try CoreDataCookingSessionRepository(context: context).photoBytes(
            kitchenID: delivery.scope.kitchenID, sessionID: sessionID, photo: photo) != nil else {
      throw RecipeOrganizationHistoryError.ineligible
    }
  }
}
