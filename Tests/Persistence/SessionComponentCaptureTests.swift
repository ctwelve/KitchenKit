// Kitchen Memory
// Copyright © 2026 the Kitchen Memory contributors.
// SPDX-License-Identifier: MIT

import Foundation
@testable import KitchenKit
import CoreData
import Testing

@MainActor
struct SessionComponentCaptureTests {
  @Test func repeatedNestedPinsProduceIndependentTargetsAndExactQuantities() throws {
    let fixture = try Fixture()
    let intention = fixture.intention()
    let result = try fixture.cooking.start(intention)
    guard case let .accepted(cook) = result else {
      Issue.record("The complete component graph must admit Start")
      return
    }
    let ingredients = cook.snapshot.ingredientSections.flatMap(\.ingredients)
    #expect(ingredients.map(\.value.originalText) == [
      "2 onions", "3 tomatoes", "4 carrots", "1 bay leaf", "2 pinches salt",
      "3 tomatoes", "4 carrots", "1 bay leaf", "2 pinches salt",
    ])
    #expect(Set(ingredients.map(\.id)).count == 9)
    #expect(ingredients[2].sourceIngredientID == ingredients[6].sourceIngredientID)
    let quantities = try #require(cook.workingScale?.quantities)
    let byID = Dictionary(uniqueKeysWithValues: quantities.map { ($0.ingredientID, $0.quantity) })
    #expect(ingredients.map { byID[$0.id]?.lowerBound } == [
      .init(numerator: 4), .init(numerator: 12), .init(numerator: 8), .init(numerator: 1), .init(numerator: 2),
      .init(numerator: 6), .init(numerator: 4), .init(numerator: 1), .init(numerator: 2),
    ])
    #expect(try fixture.cooking.start(intention) == result)
  }
  @Test func missingPinnedContentWaitsWithoutPublishingEitherStart() throws {
    let fixture = try Fixture()
    let transport = fixture.container.newSiblingContext()
    let sourceID = try #require(fixture.stock.revision.instructionSections.first?.steps.first?.id.rawValue)
    let steps = try transport.fetch(InstructionStepRecord.request())
    let row = try #require(steps.first(where: { $0.id == sourceID }))
    let incoming = InstructionStepRecord(
      id: row.id, sectionID: row.sectionID, sortIndex: row.sortIndex, name: row.name, text: row.text,
      durationSeconds: row.durationSeconds, temperatureData: row.temperatureData
    )
    // Simulate a receiver whose matching immutable revision authority arrived
    // before a required payload row. Assertions cross only product seams.
    transport.delete(row)
    try transport.save()
    let recipes = CoreDataRecipeRepository(modelContainer: fixture.container)
    let sessions = CoreDataCookingSessionRepository(modelContainer: fixture.container)
    let cooking = CookingSessions(kitchenID: fixture.kitchen.id, recipeRepository: recipes, sessionRepository: sessions)
    let planning = PlannedCooks(kitchenID: fixture.kitchen.id, recipeRepository: recipes,
                               repository: CoreDataPlannedCookRepository(modelContainer: fixture.container))
    let intention = fixture.intention()
    let planID = PlannedCook.ID()
    let operationID = PlannedCookOperation.ID()
    let plannedID = CookingSession.ID()
    _ = try planning.create(id: planID, selection: .init(
      recipeID: fixture.soup.id, revisionID: fixture.soup.revision.id
    ))

    #expect(try recipes.recipe(id: fixture.soup.id)?.revision.title == "Lunch")
    #expect(throws: RecipeComponentError.self) { try cooking.start(intention) }
    #expect(throws: RecipeComponentError.self) {
      try planning.startCooking(planID, sessionID: plannedID, operationID: operationID, startedAt: intention.startedAt)
    }
    #expect(try sessions.evidence(id: intention.sessionID) == nil)
    #expect(try sessions.evidence(id: plannedID) == nil)
    #expect(try planning.plan(id: planID)?.sessionLinks.isEmpty == true)
    transport.insert(incoming)
    try transport.save()

    let ordinary = try cooking.start(intention)
    #expect(try cooking.start(intention) == ordinary)
    let planned = try planning.startCooking(
      planID, sessionID: plannedID, operationID: operationID, startedAt: intention.startedAt
    )
    #expect(planned.sessionIDs == [plannedID])
    #expect(try planning.startCooking(
      planID, sessionID: plannedID, operationID: operationID, startedAt: intention.startedAt
    ) == planned)
    guard case let .session(cook)? = try cooking.session(id: plannedID) else {
      Issue.record("Planned Start must durably publish the full capture")
      return
    }
    #expect(cook.snapshot.components.map(\.link.revisionID) == [
      fixture.sauce.revision.id, fixture.stock.revision.id, fixture.sauce.revision.id, fixture.stock.revision.id,
    ])
    #expect(cook.progress.isEmpty)
  }

  @Test func laterSourceSavesAndDeletionDoNotChangeCapturedGroupsOrContinuation() throws {
    let fixture = try Fixture()
    let intention = fixture.intention()
    var newSource = RecipeDraft(revision: fixture.stock.revision)
    newSource.title = "New stock, not the pin"
    _ = try RecipeEditor(repository: fixture.recipes).revise(recipeID: fixture.stock.id, from: newSource)
    let result = try fixture.cooking.start(intention)
    guard case let .accepted(initial) = result else {
      Issue.record("Must capture the original pin after a newer save")
      return
    }
    #expect(initial.snapshot.components.map(\.title) == [
      "Pinned sauce", "Pinned stock", "Pinned sauce", "Pinned stock",
    ])
    #expect(initial.snapshot.components[1].parentID == initial.snapshot.components[0].id)
    #expect(initial.snapshot.components[3].parentID == initial.snapshot.components[2].id)
    let group = initial.snapshot.components[1]
    let carrots = try #require(initial.snapshot.ingredientSections
      .first(where: { $0.componentID == group.id })?.ingredients.first)
    let half = try #require(RecipeScale(baseYield: .init(numerator: 2), workingYield: .init(numerator: 1)))
    let scaled = initial.snapshot.scaledIngredient(carrots, using: half)
    #expect(scaled.ingredient.quantity?.lowerBound == .init(numerator: 2))
    var updatedParent = RecipeDraft(revision: fixture.soup.revision)
    updatedParent.components = []
    _ = try RecipeEditor(repository: fixture.recipes).revise(recipeID: fixture.soup.id, from: updatedParent)
    try fixture.recipes.delete(.init(kitchenID: fixture.kitchen.id, recipeID: fixture.sauce.id))
    let reopened = CookingSessions(kitchenID: fixture.kitchen.id, recipeRepository: fixture.recipes,
                                  sessionRepository: fixture.sessions)
    #expect(try reopened.session(id: intention.sessionID) == .session(initial))
    #expect(try reopened.start(intention) == result)
    _ = try reopened.perform(.finish(.init(
      closureID: .init(), sessionID: intention.sessionID, finishedAt: intention.startedAt + 30,
      hasMeaningfulDraft: false
    )))
    let continuation = try reopened.perform(.continueSession(.init(
      sessionID: .init(), sourceSessionID: intention.sessionID, startedAt: intention.startedAt + 40
    )))
    guard case let .accepted(followUp) = continuation else {
      Issue.record("Continuation needs only retained cooking evidence")
      return
    }
    #expect(followUp.snapshot.components == initial.snapshot.components)
    let newCarrots = try #require(followUp.snapshot.ingredientSections
      .first(where: { $0.componentID == group.id })?.ingredients.first)
    #expect(newCarrots.value.originalText == carrots.value.originalText)
    #expect(newCarrots.id != carrots.id && newCarrots.sourceIngredientID == carrots.sourceIngredientID)
  }

}

private extension SessionComponentCaptureTests {
  @MainActor
  struct Fixture {
    let kitchen = Kitchen(name: "Component Session test")
    let container: NSPersistentContainer
    let recipes: CoreDataRecipeRepository
    let sessions: CoreDataCookingSessionRepository
    let cooking: CookingSessions
    let stock: StoredRecipe
    let sauce: StoredRecipe
    let soup: StoredRecipe
    let first: RecipeComponentLink
    let second: RecipeComponentLink
    let inner: RecipeComponentLink

    init() throws {
      container = try KitchenMemorySchema.makeContainer(inMemory: true)
      recipes = CoreDataRecipeRepository(modelContainer: container)
      sessions = CoreDataCookingSessionRepository(modelContainer: container)
      cooking = CookingSessions(kitchenID: kitchen.id, recipeRepository: recipes, sessionRepository: sessions)
      try recipes.save(kitchen)
      let library = RecipeLibrary(kitchenID: kitchen.id, repository: recipes, samples: NoSamples(),
        importer: RecipeImportService(), sampleFolderName: "Samples", sampleTagName: "Samples")
      stock = try library.create(from: RecipeDraft(
        title: "Pinned stock", recipeYield: Self.amount(4, "liters"),
        ingredientSections: [
          .init(title: "Aromatics", ingredients: [
            Self.ingredient(4, "carrots"), Self.ingredient(1, "bay leaf", policy: .fixed),
            Self.ingredient(2, "pinches salt", policy: .manualReview),
          ]),
        ],
        instructionSections: [.init(steps: [.init(text: "Simmer stock gently.")])]
      ))
      inner = Self.link(stock, amount: Self.amount(2, "liters"))
      sauce = try library.create(from: RecipeDraft(
        title: "Pinned sauce", recipeYield: Self.amount(3, "cups"),
        ingredientSections: [.init(ingredients: [Self.ingredient(3, "tomatoes")])],
        instructionSections: [.init(steps: [.init(text: "Reduce the sauce.")])], components: [inner]
      ))
      first = Self.link(sauce, amount: Self.amount(6, "cups"))
      second = Self.link(sauce, amount: Self.amount(3, "cups"))
      soup = try library.create(from: RecipeDraft(
        title: "Lunch", recipeYield: Self.amount(2, "bowls"),
        ingredientSections: [.init(ingredients: [Self.ingredient(2, "onions")])],
        instructionSections: [.init(steps: [.init(text: "Serve hot.")])], components: [first, second]
      ))
    }

    func intention() -> StartCookingSessionIntention {
      .init(sessionID: .init(), recipeID: soup.id, recipeRevisionID: soup.revision.id,
            startedAt: Date(timeIntervalSince1970: 1_000),
            workingScale: RecipeScale(baseYield: .init(numerator: 2), workingYield: .init(numerator: 4)))
    }

    static func link(_ recipe: StoredRecipe, amount: RecipeYield) -> RecipeComponentLink {
      .init(recipeID: recipe.id, revisionID: recipe.revision.id, quantity: amount)
    }

    static func amount(_ count: Int, _ unit: String) -> RecipeYield {
      .init(quantity: .init(kind: .exact, lowerBound: .init(numerator: count)),
            unitText: unit, originalText: "\(count) \(unit)")
    }

    static func ingredient(_ count: Int, _ wording: String, policy: RecipeIngredient.ScalingBehavior = .linear)
      -> RecipeIngredient {
      .init(originalText: "\(count) \(wording)", quantity: .init(kind: .exact, lowerBound: .init(numerator: count)),
            ingredientText: wording, scalingBehavior: policy)
    }
  }

  struct NoSamples: SampleRecipeProviding {
    func recipes(in kitchenID: Kitchen.ID) throws -> [StoredRecipe] { [] }
  }
}
