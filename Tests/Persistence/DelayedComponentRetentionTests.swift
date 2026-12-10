// Kitchen Memory
// Copyright © 2026 the Kitchen Memory contributors.
// SPDX-License-Identifier: MIT

import Foundation
@testable import KitchenKit
import CoreData
import XCTest

@MainActor
final class DelayedComponentRetentionTests: XCTestCase {
  func testParentPayloadProtectsItsPinnedComponentBeforeAuthorityArrives() throws {
    let container = try KitchenMemorySchema.makeContainer(inMemory: true)
    let repository = CoreDataRecipeRepository(modelContainer: container)
    let kitchen = Kitchen(name: "Kitchen")
    try repository.save(kitchen)
    let editor = RecipeEditor(repository: repository)
    let stock = try editor.create(in: kitchen.id, from: RecipeDraft(title: "Stock", ingredientLines: ["Water"]))
    let unrelated = try editor.create(in: kitchen.id, from: RecipeDraft(title: "Dressing", ingredientLines: ["Oil"]))
    let pin = RecipeComponentLink(recipeID: stock.id, revisionID: stock.revision.id,
      quantity: .init(originalText: "One portion of stock"), chosenRatio: .init(numerator: 1))
    let seasoning = IngredientSection(ingredients: [RecipeIngredient(originalText: "Salt")])
    let parentDraft = RecipeDraft(title: "Soup", ingredientSections: [seasoning], components: [pin])
    let parent = try editor.prepareSave(in: kitchen.id, from: parentDraft, original: nil, observedSelectionIDs: [])
    let deletedAt = Date(timeIntervalSince1970: 1_700_000_000)
    let deletion = RecipeDeleteCommand(kitchenID: kitchen.id, recipeID: stock.id, deletedAt: deletedAt)
    try repository.delete(deletion)
    try repository.delete(.init(kitchenID: kitchen.id, recipeID: unrelated.id, deletedAt: deletedAt))

    let incoming = container.newSiblingContext()
    try RecipePayloadStore(context: incoming).replace(parent.revision)
    try incoming.save()
    XCTAssertNil(try repository.recipeAuthority(id: parent.recipe.id))
    XCTAssertTrue(try repository.currentComponentDependents(of: stock.id, in: kitchen.id).isEmpty)

    let later = deletedAt.addingTimeInterval(31 * 86_400)
    let maintenance = try repository.maintainDeletedRecipes(in: kitchen.id, at: later)
    XCTAssertEqual(maintenance.prunedRecipeIDs, [unrelated.id])
    XCTAssertEqual(try repository.revisions(for: stock.id), [stock.revision])

    try repository.save(parent)
    XCTAssertEqual(try repository.recipe(id: parent.recipe.id)?.revision.id, parent.revision.id)
    try repository.restore(.init(kitchenID: kitchen.id, recipeID: stock.id, observedDeletionIDs: [deletion.id]))
    XCTAssertEqual(try repository.recipe(id: stock.id)?.revision, stock.revision)
    let resolved = RecipeComponentResolver(kitchenID: kitchen.id, repository: repository).resolve(parent.revision)
    XCTAssertEqual(resolved.occurrences.map(\.revision), [stock.revision])
    XCTAssertTrue(resolved.issues.isEmpty)
  }

  func testUnreadableOrphanProtectsPruningUntilAForeignOwnerIsKnown() throws {
    let container = try KitchenMemorySchema.makeContainer(inMemory: true)
    let repository = CoreDataRecipeRepository(modelContainer: container)
    let kitchen = Kitchen(name: "Kitchen")
    let foreign = Kitchen(name: "Other Kitchen")
    try repository.save(kitchen)
    try repository.save(foreign)
    let stock = try RecipeEditor(repository: repository).create(in: kitchen.id, from: RecipeDraft(title: "Stock"))
    let deletedAt = Date(timeIntervalSince1970: 1_700_000_000)
    try repository.delete(.init(kitchenID: kitchen.id, recipeID: stock.id, deletedAt: deletedAt))
    let later = deletedAt.addingTimeInterval(31 * 86_400)

    let incoming = container.newSiblingContext()
    let parent = RecipeRevision(recipeID: .init(), revisionNumber: 1, title: "Soup")
    try RecipePayloadStore(context: incoming).replace(parent)
    try incoming.save()
    let revisionID = parent.id.rawValue
    let record = try XCTUnwrap(incoming.fetch(RecipeRevisionRecord.request(
      predicate: NSPredicate(format: "id == %@", revisionID as NSUUID))).first)
    record.componentsData = Data("Unreadable component payload".utf8)
    try incoming.save()

    let held = try repository.maintainDeletedRecipes(in: kitchen.id, at: later)
    XCTAssertTrue(held.prunedRecipeIDs.isEmpty)
    XCTAssertEqual(try repository.revisions(for: stock.id), [stock.revision])

    incoming.insert(RecipeRecord(id: parent.recipeID.rawValue, kitchenID: foreign.id.rawValue,
                                 currentRevisionID: revisionID))
    try incoming.save()

    let pruned = try repository.maintainDeletedRecipes(in: kitchen.id, at: later)
    XCTAssertEqual(pruned.prunedRecipeIDs, [stock.id])
    XCTAssertEqual(try repository.recipeAuthority(id: stock.id), .pruned)
  }
}
