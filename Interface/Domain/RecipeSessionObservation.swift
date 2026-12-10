// Kitchen Memory
// Copyright © 2026 the Kitchen Memory contributors.
// SPDX-License-Identifier: MIT

import Foundation

/// Provenance for a new Recipe intentionally based on a Finished Session's exact source Revision.
public struct RecipeSessionSource: Codable, Equatable, Sendable {
  public let recipeID: Recipe.ID
  public let revisionID: RecipeRevision.ID
  public let cookedTitle: String
  public let sessionID: CookingSession.ID
  public let closureID: SessionClosure.ID
}

/// Exact selected material retained outside editable Recipe fields.
public struct RecipeSessionReferences: Codable, Equatable, Identifiable, Sendable {
  public var id: SessionClosure.ID { source.closureID }
  public let source: RecipeSessionSource
  /// The cooked context is available even if the fully authored source Revision later disappears.
  public let snapshot: ExecutionSnapshot
  public let workingScale: SessionWorkingScale?
  public internal(set) var entries: [SessionEntry]
  public internal(set) var photos: [RecipeSessionPhotoReference]
}

/// A selected still photo and its original accepted context. Available bytes belong to the local draft.
public struct RecipeSessionPhotoReference: Codable, Equatable, Identifiable, Sendable {
  public var id: SessionPhoto.ID { photo.id }
  public let photo: SessionPhoto
  /// Retained local bytes, which may need verification after draft restoration.
  public internal(set) var jpeg: Data?
}

/// Explicit stable IDs chosen from one completed Session.
public struct RecipeSessionObservationSelection: Equatable, Sendable {
  public let closureID: SessionClosure.ID?
  public let entries: Set<SessionEntry.ID>
  public let photos: Set<SessionPhoto.ID>

  public init(
    closureID: SessionClosure.ID? = nil, entries: Set<SessionEntry.ID> = [], photos: Set<SessionPhoto.ID> = []
  ) {
    self.closureID = closureID
    self.entries = entries
    self.photos = photos
  }
}
