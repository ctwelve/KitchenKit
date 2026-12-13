// Kitchen Memory
// Copyright © 2026 the Kitchen Memory contributors.
// SPDX-License-Identifier: MIT

import Foundation
import KitchenKit

// Compare a second process's reads with the original commands, including the
// two accounts whose default Kitchen IDs (and here even Recipe IDs) collide.
private struct KitchenHistory: Codable {
  let kitchen: Kitchen
  var saves: [RecipeSaveCommand] = []

  @MainActor mutating func append(_ title: String, recipeID: Recipe.ID, to repository: any RecipeRepository) throws {
    let revision = RecipeRevision(recipeID: recipeID, revisionNumber: saves.count + 1, title: title)
    let prior = saves.suffix(1)
    let command = RecipeSaveCommand(
      recipe: Recipe(id: recipeID, kitchenID: kitchen.id, currentRevisionID: revision.id),
      revision: revision, parentRevisionIDs: prior.map { $0.revision.id },
      selection: RecipeSelectionCommand(
        kitchenID: kitchen.id, recipeID: recipeID, selectedRevisionID: revision.id,
        observedSelectionIDs: prior.map { $0.selection.id }))
    try repository.save(command)
    saves.append(command)
  }

  @MainActor func verify(_ repository: any RecipeRepository) throws {
    guard let latest = saves.last,
          try repository.kitchens() == [kitchen],
          try repository.recipes(in: kitchen.id) == [StoredRecipe(recipe: latest.recipe, revision: latest.revision)],
          try repository.revisions(for: latest.recipe.id) == saves.reversed().map({ $0.revision }),
          try repository.selectionHeads(for: latest.recipe.id) == [latest.selection.id] else {
      throw CocoaError(.fileReadCorruptFile)
    }
  }
}

@MainActor func verifyKitchenIsolation(beside file: URL, creating: Bool) throws {
  let owner = KitchenOwner.ID(rawValue: "Ana")
  let other = KitchenOwner.ID(rawValue: "Ben")
  let evidence = file.appendingPathExtension("histories.json")
  let personal = try KitchenMemorySchema.makeContainer(storeURL: file.appendingPathExtension("personal.sqlite"))
  let personalRecipes = CoreDataRecipeRepository(modelContainer: personal)
  let bootstrap = KitchenBootstrapService(repository: personalRecipes)
  let home = try bootstrap.prepareInitialKitchenWithStatus(named: "Home", ownerID: owner).kitchen
  let clubURL = file.appendingPathExtension("club.sqlite")
  let otherURL = file.appendingPathExtension("other.sqlite")
  if creating {
    var ana = KitchenHistory(kitchen: home)
    var club = KitchenHistory(kitchen: Kitchen(ownerID: owner, name: "Club"))
    var ben = KitchenHistory(kitchen: Kitchen(id: home.id, ownerID: other, name: "Home"))
    let clubStore = try KitchenMemorySchema.createIndependentKitchen(club.kitchen, at: clubURL)
    let otherStore = try KitchenMemorySchema.createIndependentKitchen(ben.kitchen, at: otherURL)
    let clubReader = CoreDataRecipeRepository(modelContainer: clubStore)
    let clubWriter = CoreDataRecipeRepository(modelContainer: clubStore)
    let otherRecipes = CoreDataRecipeRepository(modelContainer: otherStore)
    let id = Recipe.ID()
    try ana.append("Tea", recipeID: id, to: personalRecipes)
    try ben.append("Toast", recipeID: id, to: otherRecipes)
    try club.append("Rum cake", recipeID: id, to: clubWriter)
    try club.verify(clubReader)
    try club.append("Orange rum cake", recipeID: id, to: clubWriter)
    _ = try bootstrap.prepareInitialKitchenWithStatus(named: "Home", ownerID: owner)
    try ana.verify(personalRecipes)
    try club.verify(clubReader)
    try ben.verify(otherRecipes)
    try JSONEncoder().encode([ana, club, ben]).write(to: evidence, options: .atomic)
  } else {
    let expected = try JSONDecoder().decode([KitchenHistory].self, from: Data(contentsOf: evidence))
    guard expected.count == 3 else { throw CocoaError(.fileReadCorruptFile) }
    try expected[0].verify(personalRecipes)
    let club = try KitchenMemorySchema.openIndependentKitchen(at: clubURL, id: expected[1].kitchen.id, ownerID: owner)
    let ben = try KitchenMemorySchema.openIndependentKitchen(at: otherURL, id: home.id, ownerID: other)
    try expected[1].verify(CoreDataRecipeRepository(modelContainer: club))
    try expected[2].verify(CoreDataRecipeRepository(modelContainer: ben))
  }
  print(creating ? "CREATE" : "REOPEN", "3 isolated Kitchens, 4 Revisions, matching Selections")
}
