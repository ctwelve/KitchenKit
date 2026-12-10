// Kitchen Memory
// Copyright © 2026 the Kitchen Memory contributors.
// SPDX-License-Identifier: MIT

import Foundation
import KitchenKit
import Testing

@MainActor
struct SessionComponentAlternativeTests {
  @Test func aRepeatedComponentNeverSharesOptionSelectionOrProgressTargets() throws {
    let container = try KitchenMemorySchema.makeContainer(inMemory: true)
    let recipes = CoreDataRecipeRepository(modelContainer: container)
    let kitchen = Kitchen(name: "Test kitchen")
    try recipes.save(kitchen)
    let library = RecipeLibrary(kitchenID: kitchen.id, repository: recipes, samples: NoSamples(),
      importer: RecipeImportService(), sampleFolderName: "Samples", sampleTagName: "Samples")
    let authoredGroup = IngredientAlternative.ID()
    let (side, yields) = try sourceRecipe(in: library, group: authoredGroup)
    let triple = RecipeYield(quantity: .init(kind: .exact, lowerBound: .init(numerator: 3)),
      unitText: "batch", originalText: "3 batches")
    let parent = try library.create(from: .init(title: "Two Sauces", components: [
      .init(recipeID: side.id, revisionID: side.revision.id, quantity: yields),
      .init(recipeID: side.id, revisionID: side.revision.id, quantity: triple),
    ]))
    let sessions = CookingSessions(kitchenID: kitchen.id, recipeRepository: recipes,
      sessionRepository: CoreDataCookingSessionRepository(modelContainer: container))
    let intention = StartCookingSessionIntention(
      sessionID: .init(), recipeID: parent.id, recipeRevisionID: parent.revision.id, startedAt: Date()
    )
    guard case let .accepted(started) = try sessions.start(intention) else {
      Issue.record("Start must not require choices for authored alternatives")
      return
    }

    #expect(started.alternatives.count == 2)
    let first = started.alternatives[0]
    let second = started.alternatives[1]
    #expect(first.id != second.id && first.id != authoredGroup && second.id != authoredGroup)
    #expect(Set(first.options.map(\.id)).isDisjoint(with: second.options.map(\.id)))
    #expect(started.alternatives.allSatisfy { $0.selectedOptionID == $0.options.first?.id })
    let option = try #require(first.options.last?.id)
    let selected = try #require(first.selectedOptionID)
    let row = try #require(started.snapshot.ingredientSections.flatMap(\.ingredients)
      .first(where: { $0.value.id == selected }))
    let recorded = try sessions.perform(.progress(
      .init(id: .init(), sessionID: intention.sessionID, authoredAt: intention.startedAt + 1),
      .init(target: .ingredient(row.id), state: .ingredient(.accounted))
    ))
    let beforeSwitch = try accepted(recorded)
    let next = try #require(beforeSwitch.workingScale(choosing: option, in: first.id))
    guard case let .accepted(updated) = try sessions.perform(.replaceWorkingScale(
      .init(id: .init(), sessionID: intention.sessionID, authoredAt: intention.startedAt + 2), next
    )) else {
      Issue.record("Choosing an option updates its occurrence only")
      return
    }
    #expect(updated.alternatives[0].selectedOptionID == option)
    #expect(updated.alternatives[1].selectedOptionID == second.selectedOptionID)
    #expect(updated.progress == beforeSwitch.progress)
    #expect(updated.alternativeMismatches.map(\.id) == [row.id])
    #expect(updated.workingScale?.quantities == started.workingScale?.quantities)

    try verifyRescaling(updated, through: sessions, at: intention.startedAt + 3)
  }

  private func verifyRescaling(
    _ session: CookingSessionProjection, through sessions: CookingSessions, at time: Date
  ) throws {
    let double = try #require(RecipeScale(baseYield: .init(numerator: 1), workingYield: .init(numerator: 2)))
    let replacement = try #require(session.workingScale(replacingAmountsWith: double))
    let amounts = Dictionary(uniqueKeysWithValues: replacement.quantities.map { ($0.ingredientID, $0.quantity) })
    let sections = session.snapshot.ingredientSections
    #expect(sections.map { $0.ingredients.compactMap { amounts[$0.id]?.lowerBound?.numerator } } == [[4, 2], [12, 6]])
    let adjusted = try accepted(sessions.perform(.replaceWorkingScale(
      .init(id: .init(), sessionID: session.id, authoredAt: time), replacement
    )))
    #expect(adjusted.alternatives == session.alternatives)
    #expect(adjusted.progress == session.progress)
    #expect(adjusted.snapshot == session.snapshot)
    #expect(adjusted.workingScale(replacingAmountsWith: double) == replacement)
  }

  private func accepted(_ result: CookingSessionCommandResult) throws -> CookingSessionProjection {
    if case let .accepted(session) = result { return session }
    throw TestFailure.notAccepted
  }

  private enum TestFailure: Error { case notAccepted }

  private func sourceRecipe(in library: RecipeLibrary, group: IngredientAlternative.ID)
    throws -> (StoredRecipe, RecipeYield) {
    let milk = RecipeIngredient(
      originalText: "2 cups milk",
      quantity: .init(kind: .exact, lowerBound: .init(numerator: 2)), unitText: "cups", ingredientText: "milk",
      alternative: .init(groupID: group, isDefault: true)
    )
    let broth = RecipeIngredient(
      originalText: "1 cup broth",
      quantity: .init(kind: .exact, lowerBound: .init(numerator: 1)), unitText: "cup", ingredientText: "broth",
      alternative: .init(groupID: group)
    )
    let yields = RecipeYield(
      quantity: .init(kind: .exact, lowerBound: .init(numerator: 1)), unitText: "batch", originalText: "1 batch"
    )
    let side = try library.create(from: .init(
      title: "Sauce", recipeYield: yields, ingredientSections: [.init(ingredients: [milk, broth])]
    ))
    return (side, yields)
  }
}

private struct NoSamples: SampleRecipeProviding {
  func recipes(in kitchenID: Kitchen.ID) throws -> [StoredRecipe] { [] }
}
