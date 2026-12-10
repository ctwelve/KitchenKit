// Kitchen Memory
// Copyright © 2026 the Kitchen Memory contributors.
// SPDX-License-Identifier: MIT

import Foundation

/// Available explicit editing paths and closed evidence to inspect before selecting observations.
public struct RecipeSessionObservationReview: Sendable {
  public enum OriginalRecipe: Equatable, Sendable {
    case available
    case deleted
    case unavailable
  }

  public let source: RecipeSessionSource
  public let snapshot: ExecutionSnapshot
  public let workingScale: SessionWorkingScale?
  public let entries: [SessionEntry]
  public let photos: [SessionPhoto]
  public let originalRecipe: OriginalRecipe
  /// False when the exact fully authored source is missing; a snapshot is never substituted.
  public let canCreateNewRecipe: Bool
}

/// Explicit refinement could not safely attach to a draft or obtain the selected evidence.
public enum RecipeSessionObservationError: Error, Equatable, Sendable {
  case finishedSessionUnavailable
  case originalRecipeDeleted
  case originalRecipeUnavailable
  case cookedRevisionUnavailable
  case selectionUnavailable
  case draftUnavailable
  case photoBytesUnavailable
}

@MainActor
public extension RecipeDrafts {
  /// Reads the already selected Finished Closure without making a draft or changing Recipe authority.
  func reviewFinishedSession(_ id: CookingSession.ID, using sessions: CookingSessions)
    throws -> RecipeSessionObservationReview {
    let context = try sessionEditContext(id, using: sessions)
    return RecipeSessionObservationReview(
      source: context.source, snapshot: context.session.snapshot, workingScale: context.session.workingScale,
      entries: context.session.entries, photos: context.session.photos, originalRecipe: context.status,
      canCreateNewRecipe: context.exactRevision != nil
    )
  }

  /// Reuses the original Recipe's editing draft, retaining selections without editing any Recipe fields.
  func editFromFinishedSession(
    _ id: CookingSession.ID, choosing selection: RecipeSessionObservationSelection, using sessions: CookingSessions
  ) throws -> RecipeEditingDraft {
    let context = try sessionEditContext(id, using: sessions)
    guard let original = context.currentRecipe else {
      throw context.status == .deleted
        ? RecipeSessionObservationError.originalRecipeDeleted : .originalRecipeUnavailable
    }
    let references = try sessionReferences(context, choosing: selection, using: sessions)
    return try retainSessionReferences(references, original: original, copied: nil)
  }

  /// Makes an unpublished copy from the fully authored Revision actually cooked.
  /// The Session's working scale, Entries, and photos are reference material only.
  func createRecipeFromFinishedSession(
    _ id: CookingSession.ID, choosing selection: RecipeSessionObservationSelection, using sessions: CookingSessions
  ) throws -> RecipeEditingDraft {
    let context = try sessionEditContext(id, using: sessions)
    guard let revision = context.exactRevision else { throw RecipeSessionObservationError.cookedRevisionUnavailable }
    let references = try sessionReferences(context, choosing: selection, using: sessions)
    let copied = library.copySessionRecipe(revision, source: context.source)
    return try retainSessionReferences(references, original: nil, copied: copied)
  }

  /// Deliberately adds one retained photo as independently owned gallery content.
  /// Uses exact prepared bytes, and never implicitly imports a Session caption or target.
  @discardableResult
  func incorporateSessionPhoto(
    _ id: SessionPhoto.ID, from closureID: SessionClosure.ID, in draftID: UUID, using sessions: CookingSessions
  ) throws -> RecipeMedia.ID {
    let (draft, position, bytes) = try sessionPhotoForIncorporation(id, from: closureID, in: draftID, using: sessions)
    let (groupIndex, photoIndex) = position
    let reference = draft.finishedSessionReferences[groupIndex].photos[photoIndex]
    if let existing = draft.session.media?.first(where: reference.photo.matchesGalleryPhoto) { return existing.id }
    let media = RecipeMedia(role: .gallery, imageData: bytes)
    let previousMedia = draft.session.media
    draft.replaceSessionObservationMedia((previousMedia ?? []) + [media])
    draft.finishedSessionReferences[groupIndex].photos[photoIndex].jpeg = bytes
    guard persist() else {
      draft.replaceSessionObservationMedia(previousMedia)
      draft.finishedSessionReferences[groupIndex].photos[photoIndex].jpeg = reference.jpeg
      throw RecipeSessionObservationError.draftUnavailable
    }
    return media.id
  }
}

extension RecipeDrafts {
  func sessionPhotoForIncorporation(
    _ id: SessionPhoto.ID, from closureID: SessionClosure.ID, in draftID: UUID, using sessions: CookingSessions
  ) throws -> (RecipeEditingDraft, (group: Int, photo: Int), Data) {
    guard storageIsAvailable, library.ownsSessionKitchen(sessions.kitchenID),
          let draft = drafts.first(where: { $0.id == draftID }), draft.pendingSave == nil else {
      throw RecipeSessionObservationError.draftUnavailable
    }
    guard let groupIndex = draft.finishedSessionReferences.firstIndex(where: { $0.id == closureID }),
          let photoIndex = draft.finishedSessionReferences[groupIndex].photos.firstIndex(where: { $0.id == id }) else {
      throw RecipeSessionObservationError.selectionUnavailable
    }
    let group = draft.finishedSessionReferences[groupIndex]
    let reference = group.photos[photoIndex]
    guard let bytes = try reference.resolvedJPEG(in: group.source.sessionID, using: sessions) else {
      throw RecipeSessionObservationError.photoBytesUnavailable
    }
    return (draft, (groupIndex, photoIndex), bytes)
  }
}

public extension RecipeEditingDraft {
  /// Whether this referenced Session photo is already represented in the current Recipe gallery.
  func containsGalleryPhoto(from reference: RecipeSessionPhotoReference) -> Bool {
    session.media?.contains(where: reference.photo.matchesGalleryPhoto) == true
  }
}

extension SessionPhoto {
  func matchesGalleryPhoto(_ media: RecipeMedia) -> Bool {
    media.role == .gallery && media.assetName == RecipeMedia.privateReference(forDigest: digest)
  }
}

public extension RecipeSessionPhotoReference {
  /// Prefers the verified draft copy and permits later hydration through the original Session.
  @MainActor
  func resolvedJPEG(in sessionID: CookingSession.ID, using sessions: CookingSessions) throws -> Data? {
    try verifiedRetainedJPEG ?? sessions.photoBytes(photo, sessionID: sessionID)
  }
}
