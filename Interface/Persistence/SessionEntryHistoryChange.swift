// Kitchen Memory
// Copyright © 2026 the Kitchen Memory contributors.
// SPDX-License-Identifier: MIT

import Foundation

/// One deliberate ordinary edit. The new Entry identity is assigned before
/// delivery so a draft and its accepted submission can be reconciled exactly.
public enum SessionEntryHistoryOperation: Equatable, Sendable {
  case submit(id: SessionEntry.ID, text: String, target: SessionProgressTarget?)
  case withdraw(SessionEntry.ID)
  case revise(SessionEntry.ID, text: String, target: SessionProgressTarget?)
  case retarget(SessionEntry.ID, target: SessionProgressTarget?)
}

struct SessionEntryHistoryChange: Codable, Equatable, Sendable {
  enum Kind: String, Codable, Sendable { case submit, withdraw, revise, retarget }

  let sessionID: CookingSession.ID
  let recipeID: Recipe.ID
  let entryID: SessionEntry.ID
  let kind: Kind
  let before: SessionEntry?
  let after: SessionEntry?
  let baseline: Data
  let originalSubmission: Bool

  var presentationName: String { "session-\(kind.rawValue)-entry" }

  var inverse: Self {
    Self(sessionID: sessionID, recipeID: recipeID, entryID: entryID, kind: kind,
      before: after, after: before, baseline: baseline, originalSubmission: false)
  }

  var replay: Self { inverse.inverse }
}

extension SessionEntry {
  /// Swift String equality treats canonically equivalent spellings as equal.
  /// Authored text is explicitly byte-exact at this evidence boundary.
  func hasExactValue(_ other: Self) -> Bool {
    id == other.id && target == other.target && text.utf8.elementsEqual(other.text.utf8)
  }
}

extension RecipeOrganizationHistoryChange {
  init(sessionEntry: SessionEntryHistoryChange) {
    self.init(anchorID: sessionEntry.entryID.rawValue, recipeID: sessionEntry.recipeID,
      before: nil, after: nil, baseline: Data(), folderBaseline: Data(), sessionEntry: sessionEntry)
  }
}
