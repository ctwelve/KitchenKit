// Kitchen Memory
// Copyright © 2026 the Kitchen Memory contributors.
// SPDX-License-Identifier: MIT

import Foundation

/// Accepted photo identity and authored context, independent of local byte availability.
public struct SessionPhoto: Codable, Equatable, Identifiable, Sendable {
  public typealias ID = StableIdentifier<SessionPhoto>
  public let id: ID
  public let digest: Data
  public let sourceSessionID: CookingSession.ID?
  public var caption: String?
  public var target: SessionProgressTarget?

  public init(id: ID, digest: Data, caption: String? = nil, target: SessionProgressTarget? = nil,
              sourceSessionID: CookingSession.ID? = nil) {
    self.id = id
    self.digest = digest
    self.sourceSessionID = sourceSessionID
    self.caption = caption
    self.target = target
  }

  public static func == (lhs: Self, rhs: Self) -> Bool {
    lhs.id == rhs.id && lhs.digest == rhs.digest && lhs.target == rhs.target
      && lhs.sourceSessionID == rhs.sourceSessionID
      && lhs.caption.map { Array($0.utf8) } == rhs.caption.map { Array($0.utf8) }
  }
}

/// A single immutable attachment Fact can publish an entire picker batch.
public enum SessionPhotoOperation: Codable, Equatable, Sendable {
  case attach([SessionPhoto])
  case change([SessionPhotoReplacement])
  case resolve(SessionPhotoConflictResolution)
}

/// A deliberate choice for one photo, with the complete competing evidence the person reviewed.
public struct SessionPhotoConflictResolution: Codable, Equatable, Sendable {
  public let replacement: SessionPhotoReplacement
  public let observedFactIDs: [SessionFact.ID]

  public init(replacement: SessionPhotoReplacement, observedFactIDs: [SessionFact.ID]) {
    self.replacement = replacement
    self.observedFactIDs = observedFactIDs.sorted { $0.rawValue.uuidString < $1.rawValue.uuidString }
  }

  var hasCompetingFacts: Bool {
    observedFactIDs.count > 1 && Set(observedFactIDs).count == observedFactIDs.count
  }
}

/// Resulting metadata, or an explicit withdrawal for an already attached photo.
public struct SessionPhotoReplacement: Codable, Equatable, Sendable {
  public let id: SessionPhoto.ID
  public let photo: SessionPhoto?

  public init(id: SessionPhoto.ID, photo: SessionPhoto?) {
    self.id = id
    self.photo = photo
  }
}
