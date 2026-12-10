// Kitchen Memory
// Copyright © 2026 the Kitchen Memory contributors.
// SPDX-License-Identifier: MIT

import CryptoKit
import Foundation

/// Inputs for a delivered URL import. A fresh identity is required for another deliberate import.
public struct RecipeURLImportRequest: Equatable, Sendable {
  /// The delivery route is part of the request even when all other inputs match.
  public enum Origin: Equatable, Sendable {
    case shortcut
    case safari
  }

  /// The caller creates this once per deliberate delivery and reuses it for retries.
  public let id: UUID
  public let url: URL
  public let automaticSave: Bool
  public let organization: PendingRecipeOrganization
  public let origin: Origin

  /// Destination preferences are resolved separately when the first Save is frozen.
  public init(id: UUID, url: URL, automaticSave: Bool = false,
              organization: PendingRecipeOrganization = .init(), origin: Origin = .shortcut) {
    self.id = id
    self.url = url
    self.automaticSave = automaticSave
    self.organization = organization
    self.origin = origin
  }

  /// Compare the same source URL bytes as the persisted receipt and ignore Tag order.
  public static func == (lhs: Self, rhs: Self) -> Bool {
    lhs.id == rhs.id && lhs.fingerprintInput.utf8.elementsEqual(rhs.fingerprintInput.utf8)
  }

  // Keep the version 1 receipt fingerprint compatible with earlier app releases.
  var fingerprint: String {
    SHA256.hash(data: Data(fingerprintInput.utf8)).map { String(format: "%02x", $0) }.joined()
  }

  private var fingerprintInput: String {
    var fields = [url.absoluteString, String(automaticSave), organization.folderID?.rawValue.uuidString ?? ""]
      + organization.tagIDs.map { $0.rawValue.uuidString }.sorted()
    if origin == .safari { fields.append("safari") }
    return fields.map { "\($0.utf8.count):\($0)" }.joined()
  }
}

/// A device-local import admission receipt. Candidate contents remain in their own drafts.
public struct RecipeImportDelivery: Codable, Equatable, Sendable {
  /// An external request could not safely be looked up, staged, or published.
  public enum Failure: Error, Equatable, Sendable {
    /// Local receipt or draft evidence could not be read or saved.
    case storageUnavailable
    /// This identity is already bound to a different request.
    case conflictingRequest
    /// Automatic publication failed; the candidate or exact frozen Save remains recoverable.
    case publicationFailed
  }

  /// The identity supplied by the caller, not derived from the page or its contents.
  public let id: UUID
  let fingerprint: String
  /// Local recoverable candidate identities. The receipt survives independent candidate disposal.
  public let draftIDs: [UUID]
  /// The precise first-Save target, retained before publication.
  public internal(set) var recipeID: Recipe.ID?
  /// Placement is decided with the frozen Save, not recomputed during an exact retry.
  public internal(set) var placement: RecipeImportPlacement?
  /// Lets a successful replay bind the initially suggested Folder to its actual identity.
  public internal(set) var usedSuggestedFolder: Bool?
}
