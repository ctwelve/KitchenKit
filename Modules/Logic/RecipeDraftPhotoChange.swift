// Kitchen Memory
// Copyright © 2026 the Kitchen Memory contributors.
// SPDX-License-Identifier: MIT

import Foundation

/// A photo inverse carries only metadata and references to previously secured exact bytes.
enum RecipeDraftPhotoChange: Codable, Sendable {
  typealias Attachment = RecipeDraftPhotoStore.Attachment
  typealias Gap = RecipeDraftHistoryPlacement<RecipeMedia.ID>
  case hero(before: Attachment?, after: Attachment?, placement: Gap?)
  case galleryAdd([Attachment], Gap)
  case galleryRemove(Attachment, Gap)
  case galleryMove(RecipeDraftListEdit<RecipeMedia>)

  var retainedKeys: Set<String> {
    let attachments: [Attachment]
    switch self {
    case .hero(let before, let after, _): attachments = [before, after].compactMap { $0 }
    case .galleryAdd(let retained, _): attachments = retained
    case .galleryRemove(let retained, _): attachments = [retained]
    case .galleryMove: attachments = []
    }
    return Set(attachments.compactMap(\.retainedKey))
  }

  private enum GalleryDelivery {
    case insertBatch
    case removeBatch
  }

  func apply(to session: inout RecipeEditSession, forward: Bool, store: RecipeDraftPhotoStore) -> Bool {
    var media = session.media ?? []
    do {
      switch self {
      case .hero(let before, let after, let placement):
        guard (before != nil && after != nil) || placement != nil,
              try Self.applyHero(to: &media, from: forward ? before : after, to: forward ? after : before,
                                 placement: placement, allowsLaterMedia: before == nil, store: store)
        else { return false }
      case .galleryAdd(let members, let gap):
        guard try Self.applyGallery(members, at: gap, delivery: forward ? .insertBatch : .removeBatch,
                                    media: &media, store: store) else { return false }
      case .galleryRemove(let member, let gap):
        guard try Self.applyGalleryRemoval(member, at: gap, removing: forward,
                                    media: &media, store: store) else { return false }
      case .galleryMove(let move):
        var next = media.filter { $0.role == .gallery }
        guard move.apply(to: &next, forward: forward) else { return false }
        for (photo, index) in zip(next, media.indices.filter({ media[$0].role == .gallery })) { media[index] = photo }
      }
      session.media = media
      return true
    } catch { return false }
  }

  private static func applyHero(
    to media: inout [RecipeMedia], from expected: Attachment?, to next: Attachment?, placement: Gap?,
    allowsLaterMedia: Bool, store: RecipeDraftPhotoStore
  ) throws -> Bool {
    func insertionIndex(in ids: [RecipeMedia.ID]) -> Int? {
      guard let placement else { return nil }
      return allowsLaterMedia ? placement.indexAfterLeadingAnchor(in: ids) : placement.index(in: ids)
    }
    let positions = media.indices.filter { media[$0].role == .hero }
    if let expected {
      guard positions.count == 1, let index = positions.first, expected.matches(media[index]) else { return false }
      if let next {
        guard !media.contains(where: { $0.id == next.photo.id }) else { return false }
        media[index] = try store.restore(next)
      } else {
        var remaining = media.map(\.id)
        remaining.remove(at: index)
        guard !remaining.contains(expected.photo.id), insertionIndex(in: remaining) == index else { return false }
        media.remove(at: index)
      }
    } else {
      guard positions.isEmpty, let next, !media.contains(where: { $0.id == next.photo.id }),
            let index = insertionIndex(in: media.map(\.id)) else { return false }
      media.insert(try store.restore(next), at: index)
    }
    return true
  }

  private static func applyGalleryRemoval(
    _ member: Attachment, at gap: Gap, removing: Bool, media: inout [RecipeMedia], store: RecipeDraftPhotoStore
  ) throws -> Bool {
    guard member.photo.role == .gallery else { return false }
    if removing {
      guard let index = media.firstIndex(where: { $0.id == member.photo.id }), member.matches(media[index]) else {
        return false
      }
      var remaining = media.map(\.id)
      remaining.remove(at: index)
      guard gap.index(in: remaining) == index else { return false }
      media.remove(at: index)
    } else {
      guard !media.contains(where: { $0.id == member.photo.id }), let index = gap.index(in: media.map(\.id)) else {
        return false
      }
      media.insert(try store.restore(member), at: index)
    }
    return true
  }

  private static func applyGallery(
    _ members: [Attachment], at gap: Gap, delivery: GalleryDelivery,
    media: inout [RecipeMedia], store: RecipeDraftPhotoStore
  ) throws -> Bool {
    let ids = Set(members.map(\.photo.id))
    guard !ids.isEmpty, ids.count == members.count else { return false }
    let gallery = media.filter { $0.role == .gallery }
    if delivery == .insertBatch {
      let galleryIDs = gallery.map(\.id)
      let placement = gap.indexAfterLeadingAnchor(in: galleryIDs)
      guard !media.contains(where: { ids.contains($0.id) }), let insertion = placement else {
        return false
      }
      let indices = media.indices.filter { media[$0].role == .gallery }
      let afterGallery = indices.last.map { $0 + 1 } ?? media.count
      let start = indices.indices.contains(insertion) ? indices[insertion] : afterGallery
      let restored = try members.map(store.restore)
      media.insert(contentsOf: restored, at: start)
      return true
    }
    let matched = gallery.filter { ids.contains($0.id) }
    guard matched.count == members.count, zip(members, matched).allSatisfy({ $0.matches($1) }) else { return false }
    let retainedIDs = gallery.map(\.id).filter { !ids.contains($0) }
    let placement = gap.indexAfterLeadingAnchor(in: retainedIDs)
    guard let placement, Array(gallery.dropFirst(placement).prefix(members.count)) == matched else { return false }
    media.removeAll { ids.contains($0.id) }
    return true
  }
}

private extension RecipeDraftHistoryPlacement {
  /// Later appends can remain after an added photo or batch, but the accepted
  /// leading neighbor still anchors the original placement.
  func indexAfterLeadingAnchor(in ids: [ID]) -> Int? {
    guard let before else { return 0 }
    guard let index = ids.firstIndex(of: before), ids.lastIndex(of: before) == index else { return nil }
    return index + 1
  }
}

/// Staged in memory until the ordered host accepts the corresponding request.
/// It is never serialized into UndoKit as image bytes.
enum RecipeDraftPhotoPreparation {
  case hero(before: RecipeMedia?, after: RecipeMedia?)
  case galleryAdd([RecipeMedia], adoption: RecipeDraftSessionPhotoAdoption? = nil)
  case galleryRemove(RecipeMedia)
  case galleryMove(RecipeMedia.ID, Int)

  init?(_ command: RecipeDraftPhotoCommand, from media: [RecipeMedia]) {
    switch command {
    case .replaceHero(let image):
      guard !image.isEmpty, media.filter({ $0.role == .hero }).count <= 1 else { return nil }
      self = .hero(before: media.first { $0.role == .hero }, after: RecipeMedia(role: .hero, imageData: image))
    case .removeHero:
      let heroes = media.filter { $0.role == .hero }
      guard heroes.count == 1, let hero = heroes.first else { return nil }
      self = .hero(before: hero, after: nil)
    case .addGallery(let images):
      let available = images.filter { !$0.isEmpty }
      guard !available.isEmpty else { return nil }
      self = .galleryAdd(available.map { RecipeMedia(role: .gallery, imageData: $0) })
    case .removeGallery(let id):
      guard let photo = media.first(where: { $0.role == .gallery && $0.id == id }) else { return nil }
      self = .galleryRemove(photo)
    case .moveGallery(let id, let offset):
      self = .galleryMove(id, offset)
    }
  }

  var action: RecipeDraftHistoryAction {
    switch self {
    case .hero(.none, _): .addHeroPhoto
    case .hero(_, .none): .removeHeroPhoto
    case .hero: .replaceHeroPhoto
    case .galleryAdd: .addGalleryPhotos
    case .galleryRemove: .removeGalleryPhoto
    case .galleryMove: .moveGalleryPhoto
    }
  }

  @MainActor
  func prepare(in draft: RecipeEditingDraft, store: RecipeDraftPhotoStore) throws -> RecipeDraftPhotoChange? {
    let media = draft.session.media ?? []
    let gallery = media.filter { $0.role == .gallery }
    switch self {
    case .hero(let before, let after):
      let positions = media.indices.filter { media[$0].role == .hero }
      let current = positions.first.map { media[$0] }
      guard positions.count == (before == nil ? 0 : 1), before?.sameAuthoredPhoto(as: current) ?? true else {
        return nil
      }
      let placement: RecipeDraftPhotoChange.Gap?
      if before == nil {
        placement = .init(gapIn: media.map(\.id), at: media.count)
      } else if after == nil, let index = positions.first {
        placement = .init(around: media.map(\.id), at: index)
      } else {
        placement = nil
      }
      return .hero(before: try current.map(store.retain), after: try after.map(store.retain), placement: placement)
    case .galleryAdd(let photos, let adoption):
      if let adoption {
        guard adoption.referenceIndices(in: draft) != nil, !gallery.contains(where: adoption.photo.matchesGalleryPhoto)
        else { return nil }
      }
      return .galleryAdd(try photos.map(store.retain), .init(gapIn: gallery.map(\.id), at: gallery.count))
    case .galleryRemove(let target):
      guard let index = media.firstIndex(where: { $0.role == .gallery && target.sameAuthoredPhoto(as: $0) }) else {
        return nil
      }
      return .galleryRemove(try store.retain(media[index]), .init(around: media.map(\.id), at: index))
    case .galleryMove(let id, let offset):
      return RecipeDraftListEdit.moving(id, by: offset, in: gallery).map(RecipeDraftPhotoChange.galleryMove)
    }
  }

  @MainActor
  func retainAdoptedReference(in draft: RecipeEditingDraft) {
    guard case .galleryAdd(let photos, let adoption?) = self, let bytes = photos.first?.imageData,
          let (group, index) = adoption.referenceIndices(in: draft) else { return }
    draft.finishedSessionReferences[group].photos[index].jpeg = bytes
  }

  func fallback(draftID: UUID) -> RecipeDraftPhotoFallback? {
    switch self {
    case .hero(.some(let before), let after):
      RecipeDraftPhotoFallback(id: UUID(), draftID: draftID, original: before, replacement: after)
    case .galleryRemove(let original):
      RecipeDraftPhotoFallback(id: UUID(), draftID: draftID, original: original, replacement: nil)
    default: nil
    }
  }
}

struct RecipeDraftSessionPhotoAdoption {
  let closureID: SessionClosure.ID
  let photo: SessionPhoto

  @MainActor
  func referenceIndices(in draft: RecipeEditingDraft) -> (Int, Int)? {
    guard let group = draft.finishedSessionReferences.firstIndex(where: { $0.id == closureID }),
          let index = draft.finishedSessionReferences[group].photos.firstIndex(where: { $0.photo == photo })
    else { return nil }
    return (group, index)
  }
}

extension RecipeMedia {
  func sameAuthoredPhoto(as candidate: Self?) -> Bool {
    guard let candidate else { return false }
    return id == candidate.id && role == candidate.role && assetName == candidate.assetName
      && accessibilityLabel == candidate.accessibilityLabel
  }
}
