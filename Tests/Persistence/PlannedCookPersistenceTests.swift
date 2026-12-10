// Kitchen Memory
// Copyright © 2026 the Kitchen Memory contributors.
// SPDX-License-Identifier: MIT

import Foundation
import KitchenKit
import CoreData
import Testing

@MainActor
struct PlannedCookPersistenceTests {
  @Test func exactPartialPurchaseReducesOnlyItsPlansRequestAndCanBeCorrectedAfterRelaunch() throws {
    let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    let storeURL = directory.appending(path: "KitchenMemory.store")
    let kitchen = Kitchen(name: "Kitchen")
    let recipeID = Recipe.ID()
    let onions = RecipeIngredient(
      originalText: "4 onions, diced", quantity: exact(4), ingredientText: "onions"
    )
    let revision = RecipeRevision(
      recipeID: recipeID, revisionNumber: 1, title: "Soup",
      ingredientSections: [IngredientSection(ingredients: [onions])]
    )
    let plan = PlannedCook.ID()
    let nextPlan = PlannedCook.ID()
    let partial = PlannedCookOperation.ID()
    let create = PlannedCookOperation.ID()
    let selection = PlannedCookSelection(recipeID: recipeID, revisionID: revision.id)

    do {
      let container = try KitchenMemorySchema.makeContainer(storeURL: storeURL)
      let recipes = CoreDataRecipeRepository(modelContainer: container)
      try recipes.save(kitchen)
      try recipes.save(recipe: Recipe(id: recipeID, kitchenID: kitchen.id, currentRevisionID: revision.id),
                       revision: revision)
      let plans = makePlans(in: container, kitchenID: kitchen.id)
      let created = try plans.create(id: plan, selection: selection, operationID: create)
      #expect(created.ingredients.first?.decision == .unchecked)
      _ = try plans.create(id: plan, selection: selection, operationID: create)
      _ = try plans.create(id: nextPlan, selection: selection)
      for id in [plan, nextPlan] {
        _ = try plans.change(.readiness(onions.id, .needToBuy(.requirement)), in: id)
      }
      _ = try plans.change(.purchase(onions.id, .partial(.init(quantity: .init(numerator: 1)))),
                           in: plan, operationID: partial)
      _ = try plans.change(.purchase(onions.id, .partial(.init(quantity: .init(numerator: 1)))),
                           in: plan, operationID: partial)
      #expect(try plans.shopping().first(where: { $0.id == plan })?.requests.first?.outstanding
              == .exact(.init(quantity: .init(numerator: 3))))
      #expect(try plans.shopping().first(where: { $0.id == nextPlan })?.requests.first?.outstanding
              == .exact(.init(quantity: .init(numerator: 4))))
    }

    let container = try KitchenMemorySchema.makeContainer(storeURL: storeURL)
    let plans = PlannedCooks(kitchenID: kitchen.id,
                             recipeRepository: CoreDataRecipeRepository(modelContainer: container),
                             repository: CoreDataPlannedCookRepository(modelContainer: container))
    #expect(try plans.plan(id: plan)?.purchases.first?.ingredient.originalText == "4 onions, diced")
    _ = try plans.change(.correctPurchase(partial, replacement: nil), in: plan)
    #expect(try plans.shopping().first(where: { $0.id == plan })?.requests.first?.outstanding
            == .exact(.init(quantity: .init(numerator: 4))))
    #expect(try plans.plan(id: plan)?.purchases.first?.current == nil)
  }

  private func makePlans(in container: NSPersistentContainer, kitchenID: Kitchen.ID) -> PlannedCooks {
    PlannedCooks(
      kitchenID: kitchenID, recipeRepository: CoreDataRecipeRepository(modelContainer: container),
      repository: CoreDataPlannedCookRepository(modelContainer: container)
    )
  }

  private func exact(_ numerator: Int) -> QuantityExpression {
    .init(kind: .exact, lowerBound: .init(numerator: numerator))
  }
}
