// Kitchen Memory
// Copyright © 2026 the Kitchen Memory contributors.
// SPDX-License-Identifier: MIT

import Foundation
import UndoKit

public extension RecipeOrganizationHistory {
  nonisolated static let smartFolderPresentationFamily = "kitchenmemory.smart-folder.action"

  var latestSmartFolderReceiptID: UUID? { smartFolderHost?.latestReceiptID }

  /// Submits a stable Smart Folder change as one native Undo group.
  func changeSmartFolder(_ command: SmartFolderCommand) async throws -> HistorySubmissionResult {
    guard let session, let host, let smartFolderOperation else { throw RecipeOrganizationHistoryError.notOpen }
    _ = try await invalidateInterference()
    guard host.pending == nil, !sessionDeliveryIsBlocked else { throw RecipeOrganizationHistoryError.ineligible }
    return await (try session.commands(for: smartFolderOperation))
      .submit(.init(group: UUID(), command: command))
  }
}
