// Kitchen Memory
// Copyright © 2026 the Kitchen Memory contributors.
// SPDX-License-Identifier: MIT

import Foundation

/// Identity and intent only. The retained draft, not history, owns unpublished Recipe bytes.
struct RecipeAuthorityHistoryChange: Codable, Equatable, Sendable {
  enum Action: String, Codable, Sendable {
    case save = "save-recipe"
    case delete = "delete-recipe"
    case restore = "restore-recipe"
  }

  enum Step: Codable, Equatable, Sendable {
    case save(RecipeSaveCommand.ID, digest: Data, source: RecipeRevision.ID, target: RecipeRevision.ID)
    case select(source: RecipeRevision.ID, target: RecipeRevision.ID)
    case delete(RecipeDeleteCommand?)
    case restore(RecipeRestoreCommand?)
  }

  let anchorID: UUID
  let recipeID: Recipe.ID
  let action: Action
  let baseline: Data
  let step: Step

  var actionName: String { action.rawValue }

  var saveCommandID: RecipeSaveCommand.ID? {
    guard case .save(let id, _, _, _) = step else { return nil }
    return id
  }

  var isSelection: Bool {
    guard case .select = step else { return false }
    return true
  }

  var isCompensation: Bool {
    switch step {
    case .select, .delete(nil), .restore(nil): true
    case .save, .delete(.some), .restore(.some): false
    }
  }

  var replay: Self {
    switch step {
    case let .save(_, _, source, target): replacing(step: .select(source: source, target: target))
    case .select: self
    case .delete: replacing(step: .delete(nil))
    case .restore: replacing(step: .restore(nil))
    }
  }

  var inverse: Self {
    switch replay.step {
    case let .select(source, target): replacing(step: .select(source: target, target: source))
    case .delete: replacing(step: .restore(nil))
    case .restore: replacing(step: .delete(nil))
    case .save: self
    }
  }

  private func replacing(step: Step) -> Self {
    Self(anchorID: anchorID, recipeID: recipeID, action: action, baseline: baseline, step: step)
  }
}

enum RecipeAuthorityHistoryIntent: Codable, Equatable, Sendable {
  case save(RecipeSaveCommand.ID)
  case select(RecipeSelectionCommand)
  case delete(RecipeDeleteCommand)
  case restore(RecipeRestoreCommand)
}

/// Only a proved same-scene disposition transition can advance earlier Folder/Tag witnesses.
struct RecipeDispositionHistoryAdvance: Codable, Equatable, Sendable {
  let recipeID: Recipe.ID
  let before: RecipeHistoryDisposition
  let after: RecipeHistoryDisposition
  let actualAuthorityBefore: Data
}

struct RecipeHistoryDisposition: Codable, Equatable, Sendable {
  let deletions: [UUID]
  let restorations: [UUID]
  let active: [UUID]
  let deletionEvidence: [Data]
  let restorationEvidence: [Data]
}

extension RecipeOrganizationHistoryChange {
  init(recipeAuthority: RecipeAuthorityHistoryChange) {
    self.init(anchorID: recipeAuthority.anchorID, recipeID: recipeAuthority.recipeID, before: nil, after: nil,
      baseline: recipeAuthority.baseline, folderBaseline: Data(), recipeAuthority: recipeAuthority)
  }
}
