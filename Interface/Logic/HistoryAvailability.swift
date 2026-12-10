// Kitchen Memory
// Copyright © 2026 the Kitchen Memory contributors.
// SPDX-License-Identifier: MIT

import Foundation
import UndoKit

extension RecipeOrganizationHistory {
  /// Changes only when a Recipe publication or disposition has an accepted receipt.
  public var latestAuthorityReceiptID: UUID? { host?.latestAuthorityReceiptID }

  /// Inspect each direction independently, without changing the durable timeline.
  /// Opening a draft or editing an Entry must not consume the action it protects.
  public func withheldActions(editingSession: CookingSession.ID? = nil, editingEntry: SessionEntry.ID? = nil,
                              editingPhotoSession: CookingSession.ID? = nil, editingPhoto: SessionPhoto.ID? = nil)
    -> (undo: Bool, redo: Bool) {
    guard let session, session.status.phase == .ready else { return (true, true) }
    guard let generation = session.snapshot.generation else { return (true, true) }
    guard let names = try? session.advanced.nativeActionNames(resolve: { payload in
      if payload.family == RecipeDraftHistoryPresentation.family {
        return "draft|" + payload.data.base64EncodedString()
      }
      guard payload.family == Self.actionPresentationFamily else { return nil }
      return String(data: payload.data, encoding: .utf8)
    }).names else { return (true, true) }
    func withheld(_ name: String, wasForward: Bool) -> Bool {
      let parts = name.split(separator: "|")
      if parts.first == "draft" {
        guard parts.count == 2, let data = Data(base64Encoded: String(parts[1])),
              let metadata = try? JSONDecoder().decode(RecipeDraftHistoryPresentation.self, from: data)
        else { return true }
        return draftHost?.isProved(metadata, wasForward: wasForward, generation: generation) != true
      }
      if parts.first == "merge-component" {
        return parts.count < 3 || parts.dropFirst().contains { rawID in
          guard let id = UUID(uuidString: String(rawID)) else { return true }
          return drafts?.permitsHistorySaveCompensation(for: .init(rawValue: id)) == false
        }
      }
      if parts.first == "save-recipe" {
        guard parts.count == 2, let id = UUID(uuidString: String(parts[1])) else { return true }
        return drafts?.permitsHistorySaveCompensation(for: Recipe.ID(rawValue: id)) == false
      }
      if parts.first?.hasPrefix("session-photo-") == true {
        guard parts.count == 3, let editingPhotoSession, let editingPhoto else { return false }
        return parts[1] == editingPhotoSession.rawValue.uuidString
          && parts[2].split(separator: ",").contains { $0 == editingPhoto.rawValue.uuidString }
      }
      guard parts.count == 3, let editingSession, let editingEntry else { return false }
      return parts[1] == editingSession.rawValue.uuidString && parts[2] == editingEntry.rawValue.uuidString
    }
    return (withheld(names.undo, wasForward: true), withheld(names.redo, wasForward: false))
  }
}
