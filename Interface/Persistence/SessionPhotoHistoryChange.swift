// Kitchen Memory
// Copyright © 2026 the Kitchen Memory contributors.
// SPDX-License-Identifier: MIT

import Foundation

/// Deliberate operations in the initiating scene's ordered Session history.
public enum SessionPhotoHistoryOperation: Equatable, Sendable {
  case attach(StagedSessionPhotoBatch)
  case revise(SessionPhoto.ID, caption: String?, target: SessionProgressTarget?)
  /// Saves only the caption, provided it still matches the exact text the editor observed.
  case changeCaption(SessionPhoto.ID, from: String?, replacement: String?)
  /// Changes only the target, provided the displayed target is still current.
  case changeTarget(SessionPhoto.ID, from: SessionProgressTarget?, replacement: SessionProgressTarget?)
  case withdraw(SessionPhoto.ID)
}

struct SessionPhotoHistoryChange: Codable, Equatable, Sendable {
  let sessionID: CookingSession.ID
  let recipeID: Recipe.ID
  let before: [SessionPhotoReplacement]
  let after: [SessionPhotoReplacement]
  let baseline: Data
  let name: String
  let batchID: UUID?
  let batchDate: Date?

  var inverse: Self {
    .init(sessionID: sessionID, recipeID: recipeID, before: after, after: before,
      baseline: baseline, name: name, batchID: nil, batchDate: nil)
  }

  var replay: Self { inverse.inverse }
}

extension RecipeOrganizationHistoryChange {
  init(sessionPhoto: SessionPhotoHistoryChange) {
    self.init(anchorID: sessionPhoto.sessionID.rawValue, recipeID: sessionPhoto.recipeID,
      before: nil, after: nil, baseline: Data(), folderBaseline: Data(), sessionPhoto: sessionPhoto)
  }
}

/// Atomic Session photo acceptance uses the staged bytes only for a new attachment.
@MainActor
public protocol SessionPhotoHistoryRepository: SessionHistoryRepository {
  func prepareHistoryPhoto(_ sessionID: CookingSession.ID, operation: SessionPhotoHistoryOperation,
                           in scope: RecipeOrganizationHistoryScope) throws -> RecipeOrganizationHistoryChange?
  func acceptPhotoHistory(_ delivery: RecipeOrganizationHistoryDelivery, inputs: [SessionPhotoInput])
    throws -> RecipeOrganizationHistoryReceipt
}
