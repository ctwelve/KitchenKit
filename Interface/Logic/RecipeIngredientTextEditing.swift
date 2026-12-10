// Kitchen Memory
// Copyright © 2026 the Kitchen Memory contributors.
// SPDX-License-Identifier: MIT

import Foundation

public extension RecipeEditingDraft {
  /// Begins one native editor's transient semantic history, retiring any previous editor.
  /// Retain the returned editing interface for the native view's lifetime and call `end()` on teardown.
  func beginIngredientTextEditing() -> RecipeIngredientTextEditing {
    ingredientTextEditing?.end()
    prepareIngredientText()
    let editing = RecipeIngredientTextEditing(draft: self)
    ingredientTextEditing = editing
    return editing
  }
}

/// Ingredient meaning and identity history for one native text editor attached to a live draft.
///
/// Native controls own undo grouping and delivery; this interface restores the matching semantic
/// contents and carries subsequent precision edits across those contents. History is never encoded.
@MainActor
public final class RecipeIngredientTextEditing {
  private typealias DisplacedComponents = [RecipeComponentLink.ID: DisplacedComponent]

  private struct DisplacedComponent {
    let section: IngredientSection.ID
    let fallback: IngredientSection.ID?

    func restoring(_ position: Int?, from previous: [IngredientSection.ID], to current: [IngredientSection.ID])
      -> Int? {
      guard !previous.contains(section) else { return nil }
      if let fallback {
        guard let index = previous.firstIndex(of: fallback), position == index else { return nil }
      } else if position != nil {
        return nil
      }
      return current.firstIndex(of: section)
    }
  }

  private struct Extent {
    static var initial: Self { Self(before: 0, after: 0, removedOnEdit: [:]) }

    let before: Int
    let after: Int
    var removedOnEdit: DisplacedComponents
    var removedOnUndo: DisplacedComponents = [:]
  }

  private let draft: RecipeEditingDraft
  private var snapshots: [RecipeIngredientTextDraft]
  private var edits: [Extent] = [.initial]
  private var snapshotIndex = 0
  /// After a structural change, a native inverse must match a rebased semantic
  /// snapshot instead of interpreting unknown text as a new edit.
  public private(set) var requiresKnownNativeUndoTarget = false

  /// An incompatible structured change invalidates only this control's old
  /// native registrations, including when the visible string did not change.
  public private(set) var nativeUndoRevision = 0

  /// Current semantic text document for this editor, including pending lines and proposals.
  public var document: RecipeIngredientTextDraft {
    draft.session.ingredientText ?? snapshots[snapshotIndex]
  }
  /// Whether this interface is still attached to the live draft and no Save has frozen it.
  public var isActive: Bool { draft.ingredientTextEditing === self && draft.pendingSave == nil }

  init(draft: RecipeEditingDraft) {
    self.draft = draft
    snapshots = [draft.session.ingredientText ?? .init(sections: draft.session.ingredientSections)]
  }

  /// Releases semantic history and prevents any later callback from this editor changing the draft.
  public func end() {
    draft.retireIngredientTextEditing(self)
    snapshots = [document]
    edits = [.initial]
    snapshotIndex = 0
  }

  /// Applies a UTF-16 replacement reported by a native control. `source` is its pre-edit text;
  /// mismatched sources and invalid ranges are rejected without mutation or persistence.
  /// Ordinary typing leaves the active line pending; newline insertion completes affected lines.
  @discardableResult
  public func replaceCharacters(in range: NSRange, with replacement: String, source: String,
                                undoing: Bool = false, redoing: Bool = false, locale: Locale = .current) -> Bool {
    guard isActive, source == document.text,
          range.location >= 0, range.length >= 0, range.location <= (source as NSString).length,
          range.length <= (source as NSString).length - range.location else { return false }
    var value = document
    let resultingText = (source as NSString).replacingCharacters(in: range, with: replacement)
    guard resultingText != source else { return false }
    let restoredIndex: Int?
    if undoing {
      restoredIndex = snapshots.indices.prefix(snapshotIndex).last { snapshots[$0].text == resultingText }
    } else if redoing {
      restoredIndex = snapshots.indices.dropFirst(snapshotIndex + 1).first { snapshots[$0].text == resultingText }
    } else {
      restoredIndex = nil
    }
    var components = draft.session.components
    if let restoredIndex {
      restoreComponentPositions(&components, to: restoredIndex)
      snapshotIndex = restoredIndex
      value = snapshots[restoredIndex]
    } else {
      if (undoing || redoing) && requiresKnownNativeUndoTarget { return false }
      value.replaceCharacters(in: range, with: replacement)
      let cursor = range.location + (replacement as NSString).length
      value.finishEditing(locale: locale, excludingLineAtUTF16Offset: replacement.contains("\n") ? nil : cursor)
      let removed = repositionComponents(&components, from: draft.session.ingredientSections, to: value.sections)
      snapshots = Array(snapshots.prefix(snapshotIndex + 1)) + [value]
      edits = Array(edits.prefix(snapshotIndex + 1)) + [
        Extent(before: NSMaxRange(range), after: cursor, removedOnEdit: removed),
      ]
      snapshotIndex += 1
    }
    return draft.updateIngredientText(value, components: components, from: self)
  }

  /// Applies a native undo/redo outcome when a platform omits its replacement callback.
  /// An outcome already delivered through replacement is a no-op.
  @discardableResult
  public func observeNativeUndo(text: String, redoing: Bool, locale: Locale = .current) -> Bool {
    replaceCharacters(in: NSRange(location: 0, length: (document.text as NSString).length), with: text,
                      source: document.text, undoing: !redoing, redoing: redoing, locale: locale)
  }

  /// Completes paste, blur, or completed lines while optionally leaving the active UTF-16 offset pending.
  @discardableResult
  public func completeLines(excluding offset: Int? = nil, locale: Locale = .current) -> Bool {
    guard isActive else { return false }
    var value = document
    value.finishEditing(locale: locale, excludingLineAtUTF16Offset: offset)
    var components = draft.session.components
    let removed = repositionComponents(&components, from: draft.session.ingredientSections, to: value.sections)
    edits[snapshotIndex].removedOnEdit.merge(removed) { existing, latest in
      guard existing.fallback == latest.section else { return latest }
      return DisplacedComponent(section: existing.section, fallback: latest.fallback)
    }
    snapshots[snapshotIndex] = value
    return draft.updateIngredientText(value, components: components, from: self)
  }

  private func restoreComponentPositions(_ components: inout [RecipeComponentLink], to restoredIndex: Int) {
    guard !components.isEmpty else { return }
    let forward = restoredIndex > snapshotIndex
    let step = forward ? 1 : -1
    var previous = draft.session.ingredientSections
    // A native group can cross several callbacks, each with a different displaced anchor.
    for destination in stride(from: snapshotIndex + step, through: restoredIndex, by: step) {
      let edge = forward ? destination : destination + 1
      let current = snapshots[destination].sections
      let restoring = forward ? edits[edge].removedOnUndo : edits[edge].removedOnEdit
      let displaced = repositionComponents(&components, from: previous, to: current, restoring: restoring)
      if forward {
        edits[edge].removedOnEdit = displaced
      } else {
        edits[edge].removedOnUndo = displaced
      }
      previous = current
    }
  }

  private func repositionComponents(_ components: inout [RecipeComponentLink], from previous: [IngredientSection],
                                    to current: @autoclosure () -> [IngredientSection],
                                    restoring: DisplacedComponents = [:])
    -> DisplacedComponents {
    guard !components.isEmpty else { return [:] }
    let previousIDs = previous.map(\.id)
    let currentIDs = current().map(\.id)
    guard previousIDs != currentIDs else { return [:] }
    let removedIDs = Set(previousIDs).subtracting(currentIDs)
    let projection = RecipeComponentSectionPositions(from: previousIDs, to: currentIDs)
    var displaced: DisplacedComponents = [:]
    for index in components.indices {
      let id = components[index].id
      let before = components[index].ingredientPosition
      let after = restoring[id]?.restoring(before, from: previousIDs, to: currentIDs) ?? projection.projected(before)
      components[index].ingredientPosition = after
      if let before, previousIDs.indices.contains(before), removedIDs.contains(previousIDs[before]) {
        displaced[id] = DisplacedComponent(section: previousIDs[before], fallback: after.map { currentIDs[$0] })
      }
    }
    return displaced
  }

  func synchronize(retainingControl: Bool = false) {
    guard let current = draft.session.ingredientText else { end(); return }
    let previous = snapshots[snapshotIndex]
    guard current != previous else { return }
    if current.text != previous.text || current.lines.map(\.id) != previous.lines.map(\.id) {
      if retainingControl {
        requiresKnownNativeUndoTarget = true
        if let rebased = retainingUnshiftedNativeRanges(from: previous, to: current) {
          snapshots = rebased
        } else {
          snapshots = [current]
          edits = [.initial]
          snapshotIndex = 0
          nativeUndoRevision &+= 1
        }
      } else {
        end()
      }
    } else {
      snapshots = snapshots.map { $0.preservingAdjustments(from: previous, to: current) }
      snapshots[snapshotIndex] = current
    }
  }

  private func retainingUnshiftedNativeRanges(
    from previous: RecipeIngredientTextDraft, to current: RecipeIngredientTextDraft
  ) -> [RecipeIngredientTextDraft]? {
    let stable = zip(previous.lines, current.lines).prefix { $0 == $1 }.count
    let oldSuffix = previous.lines.dropFirst(stable), newSuffix = current.lines.dropFirst(stable)
    var rebased: [RecipeIngredientTextDraft] = []
    var priorLength = 0
    for (snapshot, extent) in zip(snapshots, edits) {
      guard let result = snapshot.rebasingHistorySuffix(oldSuffix, to: newSuffix, previous: previous, current: current)
      else { return nil }
      if extent.before > priorLength || extent.after > result.prefixLength { return nil }
      rebased.append(result.document)
      priorLength = result.prefixLength
    }
    return rebased
  }
}
