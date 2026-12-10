// Kitchen Memory
// Copyright © 2026 the Kitchen Memory contributors.
// SPDX-License-Identifier: MIT

import Foundation

/// Private bytes owned by an immutable attachment, rather than by its presentation.
public struct SessionPhotoPayloadEvidence: Equatable, Sendable {
  public let kitchenID: Kitchen.ID
  public let sessionID: CookingSession.ID
  public let photoID: SessionPhoto.ID
  public let digest: Data
  public let jpeg: Data

  init(kitchenID: Kitchen.ID, sessionID: CookingSession.ID, input: SessionPhotoInput) {
    self.kitchenID = kitchenID
    self.sessionID = sessionID
    photoID = input.photo.id
    digest = input.photo.digest
    jpeg = input.jpeg
  }

  var matchesDigest: Bool {
    SessionDigest.sha256(jpeg) == digest && PrivatePhotoProcessing.isUsableJPEG(jpeg)
  }
}

/// Resolves retained private assets without making byte availability a projection dependency.
@MainActor
public protocol SessionPhotoPayloadRepository: CookingSessionRepository {
  /// Returns only usable JPEG bytes verified against the requested attachment digest.
  func photoBytes(kitchenID: Kitchen.ID, sessionID: CookingSession.ID, photo: SessionPhoto) throws -> Data?
}
