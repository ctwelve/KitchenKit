// Kitchen Memory
// Copyright © 2026 the Kitchen Memory contributors.
// SPDX-License-Identifier: MIT

import Foundation
import KitchenKit
import Testing

@MainActor
struct RecipeSessionCopyMediaTests {
  @Test func aNewRecipeFromAFinishedCookReownsTheMaintainedImageWithoutChangingItsBytes() throws {
    let container = try KitchenMemorySchema.makeContainer(inMemory: true)
    let recipes = CoreDataRecipeRepository(modelContainer: container)
    let kitchen = Kitchen(name: "Kitchen")
    try recipes.save(kitchen)
    let library = RecipeLibrary(kitchenID: kitchen.id, repository: recipes, samples: EmptyCopySamples(),
      importer: RecipeImportService(), sampleFolderName: "Samples", sampleTagName: "Samples")
    let originalMedia = try RecipeMedia(role: .hero, imageData: makeSessionPhotoJPEGFixture(),
                                        accessibilityLabel: "Soup from above")
    var authored = RecipeDraft(title: "Soup", ingredientLines: ["Water"])
    authored.media = [originalMedia]
    let original = try library.create(from: authored)
    let sessions = CookingSessions(kitchenID: kitchen.id, recipeRepository: recipes,
      sessionRepository: CoreDataCookingSessionRepository(modelContainer: container))
    let sessionID = CookingSession.ID()
    let started = Date(timeIntervalSince1970: 50)
    _ = try sessions.start(.init(sessionID: sessionID, recipeID: original.id, recipeRevisionID: original.revision.id,
                                 startedAt: started))
    _ = try sessions.perform(.finish(.init(closureID: .init(), sessionID: sessionID,
      finishedAt: started.addingTimeInterval(10), hasMeaningfulDraft: false)))

    let drafts = RecipeDrafts(library: library, store: VolatileRecipeEditingStore())
    let draft = try drafts.createRecipeFromFinishedSession(sessionID, choosing: .init(), using: sessions)
    let copiedMedia = try #require(draft.session.media?.first)
    #expect(copiedMedia.id != originalMedia.id)
    #expect(copiedMedia.role == originalMedia.role)
    #expect(copiedMedia.accessibilityLabel == originalMedia.accessibilityLabel)
    #expect(copiedMedia.imageData == originalMedia.imageData)

    let publication = try #require(drafts.save(draft.id))
    let saved = try #require(try recipes.recipe(id: publication.recipeID))
    #expect(saved.revision.media == [copiedMedia])
    #expect(try recipes.recipe(id: original.id)?.revision.media == [originalMedia])
  }
}

@MainActor
private struct EmptyCopySamples: SampleRecipeProviding {
  func recipes(in kitchenID: Kitchen.ID) throws -> [StoredRecipe] { [] }
}
