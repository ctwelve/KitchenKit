// Kitchen Memory
// Copyright © 2026 the Kitchen Memory contributors.
// SPDX-License-Identifier: MIT

import Foundation

/// Destination policy for an automatic first Save, resolved from local Folder evidence.
public enum RecipeImportDestination: Equatable, Sendable {
  case unfiled
  case folder(Folder.ID)
  case suggestedFolder(String)
}

/// The placement retained with the exact automatic Save.
public enum RecipeImportPlacement: Codable, Equatable, Sendable {
  case unfiled
  case folder(Folder.ID)
  case destinationUnavailable
}
