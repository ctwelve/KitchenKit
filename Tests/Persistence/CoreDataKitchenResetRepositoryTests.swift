// Kitchen Memory
// Copyright © 2026 the Kitchen Memory contributors.
// SPDX-License-Identifier: MIT

@testable import KitchenKit
import Foundation
import CoreData
import XCTest

@MainActor
final class CoreDataKitchenResetRepositoryTests: XCTestCase {
  func testResetAtomicallyLeavesOnlySamplesAndPreservesAnotherKitchen() throws {
    let container = try KitchenMemorySchema.makeContainer(inMemory: true)
    let recipes = CoreDataRecipeRepository(modelContainer: container)
    let target = Kitchen(name: "Home")
    let other = Kitchen(name: "Cabin")
    try recipes.save(target)
    try recipes.save(other)
    let userRecipe = storedRecipe(kitchenID: target.id, title: "User", withChildren: true)
    let otherRecipe = storedRecipe(kitchenID: other.id, title: "Other")
    let sample = storedRecipe(kitchenID: target.id, title: "Sample")
    try recipes.save(recipe: userRecipe.recipe, revision: userRecipe.revision)
    try recipes.save(recipe: otherRecipe.recipe, revision: otherRecipe.revision)
    let context = container.newSiblingContext()
    insertSessionFamilies(kitchenID: target.id.rawValue, marker: 1, context: context)
    insertSessionFamilies(kitchenID: other.id.rawValue, marker: 2, context: context)
    insertRecipeDispositionResidue(userRecipe, kitchenID: target.id, context: context)
    try context.save()

    try CoreDataKitchenResetRepository(modelContainer: container)
      .reset(kitchenID: target.id, to: [sample])

    let reloadedRecipes = CoreDataRecipeRepository(modelContainer: container)
    XCTAssertEqual(try reloadedRecipes.recipes(in: target.id), [sample])
    XCTAssertEqual(try reloadedRecipes.recipes(in: other.id), [otherRecipe])
    let verification = container.newSiblingContext()
    assertSessionCounts(verification, kitchenID: target.id.rawValue, expected: 0)
    assertSessionCounts(verification, kitchenID: other.id.rawValue, expected: 1)
    assertAuthorityRemoved(userRecipe, from: verification)
    assertRevisionGraphRemoved(userRecipe.revision, from: verification)
    XCTAssertEqual(try verification.fetch(RecipeSaveRecord.request())
      .filter { $0.kitchenID == target.id.rawValue }.map(\.recipeID), [sample.id.rawValue])
  }

  func testFailedResetLeavesRecipeAndSessionGraphsUntouchedAcrossRelaunch() throws {
    try withStore { storeURL in
      let writable = try KitchenMemorySchema.makeContainer(storeURL: storeURL)
      let recipes = CoreDataRecipeRepository(modelContainer: writable)
      let kitchen = Kitchen(name: "Home")
      let original = storedRecipe(kitchenID: kitchen.id, title: "Original")
      let sample = storedRecipe(kitchenID: kitchen.id, title: "Sample")
      try recipes.save(kitchen)
      try recipes.save(recipe: original.recipe, revision: original.revision)
      let context = writable.newSiblingContext()
      insertSessionFamilies(kitchenID: kitchen.id.rawValue, marker: 1, context: context)
      try context.save()

      let readOnly = try DurableFixtureStore.readOnlyContainer(at: storeURL)
      XCTAssertThrowsError(
        try CoreDataKitchenResetRepository(modelContainer: readOnly)
          .reset(kitchenID: kitchen.id, to: [sample])
      )

      let reopened = try KitchenMemorySchema.makeContainer(storeURL: storeURL)
      XCTAssertEqual(
        try CoreDataRecipeRepository(modelContainer: reopened).recipes(in: kitchen.id),
        [original]
      )
      assertSessionCounts(reopened.newSiblingContext(), kitchenID: kitchen.id.rawValue, expected: 1)
    }
  }

  private func storedRecipe(
    kitchenID: Kitchen.ID,
    title: String,
    withChildren: Bool = false
  ) -> StoredRecipe {
    let recipeID = Recipe.ID()
    let revision = RecipeRevision(
      recipeID: recipeID,
      revisionNumber: 1,
      title: title,
      media: withChildren ? [RecipeMedia(role: .hero, assetName: "hero")] : [],
      equipment: withChildren ? [EquipmentItem(originalText: "Pan", name: "Pan")] : [],
      ingredientSections: withChildren ? [
        IngredientSection(
          title: "Main", ingredients: [RecipeIngredient(originalText: "Salt")]
        ),
      ] : [],
      instructionSections: withChildren ? [
        InstructionSection(
          title: "Cook", steps: [InstructionStep(text: "Stir")]
        ),
      ] : []
    )
    return StoredRecipe(
      recipe: Recipe(id: recipeID, kitchenID: kitchenID, currentRevisionID: revision.id),
      revision: revision
    )
  }

  private func insertRecipeDispositionResidue(
    _ recipe: StoredRecipe,
    kitchenID: Kitchen.ID,
    context: NSManagedObjectContext
  ) {
    let deletionID = UUID()
    context.insert(RecipeDeletionRecord(
      id: deletionID, recipeID: recipe.id.rawValue,
      kitchenID: kitchenID.rawValue, deletedAt: Date()
    ))
    context.insert(RecipeDeletionResolutionRecord(
      id: UUID(), deletionID: deletionID, recipeID: recipe.id.rawValue,
      kitchenID: kitchenID.rawValue, restoredAt: Date()
    ))
    let frontier = RecipeAuthorityFrontierCodec.encode(RecipeAuthorityFrontier(
      revisionHeads: [recipe.revision.id], selectionHeads: [],
      deletionIDs: [deletionID], restorationIDs: []
    ))
    context.insert(RecipePruneRecord(
      id: UUID(), kitchenID: kitchenID.rawValue, recipeID: recipe.id.rawValue,
      prunedAt: Date(), antiResurrectionUntil: Date().addingTimeInterval(1),
      frontierFormatVersion: frontier.formatVersion, frontierData: frontier.data,
      frontierDigest: frontier.digest
    ))
    let staleForeignKitchenID = UUID()
    let foreignDeletionID = UUID()
    context.insert(RecipeDeletionRecord(
      id: foreignDeletionID, recipeID: recipe.id.rawValue,
      kitchenID: staleForeignKitchenID, deletedAt: Date()
    ))
    context.insert(RecipeDeletionResolutionRecord(
      id: UUID(), deletionID: foreignDeletionID, recipeID: recipe.id.rawValue,
      kitchenID: staleForeignKitchenID, restoredAt: Date()
    ))
    context.insert(RecipePruneRecord(
      id: UUID(), kitchenID: staleForeignKitchenID, recipeID: recipe.id.rawValue,
      prunedAt: Date(), antiResurrectionUntil: Date().addingTimeInterval(1),
      frontierFormatVersion: frontier.formatVersion, frontierData: frontier.data,
      frontierDigest: frontier.digest
    ))
  }

  private func assertAuthorityRemoved(
    _ recipe: StoredRecipe,
    from context: NSManagedObjectContext,
    file: StaticString = #filePath,
    line: UInt = #line
  ) {
    XCTAssertFalse(try context.fetch(RecipeDeletionRecord.request())
      .contains { $0.recipeID == recipe.id.rawValue }, file: file, line: line)
    XCTAssertFalse(try context.fetch(RecipeSaveRecord.request())
      .contains { $0.recipeID == recipe.id.rawValue }, file: file, line: line)
    XCTAssertFalse(try context.fetch(RecipeSelectionRecord.request())
      .contains { $0.recipeID == recipe.id.rawValue }, file: file, line: line)
    XCTAssertFalse(try context.fetch(RecipeDeletionResolutionRecord.request())
      .contains { $0.recipeID == recipe.id.rawValue }, file: file, line: line)
    XCTAssertFalse(try context.fetch(RecipePruneRecord.request())
      .contains { $0.recipeID == recipe.id.rawValue }, file: file, line: line)
  }

  private func assertRevisionGraphRemoved(
    _ revision: RecipeRevision,
    from context: NSManagedObjectContext,
    file: StaticString = #filePath,
    line: UInt = #line
  ) {
    XCTAssertFalse(try context.fetch(RecipeRevisionRecord.request())
      .contains { $0.id == revision.id.rawValue }, file: file, line: line)
    XCTAssertFalse(try context.fetch(RecipeMediaRecord.request())
      .contains { $0.revisionID == revision.id.rawValue }, file: file, line: line)
    XCTAssertFalse(try context.fetch(EquipmentRecord.request())
      .contains { $0.revisionID == revision.id.rawValue }, file: file, line: line)
    XCTAssertFalse(try context.fetch(IngredientSectionRecord.request())
      .contains { $0.revisionID == revision.id.rawValue }, file: file, line: line)
    let ingredientIDs = Set(revision.ingredientSections.flatMap(\.ingredients).map { $0.id.rawValue })
    XCTAssertFalse(try context.fetch(RecipeIngredientRecord.request())
      .contains { ingredientIDs.contains($0.id) }, file: file, line: line)
    XCTAssertFalse(try context.fetch(InstructionSectionRecord.request())
      .contains { $0.revisionID == revision.id.rawValue }, file: file, line: line)
    let stepIDs = Set(revision.instructionSections.flatMap(\.steps).map { $0.id.rawValue })
    XCTAssertFalse(try context.fetch(InstructionStepRecord.request())
      .contains { stepIDs.contains($0.id) }, file: file, line: line)
  }

  // Placeholder values are sufficient: reset owns physical removal, not projection.
  private func insertSessionFamilies(kitchenID: UUID, marker: Int, context: NSManagedObjectContext) {
    let sessionID = UUID()
    context.insert(CookingSessionRecord(
      id: sessionID, kitchenID: kitchenID, recipeID: UUID(), recipeRevisionID: UUID(),
      startedAt: Date(), snapshotFormatVersion: marker, snapshotData: Data(),
      snapshotDigest: Data(), sourceSessionID: nil, sourceClosureID: nil
    ))
    context.insert(SessionFactRecord(
      id: UUID(), sessionID: sessionID, kitchenID: kitchenID, kind: "test",
      targetSnapshotElementID: nil, authoredAt: Date(), causalHeadsFormatVersion: marker,
      causalHeadsData: Data(), payloadFormatVersion: marker, payloadData: Data(),
      payloadDigest: Data()
    ))
    context.insert(SessionClosureRecord(
      id: UUID(), sessionID: sessionID, kitchenID: kitchenID, finishedAt: Date(),
      causalHeadsFormatVersion: marker, causalHeadsData: Data(), snapshotFormatVersion: marker,
      snapshotDigest: Data(), projectionFormatVersion: marker, projectionDigest: Data(),
      outcomeFormatVersion: nil, outcomeData: nil
    ))
    context.insert(SessionDeletionRecord(
      id: UUID(), sessionID: sessionID, kitchenID: kitchenID, deletedAt: Date(),
      sessionHeadsFormatVersion: marker, sessionHeadsData: Data(),
      dispositionHeadsFormatVersion: marker, dispositionHeadsData: Data()
    ))
    context.insert(SessionDeletionResolutionRecord(
      id: UUID(), deletionID: UUID(), sessionID: sessionID, kitchenID: kitchenID,
      restoredAt: Date(), dispositionHeadsFormatVersion: marker,
      dispositionHeadsData: Data()
    ))
  }

  private func assertSessionCounts(
    _ context: NSManagedObjectContext,
    kitchenID: UUID,
    expected: Int,
    file: StaticString = #filePath,
    line: UInt = #line
  ) {
    XCTAssertEqual(
      try context.fetch(CookingSessionRecord.request()).filter { $0.kitchenID == kitchenID }.count,
      expected, file: file, line: line
    )
    XCTAssertEqual(
      try context.fetch(SessionFactRecord.request()).filter { $0.kitchenID == kitchenID }.count,
      expected, file: file, line: line
    )
    XCTAssertEqual(
      try context.fetch(SessionClosureRecord.request()).filter { $0.kitchenID == kitchenID }.count,
      expected, file: file, line: line
    )
    XCTAssertEqual(
      try context.fetch(SessionDeletionRecord.request()).filter { $0.kitchenID == kitchenID }.count,
      expected, file: file, line: line
    )
    XCTAssertEqual(
      try context.fetch(SessionDeletionResolutionRecord.request())
        .filter { $0.kitchenID == kitchenID }.count,
      expected, file: file, line: line
    )
  }

  private func withStore(_ operation: (URL) throws -> Void) throws {
    let directory = FileManager.default.temporaryDirectory
      .appending(path: "KitchenMemoryResetTests")
      .appending(path: UUID().uuidString)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    try operation(directory.appending(path: "KitchenMemory.store"))
  }
}

extension CoreDataKitchenResetRepositoryTests {
  func testResetRemovesPayloadReachableOnlyFromRestorationEvidence() throws {
    let container = try KitchenMemorySchema.makeContainer(inMemory: true)
    let recipes = CoreDataRecipeRepository(modelContainer: container)
    let kitchen = Kitchen(name: "Home")
    let residue = storedRecipe(kitchenID: kitchen.id, title: "Residue", withChildren: true)
    let sample = storedRecipe(kitchenID: kitchen.id, title: "Sample")
    try recipes.save(kitchen)
    try recipes.save(recipe: residue.recipe, revision: residue.revision)

    let context = container.newSiblingContext()
    for record in try context.fetch(RecipeRecord.request())
    where record.id == residue.id.rawValue {
      context.delete(record)
    }
    for record in try context.fetch(RecipeSaveRecord.request())
    where record.recipeID == residue.id.rawValue {
      context.delete(record)
    }
    for record in try context.fetch(RecipeSelectionRecord.request())
    where record.recipeID == residue.id.rawValue {
      context.delete(record)
    }
    context.insert(RecipeDeletionResolutionRecord(
      id: UUID(), deletionID: UUID(), recipeID: residue.id.rawValue,
      kitchenID: kitchen.id.rawValue, restoredAt: Date()
    ))
    try context.save()

    try CoreDataKitchenResetRepository(modelContainer: container)
      .reset(kitchenID: kitchen.id, to: [sample])

    let verification = container.newSiblingContext()
    assertAuthorityRemoved(residue, from: verification)
    assertRevisionGraphRemoved(residue.revision, from: verification)
  }
}
