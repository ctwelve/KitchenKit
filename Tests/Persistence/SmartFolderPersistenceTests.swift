// Kitchen Memory
// Copyright © 2026 the Kitchen Memory contributors.
// SPDX-License-Identifier: MIT

import Foundation
import KitchenKit
import Testing

@MainActor
struct SmartFolderPersistenceTests {
  @Test func testConcurrentDefinitionsAreRetainedAndCanBeExplicitlyResolved() throws {
    let container = try KitchenMemorySchema.makeContainer(inMemory: true)
    let kitchen = Kitchen(name: "Kitchen")
    try CoreDataRecipeRepository(modelContainer: container).save(kitchen)
    let repository = CoreDataSmartFolderRepository(modelContainer: container)
    let service = SmartFolders(kitchenID: kitchen.id, repository: repository)
    let query = SmartFolderQuery(locale: Locale(identifier: "en_US"))
    let original = try SmartFolderDefinition(name: "Dinner", query: query)
    let first = try SmartFolderDefinition(name: "Lunch", query: query)
    let other = try SmartFolderDefinition(name: "Breakfast", query: query)
    let id = SmartFolder.ID()
    _ = try service.perform(.create(id, original))
    let base = try #require(service.load().first)
    _ = try service.perform(.update(base, to: first))
    try repository.append(.init(folderID: id, parents: base.frontier, choice: .definition(other)), in: kitchen.id)
    let conflict = try #require(service.load().first)
    #expect(conflict.definition == nil)
    #expect(conflict.variants.count == 2)
    #expect(throws: SmartFolderError.stale) { try service.perform(.delete(base)) }
    #expect(try service.perform(.update(conflict, to: other)))
    #expect(try service.load().first?.definition == other)
  }

  @Test func testQueryFollowsMergedTagAndWithholdsResultsAfterReferencedIdentityIsDeleted() throws {
    let container = try KitchenMemorySchema.makeContainer(inMemory: true)
    let kitchen = Kitchen(name: "Kitchen")
    let recipes = CoreDataRecipeRepository(modelContainer: container)
    try recipes.save(kitchen)
    let organization = CoreDataRecipeOrganizationRepository(modelContainer: container)
    let library = RecipeLibrary(kitchenID: kitchen.id, repository: recipes, samples: EmptySmartFolderSamples(),
      importer: RecipeImportService(), sampleFolderName: "Sample", sampleTagName: "Sample")
    let recipe = try library.create(from: RecipeDraft(title: "Soup"))
    let parent = Folder.ID()
    let child = Folder.ID()
    let source = Tag.ID()
    let survivor = Tag.ID()
    func project() throws -> RecipeOrganization { try organization.load(in: kitchen.id) }
    func apply(_ intent: FolderIntent) throws { try organization.accept(project().prepare(folder: intent)) }
    func apply(_ intent: TagIntent) throws { try organization.accept(project().prepare(tag: intent)) }
    try apply(.create(id: parent, name: "Meals", parentID: nil))
    try apply(.create(id: child, name: "Lunch", parentID: parent))
    try apply(.assign(recipeID: recipe.id, folderID: child))
    try apply(.create(id: source, name: "Favorites"))
    try apply(.create(id: survivor, name: "Often Cooked"))
    try apply(.assign(recipeID: recipe.id, tagID: source))
    var filter = RecipeOrganizationFilter()
    filter.location = .folder(parent)
    filter.tagIDs.insert(source)
    let query = SmartFolderQuery(filter: filter, locale: .current)
    try apply(.merge(ids: [source, survivor], survivorID: survivor, name: "Favorite Meals"))
    #expect(try query.matches(library.load().recipes, organization: project())?.map(\.id) == [recipe.id])
    try apply(TagIntent.delete(id: survivor))
    #expect(try query.resolution(in: project()) == .missingTags)
    #expect(try query.matches(library.load().recipes, organization: project()) == nil)
    try apply(FolderIntent.delete(id: parent))
    #expect(try query.resolution(in: project()) == .missingFolder)
    #expect(try library.load().recipes.map(\.id) == [recipe.id])
  }

  @Test func testCriteriaAndIdentitySurviveRelaunchAgainstTheLiveRecipeLibrary() throws {
    let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    let path = directory.appending(path: "KitchenMemory.store")
    let kitchen = Kitchen(name: "Kitchen")
    let id = SmartFolder.ID()
    var filter = RecipeOrganizationFilter()
    filter.search = "cafe"
    let definition = try SmartFolderDefinition(name: "Soups",
      query: SmartFolderQuery(filter: filter, locale: Locale(identifier: "fr_CA")))
    do {
      let container = try KitchenMemorySchema.makeContainer(storeURL: path)
      try CoreDataRecipeRepository(modelContainer: container).save(kitchen)
      let folders = SmartFolders(kitchenID: kitchen.id,
      repository: CoreDataSmartFolderRepository(modelContainer: container))
      #expect(try folders.perform(.create(id, definition)))
    }
    let container = try KitchenMemorySchema.makeContainer(storeURL: path)
    let folders = SmartFolders(kitchenID: kitchen.id,
      repository: CoreDataSmartFolderRepository(modelContainer: container))
    let recipes = CoreDataRecipeRepository(modelContainer: container)
    let library = RecipeLibrary(kitchenID: kitchen.id, repository: recipes, samples: EmptySmartFolderSamples(),
      importer: RecipeImportService(), sampleFolderName: "Sample", sampleTagName: "Sample")
    let saved = try #require(folders.load().first)
    #expect(saved.id == id)
    #expect(saved.definition == definition)
    #expect(saved.definition?.query.localeIdentifier == "fr-CA")
    let matching = try library.create(from: RecipeDraft(title: "Café Soup"))
    _ = try library.create(from: RecipeDraft(title: "Stew"))
    let organization = try CoreDataRecipeOrganizationRepository(modelContainer: container).load(in: kitchen.id)
    let contents = try library.load()
    #expect(definition.query.matches(contents.recipes, organization: organization)?.map(\.id) == [matching.id])
  }
}

@MainActor
private struct EmptySmartFolderSamples: SampleRecipeProviding {
  func recipes(in kitchenID: Kitchen.ID) throws -> [StoredRecipe] { [] }
}
