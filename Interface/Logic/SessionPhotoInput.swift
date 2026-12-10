// Kitchen Memory
// Copyright © 2026 the Kitchen Memory contributors.
// SPDX-License-Identifier: MIT

import Foundation

/// Prepared, bounded still image retained until its Session publication is proved.
public struct SessionPhotoInput: Codable, Equatable, Sendable {
  public let photo: SessionPhoto
  public let jpeg: Data

  public init(id: SessionPhoto.ID = .init(), jpeg: Data, caption: String? = nil,
              target: SessionProgressTarget? = nil, sourceSessionID: CookingSession.ID? = nil) throws {
    guard PrivatePhotoProcessing.isUsableJPEG(jpeg) else { throw CookingSessionLogicError.invalidIntention }
    photo = SessionPhoto(id: id, digest: SessionDigest.sha256(jpeg), caption: caption,
      target: target, sourceSessionID: sourceSessionID)
    self.jpeg = jpeg
  }
}

extension RecipeSessionPhotoReference {
  var verifiedRetainedJPEG: Data? {
    guard let jpeg, SessionDigest.sha256(jpeg) == photo.digest,
          PrivatePhotoProcessing.isUsableJPEG(jpeg) else { return nil }
    return jpeg
  }
}
