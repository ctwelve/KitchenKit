// Kitchen Memory
// Copyright © 2026 the Kitchen Memory contributors.
// SPDX-License-Identifier: MIT

import Foundation
import KitchenKit
import UndoKit
import XCTest

@MainActor
final class RecipeDraftHistoryTests: XCTestCase {
  func testRemovingTheLastIngredientPreservesAuthoredWhitespaceAroundIt() async throws {
    let fixture = try HistoryFixture(draft: RecipeDraft(title: "Soup", ingredientLines: ["salt"]))
    defer { fixture.removeFiles() }
    let drafts = RecipeDrafts(library: fixture.makeDraftLibrary(), store: fixture.draftStore)
    let draft = try XCTUnwrap(drafts.begin(try fixture.recipes.recipe(id: fixture.recipeID)))
    let input = draft.beginIngredientTextEditing()
    XCTAssertTrue(input.replaceCharacters(in: NSRange(location: 4, length: 0), with: "\n  \n\t", source: "salt"))
    input.completeLines()
    input.end()
    let row = try XCTUnwrap(draft.session.ingredientSections.first?.ingredients.first)
    let history = try await fixture.openDraftHistory(drafts)
    assertOrganizationHistoryAccepted(try await history.editDraft(draft.id, command: .removeIngredient(row.id)))
    XCTAssertEqual(draft.session.ingredientText?.text, "  \n\t")
    assertOrganizationHistoryAccepted(await history.undo())
    XCTAssertEqual(draft.session.ingredientText?.text, "salt\n  \n\t")
    await history.close()
  }

  func testDraftRecoveryKeepsLastHundredActionsWhenOldestGroupExpires() async throws {
    let fixture = try HistoryFixture()
    defer { fixture.removeFiles() }
    let drafts = RecipeDrafts(library: fixture.makeDraftLibrary(), store: fixture.draftStore)
    let draft = try XCTUnwrap(drafts.begin(try fixture.recipes.recipe(id: fixture.recipeID)))
    let history = try await fixture.openDraftHistory(drafts)
    assertOrganizationHistoryAccepted(try await history.editDraft(draft.id, command: .setYieldScaling(true)))
    for _ in 0..<100 {
      assertOrganizationHistoryAccepted(try await history.editDraft(draft.id,
        command: .changeYieldQuantity(.adjust(bound: .lower, by: 1))))
    }
    await history.close()
    let restored = RecipeDrafts(library: fixture.makeDraftLibrary(), store: fixture.draftStore)
    let reopened = try await fixture.openDraftHistory(restored)
    for _ in 0..<100 { assertOrganizationHistoryAccepted(await reopened.undo()) }
    XCTAssertEqual(restored.drafts.first?.session.recipeYield?.quantity?.lowerBound?.numerator, 1)
    XCTAssertFalse(try XCTUnwrap(reopened.session).status.canUndo)
    assertOrganizationHistoryAccepted(await reopened.redo())
    XCTAssertEqual(restored.drafts.first?.session.recipeYield?.quantity?.lowerBound?.numerator, 2)
    await reopened.close()
  }

  func testRemoveTwoRowsRestoresOriginalIdentityAndLeavesOtherDraftWorkAlone() async throws {
    let fixture = try HistoryFixture(draft: RecipeDraft(title: "Soup", ingredientLines: ["salt", "oil"]))
    defer { fixture.removeFiles() }
    let library = fixture.makeDraftLibrary()
    let drafts = RecipeDrafts(library: library, store: fixture.draftStore)
    let draft = try XCTUnwrap(drafts.begin(try fixture.recipes.recipe(id: fixture.recipeID)))
    let section = try XCTUnwrap(draft.session.ingredientSections.first)
    let first = section.ingredients[0], second = section.ingredients[1]
    let history = RecipeOrganizationHistory(repository: fixture.repository, drafts: drafts)
    try await history.open(scope: fixture.scope, historyURL: fixture.historyURL)
    assertOrganizationHistoryAccepted(try await history.editDraft(draft.id, command: .removeIngredient(first.id)))
    assertOrganizationHistoryAccepted(try await history.editDraft(draft.id, command: .removeIngredient(second.id)))
    XCTAssertEqual(draft.session.ingredientSections.first?.ingredients, [])
    draft.renameIngredientSection(section.id, to: "Seasoning")
    assertOrganizationHistoryAccepted(await history.undo())
    XCTAssertEqual(draft.session.ingredientSections.first?.ingredients, [second])
    assertOrganizationHistoryAccepted(await history.undo())
    XCTAssertEqual(draft.session.ingredientSections.first?.ingredients, [first, second])
    XCTAssertEqual(draft.session.ingredientSections.first?.title, "Seasoning")
    assertOrganizationHistoryAccepted(await history.redo())
    XCTAssertEqual(draft.session.ingredientSections.first?.ingredients, [second])
    await history.close()
  }

  func testFailedDraftWritesKeepVisibleUndoAndRelaunchUsesOnlySavedDirection() async throws {
    let fixture = try HistoryFixture(draft: RecipeDraft(title: "Soup", ingredientLines: ["salt"]))
    defer { fixture.removeFiles() }
    let store = GatedDraftHistoryStore(base: fixture.draftStore)
    let library = fixture.makeDraftLibrary()
    let drafts = RecipeDrafts(library: library, store: store)
    let draft = try XCTUnwrap(drafts.begin(try fixture.recipes.recipe(id: fixture.recipeID)))
    let row = try XCTUnwrap(draft.session.ingredientSections.first?.ingredients.first)
    let history = try await fixture.openDraftHistory(drafts)
    store.rejectWrites = true
    assertOrganizationHistoryAccepted(try await history.editDraft(draft.id, command: .removeIngredient(row.id)))
    XCTAssertEqual(draft.session.ingredientSections.first?.ingredients, [])
    XCTAssertTrue(drafts.storageFailed)
    assertOrganizationHistoryAccepted(await history.undo())
    XCTAssertEqual(draft.session.ingredientSections.first?.ingredients, [row])
    XCTAssertTrue(drafts.storageFailed)
    store.rejectWrites = false
    drafts.retryStorage()
    XCTAssertFalse(drafts.storageFailed)
    await history.close()

    let restored = RecipeDrafts(library: library, store: fixture.draftStore)
    let presented = try await fixture.openDraftHistory(restored)
    assertOrganizationHistoryAccepted(await presented.redo())
    XCTAssertEqual(restored.drafts.first?.session.ingredientSections.first?.ingredients, [])
    await presented.close()
  }

  func testReopenDoesNotRedoAnUnpersistedReversal() async throws {
    let fixture = try HistoryFixture(draft: RecipeDraft(title: "Soup", ingredientLines: ["salt"]))
    defer { fixture.removeFiles() }
    let store = GatedDraftHistoryStore(base: fixture.draftStore)
    let drafts = RecipeDrafts(library: fixture.makeDraftLibrary(), store: store)
    let draft = try XCTUnwrap(drafts.begin(try fixture.recipes.recipe(id: fixture.recipeID)))
    let row = try XCTUnwrap(draft.session.ingredientSections.first?.ingredients.first)
    let history = try await fixture.openDraftHistory(drafts)
    assertOrganizationHistoryAccepted(try await history.editDraft(draft.id, command: .removeIngredient(row.id)))
    store.rejectWrites = true
    assertOrganizationHistoryAccepted(await history.undo())
    XCTAssertEqual(draft.session.ingredientSections.first?.ingredients, [row])
    await history.close()

    let reopened = RecipeDrafts(library: fixture.makeDraftLibrary(), store: fixture.draftStore)
    let presented = try await fixture.openDraftHistory(reopened)
    XCTAssertTrue(presented.withheldActions().redo)
    let redo = await presented.redo()
    XCTAssertEqual(redo, .rejected)
    XCTAssertEqual(reopened.drafts.first?.session.ingredientSections.first?.ingredients, [])
    await presented.close()
  }

  func testDraftAndSavedRecipeCommandsUseOneOrderAndReopenWithTheirOwnEvidence() async throws {
    let fixture = try HistoryFixture(draft: RecipeDraft(title: "Soup", ingredientLines: ["salt"]))
    defer { fixture.removeFiles() }
    let drafts = RecipeDrafts(library: fixture.makeDraftLibrary(), store: fixture.draftStore)
    let draft = try XCTUnwrap(drafts.begin(try fixture.recipes.recipe(id: fixture.recipeID)))
    let row = try XCTUnwrap(draft.session.ingredientSections.first?.ingredients.first)
    let history = try await fixture.openDraftHistory(drafts)
    assertOrganizationHistoryAccepted(try await history.editDraft(draft.id, command: .removeIngredient(row.id)))
    assertOrganizationHistoryAccepted(try await history.move([fixture.recipeID], to: fixture.first))
    await history.close()

    let reopened = RecipeDrafts(library: fixture.makeDraftLibrary(), store: fixture.draftStore)
    let presented = try await fixture.openDraftHistory(reopened)
    assertOrganizationHistoryAccepted(await presented.undo())
    XCTAssertNil(try fixture.placement())
    XCTAssertEqual(reopened.drafts.first?.session.ingredientSections.first?.ingredients, [])
    assertOrganizationHistoryAccepted(await presented.undo())
    XCTAssertEqual(reopened.drafts.first?.session.ingredientSections.first?.ingredients, [row])
    await presented.close()
  }

}

extension HistoryFixture {
  var draftStore: FileRecipeEditingStore {
    FileRecipeEditingStore(url: directory.appendingPathComponent("Drafts.json"))
  }

  func openDraftHistory(_ drafts: RecipeDrafts) async throws -> RecipeOrganizationHistory {
    let history = RecipeOrganizationHistory(repository: repository, drafts: drafts)
    try await history.open(scope: scope, historyURL: historyURL)
    return history
  }

  func makeDraftLibrary() -> RecipeLibrary {
    RecipeLibrary(kitchenID: kitchenID, repository: recipes, samples: DraftHistorySamples(),
      importer: RecipeImportService(), sampleFolderName: "Sample Pack", sampleTagName: "samples")
  }
}

@MainActor
private struct DraftHistorySamples: SampleRecipeProviding {
  func recipes(in kitchenID: Kitchen.ID) throws -> [StoredRecipe] { [] }
}

@MainActor
private final class GatedDraftHistoryStore: RecipeEditingStoring {
  let base: FileRecipeEditingStore
  var rejectWrites = false

  init(base: FileRecipeEditingStore) { self.base = base }
  func load() throws -> [RecipeEditingRecord] { try base.load() }
  func save(_ drafts: [RecipeEditingRecord]) throws {
    if rejectWrites { throw CocoaError(.fileWriteNoPermission) }
    try base.save(drafts)
  }
}
