// Kitchen Memory
// Copyright © 2026 the Kitchen Memory contributors.
// SPDX-License-Identifier: MIT

import Foundation
import KitchenKit
import CoreData
import Testing

@MainActor
struct RecipeSessionObservationTests {
  @Test func existingDraftRetainsEditsReferencesAndExactCookedVersionAcrossRelaunch() throws {
    let fixture = try ObservationFixture()
    defer { fixture.remove() }
    let finished = try fixture.finishEntry("Half the sugar next time.")
    let current = try fixture.reviseTitle("New maintained title")
    let drafts = fixture.drafts()
    let existing = try #require(drafts.begin(current))
    var changed = existing.session
    changed.title = "Unpublished title"
    #expect(existing.updateRecipeDetails(from: changed))
    let id = existing.id
    let entry = try #require(finished.entries.first)
    let selection = RecipeSessionObservationSelection(entries: [entry.id])

    #expect(throws: RecipeSessionObservationError.selectionUnavailable) {
      try drafts.editFromFinishedSession(
        finished.id, choosing: .init(closureID: .init(), entries: [entry.id]), using: fixture.sessions
      )
    }
    let attached = try drafts.editFromFinishedSession(finished.id, choosing: selection, using: fixture.sessions)
    #expect(attached.id == id)
    #expect(attached.session.title == "Unpublished title")
    _ = try drafts.editFromFinishedSession(finished.id, choosing: selection, using: fixture.sessions)
    let reopened = try #require(fixture.drafts().drafts.first)
    #expect(reopened.session.title == "Unpublished title")
    #expect(reopened.finishedSessionReferences.count == 1)
    #expect(reopened.finishedSessionReferences.first?.entries == [entry])
    #expect(reopened.finishedSessionReferences.first?.snapshot.title == "Cooked soup")
    #expect(try fixture.recipes.recipe(id: current.id)?.revision.title == "New maintained title")
  }

  @Test func deletedOriginalCanBeCopiedOnlyFromTheExactCookedRevisionWithoutPublishingReferences() throws {
    let fixture = try ObservationFixture()
    defer { fixture.remove() }
    let finished = try fixture.finishEntry("Try more garlic next time")
    let current = try fixture.reviseTitle("New maintained title")
    try fixture.recipes.delete(.init(kitchenID: current.recipe.kitchenID, recipeID: current.id))
    let drafts = fixture.drafts()
    let review = try drafts.reviewFinishedSession(finished.id, using: fixture.sessions)
    #expect(review.originalRecipe == .deleted)
    #expect(review.canCreateNewRecipe)
    let entry = try #require(finished.entries.first)
    let selection = RecipeSessionObservationSelection(entries: [entry.id])
    #expect(throws: RecipeSessionObservationError.originalRecipeDeleted) {
      try drafts.editFromFinishedSession(finished.id, choosing: selection, using: fixture.sessions)
    }
    let copied = try drafts.createRecipeFromFinishedSession(finished.id, choosing: selection, using: fixture.sessions)
    #expect(copied.original == nil)
    #expect(copied.session.title == "Cooked soup")
    #expect(copied.finishedSessionReferences.first?.entries == [entry])
    #expect(try fixture.recipes.recipes(in: current.recipe.kitchenID).isEmpty)

    let restoredDrafts = fixture.drafts()
    let publication = try #require(restoredDrafts.save(copied.id))
    let published = try #require(try fixture.recipes.recipe(id: publication.recipeID))
    #expect(published.id != current.id)
    #expect(published.revision.title == "Cooked soup")
    #expect(published.revision.sessionSource == review.source)
    #expect(published.revision.recipeYield?.quantity?.lowerBound == .init(numerator: 2))
    #expect(review.workingScale?.workingYield?.quantity?.lowerBound == .init(numerator: 4))
    #expect(published.revision.prepDuration?.seconds == 95)
    #expect(published.revision.summary == nil)
    #expect(published.revision.instructionSections.isEmpty)
    #expect(try fixture.sessions.session(id: finished.id) == .session(finished))
  }

  @Test func delayedPhotoStaysAReferenceUntilExplicitAdoptionAndReceivesItsOwnRecipeOwner() throws {
    let fixture = try ObservationFixture()
    defer { fixture.remove() }
    let attachment = try fixture.finishPhoto()
    let finished = attachment.projection
    let input = attachment.input
    let intention = attachment.intention
    let source = try #require(try fixture.sessionRepository.evidence(id: finished.id))
    let peerModel = try KitchenMemorySchema.makeContainer(inMemory: true)
    let peerStore = CoreDataCookingSessionRepository(modelContainer: peerModel)
    for root in source.roots { try peerStore.append(.start(root)) }
    for fact in source.facts { try peerStore.append(.activity(fact)) }
    for closure in source.closures { try peerStore.append(.finish(closure)) }
    let peer = CookingSessions(kitchenID: fixture.base.kitchenID, recipeRepository: fixture.recipes,
                               sessionRepository: peerStore)
    let drafts = fixture.drafts()
    let wanted = RecipeSessionObservationSelection(photos: [input.photo.id])
    let draft = try drafts.createRecipeFromFinishedSession(finished.id, choosing: wanted, using: peer)
    let reference = try #require(draft.finishedSessionReferences.first)
    #expect(reference.photos.first?.photo == input.photo)
    #expect(reference.photos.first?.jpeg == nil)
    #expect(draft.session.media?.isEmpty == true)
    #expect(throws: RecipeSessionObservationError.photoBytesUnavailable) {
      try drafts.incorporateSessionPhoto(input.photo.id, from: reference.id, in: draft.id, using: peer)
    }

    _ = try peer.attachPhotos([input], intention: intention)
    let incorporated = try drafts.incorporateSessionPhoto(input.photo.id, from: reference.id, in: draft.id, using: peer)
    let reopened = fixture.drafts()
    #expect(try reopened.incorporateSessionPhoto(input.photo.id, from: reference.id, in: draft.id, using: peer)
            == incorporated)
    let published = try #require(reopened.save(draft.id))
    let new = try #require(try fixture.recipes.recipe(id: published.recipeID))
    #expect(new.revision.media.map(\.id) == [incorporated])
    #expect(new.revision.media.first?.imageData == input.jpeg)

    _ = try peer.perform(.delete(.init(deletionID: .init(), sessionID: finished.id, deletedAt: Date())))
    #expect(try fixture.recipes.recipe(id: published.recipeID)?.revision.media.first?.imageData == input.jpeg)
    var publishedDraft = RecipeDraft(revision: new.revision)
    publishedDraft.media = []
    _ = try RecipeEditor(repository: fixture.recipes).revise(recipeID: new.id, from: publishedDraft)
    #expect(try peer.photoBytes(input.photo, sessionID: finished.id) == input.jpeg)
  }

  @Test func restoredDraftRejectsADifferentJPEGAndCanUseTheVerifiedSessionPhotoLater() throws {
    let fixture = try ObservationFixture()
    defer { fixture.remove() }
    let finished = try fixture.finishPhoto()
    let selection = RecipeSessionObservationSelection(photos: [finished.input.photo.id])
    let drafts = fixture.drafts()
    let draft = try drafts.editFromFinishedSession(finished.projection.id, choosing: selection, using: fixture.sessions)
    let reference = try #require(draft.finishedSessionReferences.first)
    #expect(reference.photos.first?.jpeg == finished.input.jpeg)

    let other = try SessionPhotoInput(jpeg: makeSessionPhotoJPEGFixture(red: 0))
    try #require(other.photo.digest != finished.input.photo.digest)
    let path = fixture.base.directory.appending(path: "Drafts.json")
    let document = try String(contentsOf: path, encoding: .utf8)
    let encoder = JSONEncoder()
    let retained = try #require(String(bytes: try encoder.encode(finished.input.jpeg), encoding: .utf8))
    let mismatched = try #require(String(bytes: try encoder.encode(other.jpeg), encoding: .utf8))
    try #require(document.contains(retained))
    try document.replacingOccurrences(of: retained, with: mismatched).write(to: path, atomically: true, encoding: .utf8)

    let reopened = fixture.drafts()
    let restored = try #require(reopened.drafts.first)
    let restoredPhoto = try #require(restored.finishedSessionReferences.first?.photos.first)
    #expect(restoredPhoto.photo == finished.input.photo)
    #expect(restoredPhoto.jpeg == other.jpeg)

    let store = FileRecipeEditingStore(url: path)
    try store.save(store.load())
    #expect(fixture.drafts().drafts.first?.finishedSessionReferences.first?.photos.first?.jpeg == other.jpeg)

    let (peer, _) = try fixture.observationPeer(for: finished.projection.id)
    #expect(try restoredPhoto.resolvedJPEG(in: finished.projection.id, using: peer) == nil)
    #expect(throws: RecipeSessionObservationError.photoBytesUnavailable) {
      try reopened.incorporateSessionPhoto(restoredPhoto.id, from: reference.id, in: restored.id, using: peer)
    }
    _ = try peer.attachPhotos([finished.input], intention: finished.intention)
    #expect(try restoredPhoto.resolvedJPEG(in: finished.projection.id, using: peer) == finished.input.jpeg)
    _ = try reopened.incorporateSessionPhoto(restoredPhoto.id, from: reference.id, in: restored.id, using: peer)
    #expect(restored.session.media?.first?.imageData == finished.input.jpeg)
  }

  @Test func missingCookedRevisionNeverFallsBackToTheCurrentRevisionOrSnapshot() throws {
    let fixture = try ObservationFixture()
    defer { fixture.remove() }
    let finished = try fixture.finishEntry("Observation preserved")
    let availableSession = try #require(try fixture.sessionRepository.evidence(id: finished.id))
    let peerModel = try KitchenMemorySchema.makeContainer(inMemory: true)
    let peerStore = CoreDataCookingSessionRepository(modelContainer: peerModel)
    let recipes = CoreDataRecipeRepository(modelContainer: peerModel)
    let kitchen = Kitchen(id: fixture.base.kitchenID, name: "Peer")
    try recipes.save(kitchen)
    let current = RecipeRevision(recipeID: fixture.original.id, revisionNumber: 2, title: "Only newer version")
    try recipes.save(recipe: Recipe(id: current.recipeID, kitchenID: kitchen.id, currentRevisionID: current.id),
                     revision: current)
    for root in availableSession.roots { try peerStore.append(.start(root)) }
    for fact in availableSession.facts { try peerStore.append(.activity(fact)) }
    for closure in availableSession.closures { try peerStore.append(.finish(closure)) }
    let peer = CookingSessions(kitchenID: kitchen.id, recipeRepository: recipes, sessionRepository: peerStore)
    let drafts = fixture.drafts(using: recipes)
    let review = try drafts.reviewFinishedSession(finished.id, using: peer)
    #expect(review.originalRecipe == .available)
    #expect(review.snapshot.title == "Cooked soup")
    #expect(!review.canCreateNewRecipe)
    #expect(throws: RecipeSessionObservationError.cookedRevisionUnavailable) {
      try drafts.createRecipeFromFinishedSession(finished.id, choosing: .init(), using: peer)
    }
    #expect(drafts.drafts.isEmpty)
    let edited = try drafts.editFromFinishedSession(finished.id, choosing: .init(), using: peer)
    #expect(edited.session.title == "Only newer version")
  }
  @Test func finishedObservationNeverRepairsMissingAuthorityOrCrossesKitchens() throws {
    let fixture = try ObservationFixture()
    defer { fixture.remove() }
    let finished = try fixture.finishEntry("Keep the soup thicker.")
    let (peer, recipes) = try fixture.observationPeer(for: finished.id)
    let drafts = fixture.drafts(using: recipes)
    let review = try drafts.reviewFinishedSession(finished.id, using: peer)
    #expect(review.originalRecipe == .unavailable)
    #expect(!review.canCreateNewRecipe)
    #expect(review.entries == finished.entries)
    #expect(throws: RecipeSessionObservationError.originalRecipeUnavailable) {
      try drafts.editFromFinishedSession(finished.id, choosing: .init(), using: peer)
    }
    #expect(throws: RecipeSessionObservationError.finishedSessionUnavailable) {
      try drafts.reviewFinishedSession(finished.id, using: fixture.foreignSessionReader())
    }
    _ = try peer.perform(.delete(.init(deletionID: .init(), sessionID: finished.id, deletedAt: Date())))
    #expect(throws: RecipeSessionObservationError.finishedSessionUnavailable) {
      try drafts.reviewFinishedSession(finished.id, using: peer)
    }
    #expect(drafts.drafts.isEmpty)
  }

  @Test func aFailedReferenceWriteLeavesNoDraftOrPhotoChangesAndRetryUsesTheSameReference() throws {
    let fixture = try ObservationFixture()
    defer { fixture.remove() }
    let finished = try fixture.finishPhoto()
    let (peer, _) = try fixture.observationPeer(for: finished.projection.id)
    let selection = RecipeSessionObservationSelection(photos: [finished.input.photo.id])
    let path = fixture.base.directory.appending(path: "Drafts.json")
    let drafts = fixture.drafts()
    try FileManager.default.createDirectory(at: path, withIntermediateDirectories: false)
    #expect(throws: RecipeSessionObservationError.draftUnavailable) {
      try drafts.editFromFinishedSession(finished.projection.id, choosing: selection, using: peer)
    }
    #expect(drafts.drafts.isEmpty)
    try FileManager.default.removeItem(at: path)

    let draft = try drafts.editFromFinishedSession(finished.projection.id, choosing: selection, using: peer)
    let reference = try #require(draft.finishedSessionReferences.first)
    #expect(reference.photos.first?.jpeg == nil)
    #expect(throws: RecipeSessionObservationError.draftUnavailable) {
      try drafts.incorporateSessionPhoto(finished.input.photo.id, from: reference.id, in: UUID(), using: peer)
    }
    #expect(throws: RecipeSessionObservationError.selectionUnavailable) {
      try drafts.incorporateSessionPhoto(finished.input.photo.id, from: .init(), in: draft.id, using: peer)
    }
    _ = try peer.attachPhotos([finished.input], intention: finished.intention)
    let backup = path.appendingPathExtension("backup")
    try FileManager.default.moveItem(at: path, to: backup)
    try FileManager.default.createDirectory(at: path, withIntermediateDirectories: false)
    #expect(throws: RecipeSessionObservationError.draftUnavailable) {
      try drafts.incorporateSessionPhoto(finished.input.photo.id, from: reference.id, in: draft.id, using: peer)
    }
    #expect(draft.session.media?.isEmpty == true)
    #expect(draft.finishedSessionReferences.map(\.id) == [reference.id])
    #expect(draft.finishedSessionReferences.first?.photos.first?.jpeg == nil)
    try FileManager.default.removeItem(at: path)
    try FileManager.default.moveItem(at: backup, to: path)
    let id = try drafts.incorporateSessionPhoto(finished.input.photo.id, from: reference.id, in: draft.id, using: peer)
    #expect(fixture.drafts().drafts.first?.session.media?.map(\.id) == [id])
  }

  @Test func selectingMorePhotosMergesTheClosureAndHydratesEarlierReferencesWithoutAdoptingImages() throws {
    let fixture = try ObservationFixture()
    defer { fixture.remove() }
    let extra = try SessionPhotoInput(jpeg: makeSessionPhotoJPEGFixture(), caption: "Second observation")
    let finished = try fixture.finishPhoto(additional: [extra])
    let (peer, _) = try fixture.observationPeer(for: finished.projection.id)
    let drafts = fixture.drafts()
    let first = RecipeSessionObservationSelection(photos: [finished.input.photo.id])
    let draft = try drafts.editFromFinishedSession(finished.projection.id, choosing: first, using: peer)
    #expect(draft.finishedSessionReferences.first?.photos.first?.jpeg == nil)

    _ = try peer.attachPhotos([finished.input, extra], intention: finished.intention)
    let both = RecipeSessionObservationSelection(photos: [finished.input.photo.id, extra.photo.id])
    let merged = try drafts.editFromFinishedSession(finished.projection.id, choosing: both, using: peer)
    _ = try drafts.editFromFinishedSession(finished.projection.id, choosing: both, using: peer)
    let reopened = try #require(fixture.drafts().drafts.first)
    #expect(merged.id == draft.id && reopened.id == draft.id)
    #expect(reopened.finishedSessionReferences.count == 1)
    let photos = try #require(reopened.finishedSessionReferences.first?.photos)
    #expect(photos.map(\.id) == [finished.input.photo.id, extra.photo.id])
    #expect(photos.map(\.jpeg) == [finished.input.jpeg, extra.jpeg])
    #expect(reopened.session.media?.isEmpty == true)
  }
}

@MainActor
struct ObservationFixture {
  let base: HistoryFixture
  let original: StoredRecipe
  let sessions: CookingSessions
  let sessionRepository: CoreDataCookingSessionRepository

  init() throws {
    var content = RecipeDraft(title: "Cooked soup", ingredientLines: ["4 onions"])
    content.prepDuration = RecipeDuration(seconds: 95)
    content.recipeYield = RecipeYield(quantity: .init(kind: .exact, lowerBound: .init(numerator: 2)),
                                     unitText: "bowls", originalText: "2 bowls")
    base = try HistoryFixture(draft: content)
    original = try #require(try base.recipes.recipe(id: base.recipeID))
    sessionRepository = CoreDataCookingSessionRepository(modelContainer: base.container)
    sessions = CookingSessions(kitchenID: base.kitchenID, recipeRepository: base.recipes,
                               sessionRepository: sessionRepository)
  }

  var recipes: CoreDataRecipeRepository { base.recipes }

  func drafts(using replacement: CoreDataRecipeRepository? = nil) -> RecipeDrafts {
    let library = RecipeLibrary(kitchenID: base.kitchenID, repository: replacement ?? recipes,
      samples: NoObservationSamples(),
      importer: RecipeImportService(), sampleFolderName: "Samples", sampleTagName: "Sample")
    let store = FileRecipeEditingStore(url: base.directory.appending(path: "Drafts.json"))
    return RecipeDrafts(library: library, store: store)
  }

  func remove() { base.removeFiles() }

  func observationPeer(for id: CookingSession.ID) throws -> (CookingSessions, CoreDataRecipeRepository) {
    let material = try #require(try sessionRepository.evidence(id: id))
    let model = try KitchenMemorySchema.makeContainer(inMemory: true)
    let store = CoreDataCookingSessionRepository(modelContainer: model)
    let peerRecipes = CoreDataRecipeRepository(modelContainer: model)
    try peerRecipes.save(.init(id: base.kitchenID, name: "Peer"))
    for root in material.roots { try store.append(.start(root)) }
    for fact in material.facts { try store.append(.activity(fact)) }
    for closure in material.closures { try store.append(.finish(closure)) }
    return (CookingSessions(kitchenID: base.kitchenID, recipeRepository: peerRecipes, sessionRepository: store),
            peerRecipes)
  }

  func foreignSessionReader() -> CookingSessions {
    CookingSessions(kitchenID: .init(), recipeRepository: recipes, sessionRepository: sessionRepository)
  }

  func reviseTitle(_ title: String) throws -> StoredRecipe {
    var content = RecipeDraft(revision: original.revision)
    content.title = title
    return try RecipeEditor(repository: recipes).revise(recipeID: original.id, from: content)
  }

  struct FinishedPhoto {
    let projection: CookingSessionProjection
    let input: SessionPhotoInput
    let intention: SessionFactIntention
  }

  func finishPhoto(additional: [SessionPhotoInput] = []) throws -> FinishedPhoto {
    let id = CookingSession.ID()
    let input = try SessionPhotoInput(jpeg: makeSessionPhotoJPEGFixture(), caption: "  Exact caption  ")
    let intention = SessionFactIntention(id: .init(), sessionID: id, authoredAt: Date(timeIntervalSince1970: 60))
    _ = try sessions.start(.init(sessionID: id, recipeID: original.id, recipeRevisionID: original.revision.id,
                                 startedAt: Date(timeIntervalSince1970: 50)))
    _ = try sessions.attachPhotos([input] + additional, intention: intention)
    let result = try sessions.perform(.finish(.init(closureID: .init(), sessionID: id,
      finishedAt: Date(timeIntervalSince1970: 70), hasMeaningfulDraft: false)))
    guard case let .accepted(finished) = result else { throw CookingSessionLogicError.sessionReadFailed }
    return FinishedPhoto(projection: finished, input: input, intention: intention)
  }

  func finishEntry(_ text: String) throws -> CookingSessionProjection {
    let id = CookingSession.ID()
    let started = Date(timeIntervalSince1970: 50)
    _ = try sessions.start(.init(sessionID: id, recipeID: original.id,
      recipeRevisionID: original.revision.id, startedAt: started,
      workingScale: RecipeScale(baseYield: .init(numerator: 2), workingYield: .init(numerator: 4))))
    _ = try sessions.perform(.submitEntry(.init(id: .init(), sessionID: id, authoredAt: started.addingTimeInterval(1)),
      text: text, target: nil))
    let result = try sessions.perform(.finish(.init(closureID: .init(), sessionID: id,
      finishedAt: started.addingTimeInterval(2), hasMeaningfulDraft: false)))
    guard case let .accepted(finished) = result else { throw CookingSessionLogicError.sessionReadFailed }
    return finished
  }
}

private struct NoObservationSamples: SampleRecipeProviding {
  func recipes(in kitchenID: Kitchen.ID) throws -> [StoredRecipe] { [] }
}
