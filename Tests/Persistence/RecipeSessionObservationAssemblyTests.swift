// Kitchen Memory
// Copyright © 2026 the Kitchen Memory contributors.
// SPDX-License-Identifier: MIT

import Foundation
import KitchenKit
import CoreData
import Testing

@MainActor
struct RecipeSessionObservationAssemblyTests {
  @Test func observationRetainsEachConvergentSelectionHeadWhenOpeningTheOriginal() throws {
    let fixture = try ObservationFixture()
    defer { fixture.remove() }
    let finished = try fixture.finishEntry("Keep the garlic amount.")
    let recipe = fixture.original.id
    let revision = fixture.original.revision.id
    let observed = try fixture.recipes.selectionHeads(for: recipe)
    let first = RecipeSelectionCommand(kitchenID: fixture.base.kitchenID, recipeID: recipe,
      selectedRevisionID: revision, observedSelectionIDs: observed)
    let second = RecipeSelectionCommand(kitchenID: fixture.base.kitchenID, recipeID: recipe,
      selectedRevisionID: revision, observedSelectionIDs: observed)
    try fixture.recipes.select(first)
    try fixture.recipes.select(second)

    let drafts = fixture.drafts()
    let wanted = RecipeSessionObservationSelection(entries: Set(finished.entries.map(\.id)))
    let draft = try drafts.editFromFinishedSession(finished.id, choosing: wanted, using: fixture.sessions)
    let reopened = try #require(fixture.drafts().drafts.first)
    #expect(draft.id == reopened.id)
    let ordered = [first.id, second.id].sorted { $0.rawValue.uuidString < $1.rawValue.uuidString }
    #expect(reopened.observedSelectionIDs == ordered)
    #expect(reopened.original?.revision.id == revision)
    #expect(reopened.finishedSessionReferences.first?.entries == finished.entries)
  }

  @Test func explicitAdoptionAddsGalleryContentWithAbsentMediaAndDoesNotReuseTheHero() throws {
    let fixture = try ObservationFixture()
    defer { fixture.remove() }
    let result = try fixture.finishPhoto()
    let selection = RecipeSessionObservationSelection(photos: [result.input.photo.id])
    let drafts = fixture.drafts()
    let draft = try drafts.editFromFinishedSession(result.projection.id, choosing: selection, using: fixture.sessions)
    let reference = try #require(draft.finishedSessionReferences.first)
    let hero = RecipeMedia(role: .hero, imageData: result.input.jpeg)
    var details = draft.session
    details.media = [hero]
    #expect(draft.updateRecipeDetails(from: details))
    let gallery = try drafts.incorporateSessionPhoto(result.input.photo.id, from: reference.id, in: draft.id,
                                                    using: fixture.sessions)
    #expect(gallery != hero.id)
    #expect(draft.session.media?.map(\.role) == [.hero, .gallery])

    var cleared = draft.session
    cleared.media = nil
    #expect(draft.updateRecipeDetails(from: cleared))
    #expect(draft.session.media == nil)
    let adopted = try drafts.incorporateSessionPhoto(result.input.photo.id, from: reference.id, in: draft.id,
                                                     using: fixture.sessions)
    #expect(adopted != gallery)
    let reopened = try #require(fixture.drafts().drafts.first)
    #expect(reopened.session.media?.map(\.id) == [adopted])
    #expect(reopened.session.media?.first?.imageData == result.input.jpeg)
  }

}
