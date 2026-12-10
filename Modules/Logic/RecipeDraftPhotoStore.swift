// Kitchen Memory
// Copyright © 2026 the Kitchen Memory contributors.
// SPDX-License-Identifier: MIT

import Foundation
import UndoKit

/// Private history-only copies. Live drafts and saved Revisions own their bytes independently.
struct RecipeDraftPhotoStore {
  let directory: URL
  let id: UUID

  static func objects(in sceneDirectory: URL) -> URL {
    sceneDirectory.appendingPathComponent("DraftMedia", isDirectory: true)
  }

  struct Attachment: Codable, Sendable {
    let photo: RecipeMedia
    let retainedKey: String?

    func matches(_ current: RecipeMedia) -> Bool {
      photo.sameAuthoredPhoto(as: current)
    }
  }

  /// Unavailable references remain opaque. A locally available private image must have a durable exact copy.
  func retain(_ media: RecipeMedia) throws -> Attachment {
    var reference = media
    reference.imageData = nil
    guard let image = media.imageData, media.acceptsImageData(image)
    else { return Attachment(photo: reference, retainedKey: nil) }
    let key = String(media.assetName.suffix(64))
    let target = try objectPath(key)
    if let existing = try? Data(contentsOf: target), media.acceptsImageData(existing) {
      return Attachment(photo: reference, retainedKey: key)
    }
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    try image.write(to: target, options: .atomic)
    return Attachment(photo: reference, retainedKey: key)
  }

  func restore(_ attachment: Attachment) throws -> RecipeMedia {
    var media = attachment.photo
    if let key = attachment.retainedKey {
      let data = try Data(contentsOf: objectPath(key))
      guard media.acceptsImageData(data) else { throw CocoaError(.fileReadCorruptFile) }
      media.imageData = data
    } else if media.isPrivateImage,
              let url = try? objectPath(String(media.assetName.suffix(64))),
              let data = try? Data(contentsOf: url), media.acceptsImageData(data) {
      // A different retained reference may have made an unavailable image local since capture.
      media.imageData = data
    }
    return media
  }

  func references(_ keys: Set<String>) -> [HistoryObjectReference] {
    keys.sorted().map { HistoryObjectReference(storeID: id, objectKey: $0) }
  }

  @MainActor
  func collect(in history: HistorySessionAdvanced) async throws {
    guard FileManager.default.fileExists(atPath: directory.path) else { return }
    try await history.withRequiredObjects(in: id) { retained in
      var cursor: HistoryObjectReference?
      var required = Set<String>()
      repeat {
        let page = try retained.requiredObjects(in: id, after: cursor, limit: 100)
        required.formUnion(page.objects.map(\.reference.objectKey))
        cursor = page.nextCursor
      } while cursor != nil
      let files = try FileManager.default.contentsOfDirectory(
        at: directory, includingPropertiesForKeys: [.isRegularFileKey])
      for file in files {
        let key = file.lastPathComponent
        guard Self.isKey(key), !required.contains(key),
              try file.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true else { continue }
        try FileManager.default.removeItem(at: file)
      }
    }
  }

  static func isKey(_ key: String) -> Bool {
    key.utf8.count == 64 && key.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
  }

  private func objectPath(_ key: String) throws -> URL {
    guard Self.isKey(key) else { throw CocoaError(.fileReadInvalidFileName) }
    return directory.appendingPathComponent(key)
  }
}
