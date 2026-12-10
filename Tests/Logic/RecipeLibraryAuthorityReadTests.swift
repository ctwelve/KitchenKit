// Kitchen Memory
// Copyright © 2026 the Kitchen Memory contributors.
// SPDX-License-Identifier: MIT

import CoreData
import Foundation
@testable import KitchenKit
import XCTest

@MainActor
final class RecipeLibraryAuthorityReadTests: XCTestCase {
  func testAcceptedContentRemainsAvailableWithoutWebAcquisition() async throws {
    let fixture = try Fixture()
    let accepted = try fixture.library.create(from: RecipeDraft(title: "Toast"))
    let offline = RecipeLibrary(kitchenID: fixture.kitchen.id, repository: fixture.writer,
      samples: UnavailableLibrarySamples(), sampleFolderName: "Samples", sampleTagName: "samples")
    let url = try XCTUnwrap(URL(string: "https://example.invalid/recipe"))
    do {
      _ = try await offline.importRecipe(from: url)
      XCTFail("A client without a URL importer must not attempt retrieval.")
    } catch let error as CocoaError {
      XCTAssertEqual(error.code, .featureUnsupported)
    }
    XCTAssertEqual(try offline.load().recipes, [accepted])
  }

  func testExportRequiresTheExactVisibleSelectionInThisKitchen() throws {
    let fixture = try Fixture()
    let initial = try fixture.library.create(from: RecipeDraft(title: "Crème brûlée"))
    let owner = KitchenOwner.ID(rawValue: "admitted-owner")
    func export(_ recipe: StoredRecipe) throws -> RecipeRevision {
      try fixture.library.recipeForExport(id: recipe.id, revisionID: recipe.revision.id, ownerID: owner)
    }
    XCTAssertThrowsError(try export(initial), "No owner has been recorded yet.")
    try fixture.writer.save(Kitchen(id: fixture.kitchen.id, ownerID: owner, name: "Home"))
    let otherKitchen = Kitchen(ownerID: owner, name: "Cabin")
    try fixture.writer.save(otherKitchen)
    let other = RecipeLibrary(kitchenID: otherKitchen.id, repository: fixture.writer,
      samples: UnavailableLibrarySamples(), sampleFolderName: "Samples", sampleTagName: "samples")
    XCTAssertThrowsError(try other.recipeForExport(id: initial.id, revisionID: initial.revision.id, ownerID: owner))
    XCTAssertEqual(try export(initial), initial.revision)
    let updated = try fixture.editor.revise(recipeID: initial.id, from: RecipeDraft(title: "Flan"))
    XCTAssertThrowsError(try export(initial))
    try fixture.library.delete(fixture.library.prepareDeletion(of: updated.id))
    XCTAssertThrowsError(try export(updated))
  }

  func testExportRechecksDurableOwnershipAfterASiblingWrite() throws {
    let fixture = try Fixture()
    let recipe = try fixture.library.create(from: RecipeDraft(title: "Toast"))
    let first = KitchenOwner.ID(rawValue: "first")
    let second = KitchenOwner.ID(rawValue: "second")
    func export() throws -> RecipeRevision {
      try fixture.library.recipeForExport(id: recipe.id, revisionID: recipe.revision.id, ownerID: first)
    }
    try fixture.writer.save(Kitchen(id: fixture.kitchen.id, ownerID: first, name: "Home"))
    XCTAssertEqual(try export(), recipe.revision)
    try fixture.writer.save(Kitchen(id: fixture.kitchen.id, ownerID: second, name: "Home"))
    XCTAssertThrowsError(try export())
  }

  func testSaveDeleteAndRestoreRefreshAnExistingLibraryAfterSiblingWrites() throws {
    let fixture = try Fixture()
    let first = try fixture.editor.create(in: fixture.kitchen.id, from: RecipeDraft(title: "Zucchini"))
    let second = try fixture.editor.create(in: fixture.kitchen.id, from: RecipeDraft(title: "Apple"))
    let initial = try fixture.assertEquivalentLoad()
    XCTAssertEqual(initial.recipes, [second, first])
    XCTAssertEqual(initial.samplePresence, .unavailable)

    let deletion = fixture.library.prepareDeletion(of: second.id)
    try fixture.writer.delete(deletion)
    let deleted = try fixture.assertEquivalentLoad()
    XCTAssertEqual(deleted.recipes, [first])
    XCTAssertEqual(deleted.deletedRecipes.map(\.id), [second.id])
    XCTAssertEqual(deleted.deletedRecipes.first?.observedDeletionIDs, [deletion.id])

    let item = try XCTUnwrap(deleted.deletedRecipes.first)
    try fixture.writer.restore(fixture.library.prepareRestoration(of: item))
    let revised = try fixture.editor.revise(recipeID: first.id, from: RecipeDraft(title: "Aardvark"))
    let restored = try fixture.assertEquivalentLoad()
    XCTAssertEqual(restored.recipes, [revised, second])
    XCTAssertTrue(restored.deletedRecipes.isEmpty)
  }

  func testCompetingSelectionsAndIncompleteDeliveryKeepSeparateResults() throws {
    let fixture = try Fixture()
    let first = try fixture.library.prepareSave(from: RecipeDraft(title: "Soup"), original: nil,
                                               observedSelectionIDs: [])
    try fixture.writer.save(first)
    let original = StoredRecipe(recipe: first.recipe, revision: first.revision)
    let left = try fixture.library.prepareSave(from: RecipeDraft(title: "Tomato soup"), original: original,
                                              observedSelectionIDs: [first.selection.id])
    let right = try fixture.library.prepareSave(from: RecipeDraft(title: "Carrot soup"), original: original,
                                               observedSelectionIDs: [first.selection.id])
    try fixture.writer.save(left)
    try fixture.writer.save(right)
    let partialID = Recipe.ID()
    let replica = fixture.container.newSiblingContext()
    replica.insert(RecipeSelectionRecord(
      id: UUID(), kitchenID: fixture.kitchen.id.rawValue, recipeID: partialID.rawValue,
      selectedRevisionID: UUID(), selectedAt: Date(), frontierFormatVersion: 1,
      observedSelectionIDsData: Data()
    ))
    try replica.save()

    let contents = try fixture.assertEquivalentLoad()
    XCTAssertTrue(contents.recipes.isEmpty)
    XCTAssertEqual(contents.reconciliations.first?.revisions.map(\.id),
                   [left.revision.id, right.revision.id].sorted { $0.rawValue.uuidString < $1.rawValue.uuidString })
    XCTAssertEqual(contents.recoveryRecipes.map(\.id), [partialID])
    XCTAssertEqual(contents.recoveryRecipes.first?.authority, .unavailable(.noSaveEvidence))
  }

  func testLatePrunedPayloadRequiresRecoveryAndCannotReturnToDeletedItems() throws {
    let fixture = try Fixture()
    let recipe = try fixture.editor.create(in: fixture.kitchen.id, from: RecipeDraft(title: "Stew"))
    let now = Date(timeIntervalSince1970: 1_700_000_000)
    try fixture.writer.delete(RecipeDeleteCommand(
      kitchenID: fixture.kitchen.id, recipeID: recipe.id, deletedAt: now.addingTimeInterval(-31 * 86_400)
    ))
    XCTAssertEqual(try fixture.writer.maintainDeletedRecipes(in: fixture.kitchen.id, at: now).prunedRecipeIDs,
                   [recipe.id])
    let pruned = try fixture.assertEquivalentLoad()
    XCTAssertTrue(pruned.deletedRecipes.isEmpty)
    XCTAssertTrue(pruned.recoveryRecipes.isEmpty)

    let replica = fixture.container.newSiblingContext()
    replica.insert(RecipeMediaRecord(id: UUID(), revisionID: recipe.revision.id.rawValue, sortIndex: 0,
                                     role: "hero", assetName: "late", accessibilityLabel: nil))
    try replica.save()
    let late = try fixture.assertEquivalentLoad()
    XCTAssertTrue(late.deletedRecipes.isEmpty)
    XCTAssertTrue(late.recipes.isEmpty)
    XCTAssertEqual(late.recoveryRecipes.map(\.authority), [.recovery(.lateEvidenceAfterPrune)])
  }

  func testCrossRecipeIdentityAndForeignAncestryKeepRecoveryOrdering() throws {
    let fixture = try Fixture()
    let first = try fixture.library.prepareSave(from: RecipeDraft(title: "Soup"), original: nil,
                                               observedSelectionIDs: [])
    let second = try fixture.library.prepareSave(from: RecipeDraft(title: "Pie"), original: nil,
                                                observedSelectionIDs: [])
    try fixture.writer.save(first)
    try fixture.writer.save(second)
    let foreignKitchen = Kitchen(name: "Cabin")
    try fixture.writer.save(foreignKitchen)
    let foreign = try fixture.editor.create(in: foreignKitchen.id, from: RecipeDraft(title: "Bread"))
    let replica = fixture.container.newSiblingContext()
    let record = try XCTUnwrap(try replica.fetch(RecipeSaveRecord.request())
      .first { $0.id == second.id.rawValue })
    record.parentRevisionIDsData = RecipeIdentifierSetCodec.encode([foreign.revision.id.rawValue]).data
    replica.insert(RecipeSelectionRecord(
      id: first.selection.id.rawValue, kitchenID: foreignKitchen.id.rawValue, recipeID: foreign.id.rawValue,
      selectedRevisionID: foreign.revision.id.rawValue, selectedAt: Date(), frontierFormatVersion: 1,
      observedSelectionIDsData: Data()
    ))
    try replica.save()

    let contents = try fixture.assertEquivalentLoad()
    XCTAssertTrue(contents.recipes.isEmpty)
    XCTAssertEqual(contents.recoveryRecipes.map(\.id),
                   [first.recipe.id, second.recipe.id].sorted { $0.rawValue.uuidString < $1.rawValue.uuidString })
    XCTAssertEqual(contents.recoveryRecipes.first { $0.id == first.recipe.id }?.authority,
                   .recovery(.commandCollision(first.selection.id.rawValue)))
    XCTAssertEqual(contents.recoveryRecipes.first { $0.id == second.recipe.id }?.authority,
                   .recovery(.crossOwnership))
  }

  func testLegacyDeletionCanWithholdARecipeWithoutAnAuthorityProjection() throws {
    let fixture = try Fixture()
    let id = Recipe.ID()
    let replica = fixture.container.newSiblingContext()
    replica.insert(RecipeRecord(id: id.rawValue, kitchenID: fixture.kitchen.id.rawValue, currentRevisionID: UUID()))
    replica.insert(RecipeDeletionRecord(
      id: UUID(), recipeID: id.rawValue, kitchenID: fixture.kitchen.id.rawValue, deletedAt: Date()
    ))
    try replica.save()

    let contents = try fixture.assertEquivalentLoad()
    XCTAssertTrue(contents.recipes.isEmpty)
    XCTAssertTrue(contents.reconciliations.isEmpty)
    XCTAssertTrue(contents.deletedRecipes.isEmpty)
    XCTAssertTrue(contents.recoveryRecipes.isEmpty)
  }

  @MainActor
  private struct Fixture {
    let kitchen = Kitchen(name: "Home")
    let container: NSPersistentContainer
    let writer: CoreDataRecipeRepository
    let library: RecipeLibrary

    var editor: RecipeEditor { RecipeEditor(repository: writer) }

    init() throws {
      container = try KitchenMemorySchema.makeContainer(inMemory: true)
      writer = CoreDataRecipeRepository(modelContainer: container)
      try writer.save(kitchen)
      library = RecipeLibrary(
        kitchenID: kitchen.id, repository: CoreDataRecipeRepository(modelContainer: container),
        samples: UnavailableLibrarySamples(),
        importer: StubRecipeImporter(), sampleFolderName: "Samples", sampleTagName: "samples"
      )
    }

    @discardableResult
    func assertEquivalentLoad(file: StaticString = #filePath, line: UInt = #line) throws -> RecipeLibraryContents {
      let contents = try library.load()
      let reader = CoreDataRecipeRepository(modelContainer: container)
      let independentlyRead = RecipeLibraryContents(
        recipes: try reader.recipes(in: kitchen.id), samplePresence: .unavailable,
        reconciliations: try reader.reconciliations(in: kitchen.id),
        deletedRecipes: try reader.deletedRecipes(in: kitchen.id),
        recoveryRecipes: try reader.recoveryRecipes(in: kitchen.id)
      )
      XCTAssertEqual(contents, independentlyRead, file: file, line: line)
      return contents
    }
  }
}

private struct UnavailableLibrarySamples: SampleRecipeProviding {
  func recipes(in kitchenID: Kitchen.ID) throws -> [StoredRecipe] { throw CocoaError(.fileReadNoSuchFile) }
}

private struct StubRecipeImporter: RecipeImportServing {
  func importRecipe(from url: URL) async throws -> [RecipeImportOption] { [] }
}
