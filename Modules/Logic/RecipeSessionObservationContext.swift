// Kitchen Memory
// Copyright © 2026 the Kitchen Memory contributors.
// SPDX-License-Identifier: MIT

import Foundation

@MainActor
struct RecipeSessionObservationContext {
  let source: RecipeSessionSource
  let session: CookingSessionProjection
  let status: RecipeSessionObservationReview.OriginalRecipe
  let currentRecipe: StoredRecipe?
  let exactRevision: RecipeRevision?
}

extension RecipeDrafts {
  func sessionEditContext(_ id: CookingSession.ID, using sessions: CookingSessions)
    throws -> RecipeSessionObservationContext {
    guard library.ownsSessionKitchen(sessions.kitchenID) else {
      throw RecipeSessionObservationError.finishedSessionUnavailable
    }
    let material = try sessions.requiredEvidence(id: id)
    guard case let .session(session) = SessionEvidenceProjector.project(material),
          session.lifecycle == .finished, session.disposition == .ordinary,
          let closure = session.selectedClosureID, let root = material.roots.first else {
      throw RecipeSessionObservationError.finishedSessionUnavailable
    }
    let source = RecipeSessionSource(recipeID: root.recipeID, revisionID: root.recipeRevisionID,
                                     cookedTitle: session.snapshot.title, sessionID: id, closureID: closure)
    let authority = try library.authorityForSessionRecipe(source.recipeID)
    switch authority {
    case let .available(recipe):
      return .init(source: source, session: session, status: .available,
                   currentRecipe: .init(recipe: recipe.recipe, revision: recipe.current),
                   exactRevision: recipe.revisions.first { $0.revision.id == source.revisionID }?.revision)
    case let .deleted(recipe):
      return .init(source: source, session: session, status: .deleted, currentRecipe: nil,
                   exactRevision: recipe.revisions.first { $0.revision.id == source.revisionID }?.revision)
    default:
      return .init(source: source, session: session, status: .unavailable, currentRecipe: nil, exactRevision: nil)
    }
  }

  func sessionReferences(
    _ context: RecipeSessionObservationContext, choosing selection: RecipeSessionObservationSelection,
    using sessions: CookingSessions
  ) throws -> RecipeSessionReferences {
    let wantedEntries = context.session.entries.filter { selection.entries.contains($0.id) }
    let wantedPhotos = context.session.photos.filter { selection.photos.contains($0.id) }
    guard selection.closureID == nil || selection.closureID == context.source.closureID,
          wantedEntries.count == selection.entries.count, wantedPhotos.count == selection.photos.count else {
      throw RecipeSessionObservationError.selectionUnavailable
    }
    let photos = wantedPhotos.map { photo in
      RecipeSessionPhotoReference(
        photo: photo, jpeg: try? sessions.photoBytes(photo, sessionID: context.source.sessionID)
      )
    }
    return .init(source: context.source, snapshot: context.session.snapshot, workingScale: context.session.workingScale,
                 entries: wantedEntries, photos: photos)
  }

  func prepareFirstPublication(_ draft: RecipeEditingDraft) throws -> RecipeSaveCommand {
    if let authored = draft.sessionCopyBase {
      let changed = try RecipeReconciliation.applyingEditorChanges(
        from: draft.session, to: authored, trimChangedText: true)
      return try library.prepareSessionCopySave(changed ?? authored)
    }
    return try library.prepareSave(from: draft.session.validatedDraft(), original: nil, observedSelectionIDs: [])
  }

  func retainSessionReferences(
    _ references: RecipeSessionReferences, original: StoredRecipe?, copied: RecipeDraft?
  ) throws -> RecipeEditingDraft {
    guard storageIsAvailable else { throw RecipeSessionObservationError.draftUnavailable }
    let previousDrafts = drafts
    let draft: RecipeEditingDraft
    if let original, let retained = drafts.first(where: { $0.original?.id == original.id }) {
      draft = retained
    } else {
      draft = RecipeEditingDraft(original: original, draft: copied)
      draft.sessionCopyBase = copied
      if let original {
        let heads = try library.editingSelectionHeads(for: original.id)
        draft.observedSelectionIDs = Array(Set(heads)).sorted { $0.rawValue.uuidString < $1.rawValue.uuidString }
        draft.originalAuthorityWitness = try library.editingAuthorityWitness(for: original.id)
      }
      drafts.append(draft)
      observe(draft)
    }
    guard draft.pendingSave == nil else { throw RecipeSessionObservationError.draftUnavailable }
    let previousReferences = draft.finishedSessionReferences
    if let index = draft.finishedSessionReferences.firstIndex(where: { $0.id == references.id }) {
      draft.finishedSessionReferences[index].merge(references)
    } else {
      draft.finishedSessionReferences.append(references)
    }
    guard persist() else {
      draft.finishedSessionReferences = previousReferences
      drafts = previousDrafts
      throw RecipeSessionObservationError.draftUnavailable
    }
    return draft
  }
}

extension RecipeSessionReferences {
  mutating func merge(_ other: Self) {
    let selectedEntries = Set(entries.map(\.id))
    entries.append(contentsOf: other.entries.filter { !selectedEntries.contains($0.id) })
    for reference in other.photos {
      if let index = photos.firstIndex(where: { $0.id == reference.id }) {
        if photos[index].jpeg == nil { photos[index].jpeg = reference.jpeg }
      } else { photos.append(reference) }
    }
  }
}
