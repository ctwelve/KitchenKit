// Kitchen Memory
// Copyright © 2026 the Kitchen Memory contributors.
// SPDX-License-Identifier: MIT

import Foundation
import UndoKit

extension RecipeDraftHistoryHost {
  func editPhoto(_ draftID: UUID, input: RecipeDraftPhotoPreparation, in session: HistorySession,
                 operation: HistoryOperation<RecipeDraftHistoryRequest>) async throws -> RecipeDraftPhotoResult {
    let request = RecipeDraftHistoryRequest(draftID: draftID, photo: input.action)
    stagedPhotos[request.id] = input
    defer { stagedPhotos[request.id] = nil; photoFailures.remove(request.id) }
    let handle = try session.commands(for: operation)
    let result = await handle.submit(request)
    await maintainMedia(in: session)
    if case .accepted = result { return .accepted }
    if photoFailures.contains(request.id) {
      if let fallback = input.fallback(draftID: draftID) { return .needsConfirmation(fallback) }
      return .retentionFailed
    }
    return .unchanged
  }

  func confirmPhoto(_ fallback: RecipeDraftPhotoFallback, in session: HistorySession?) -> Bool {
    guard let draft = drafts.editableDraft(fallback.draftID), var media = draft.session.media,
          let index = media.firstIndex(where: { fallback.original.sameAuthoredPhoto(as: $0) }) else { return false }
    if let replacement = fallback.replacement {
      media[index] = replacement
    } else {
      media.remove(at: index)
    }
    if let session {
      guard session.status.phase == .ready, !session.snapshot.hasPending else { return false }
    }
    var edited = draft.session
    edited.media = media
    // This is deliberately not a recorded action. UndoKit offers no way to
    // retire only a matching Redo group without inventing a history action.
    // Existing photo effects recheck the actual photo and gap at delivery.
    draft.session = edited
    return true
  }

  /// Normal UndoKit consolidation always protects ordinary history depth and shared references.
  /// Cleanup touches only checked private copies under this scene's dedicated Retention Store.
  func maintainMedia(in session: HistorySession) async {
    guard !mediaMaintenanceIsRunning, session.status.phase == .ready, !session.snapshot.hasPending,
          FileManager.default.fileExists(atPath: photoStore.directory.path) else { return }
    mediaMaintenanceIsRunning = true
    defer { mediaMaintenanceIsRunning = false }
    do {
      if try session.advanced.readIdentity().latestGroupID != nil {
        let checkpoint = try session.advanced.createCheckpoint(id: UUID(), name: nil,
          state: HistoryPayload(family: "kitchenmemory.recipe-draft.retention-boundary", data: Data()), resources: [])
        var more = true
        while more {
          let batch = try session.advanced.consolidateHistory(through: checkpoint.id,
            policy: HistoryRetentionPolicy(targetDetailedGroups: 0))
          more = batch.hasMore
        }
      }
      try await photoStore.collect(in: session.advanced)
    } catch {
      // Failed reads never authorize reclamation. The next accepted or restored
      // scene pass retries with a fresh coherent reference census.
    }
  }
}
