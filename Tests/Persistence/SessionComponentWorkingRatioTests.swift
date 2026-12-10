// Kitchen Memory
// Copyright © 2026 the Kitchen Memory contributors.
// SPDX-License-Identifier: MIT

import Foundation
import KitchenKit
import Testing

@MainActor
struct SessionComponentWorkingRatioTests {
  @Test func unresolvedOccurrencesRequireIndependentChoicesAndRetriesMatchTheExactRequest() throws {
    let fixture = try Fixture()
    let id = CookingSession.ID()
    let time = Date(timeIntervalSince1970: 1_000)
    let requests: [RecipeComponentScaleRequest]
    do {
      _ = try fixture.cooking.start(fixture.intention(id: id, time: time))
      Issue.record("An unresolved required amount must not create a partial Session")
      return
    } catch let RecipeComponentError.workingScalesRequired(values) {
      requests = values
    }
    #expect(requests.map(\.path) == fixture.links.map { [$0.id] })
    #expect(requests.map(\.id) == fixture.links.map { [$0.id] })
    #expect(try fixture.cooking.session(id: id) == nil)
    let choices = fixture.choices()
    let accepted = try fixture.cooking.start(fixture.intention(id: id, time: time, choices: choices))
    guard case let .accepted(cook) = accepted else {
      Issue.record("Explicit working choices should admit Start")
      return
    }
    #expect(cook.snapshot.components.map(\.relativeScale) == [.init(numerator: 3), .init(numerator: 2)])
    let ingredients = cook.snapshot.ingredientSections.flatMap(\.ingredients)
    let amounts = try #require(cook.workingScale?.quantities)
    let byID = Dictionary(uniqueKeysWithValues: amounts.map { ($0.ingredientID, $0.quantity) })
    #expect(ingredients.map { byID[$0.id]?.lowerBound } == [.init(numerator: 12), .init(numerator: 8)])
    let retry = fixture.intention(id: id, time: time, choices: Array(choices.reversed()))
    #expect(try fixture.cooking.start(retry) == accepted)
    #expect(throws: CookingSessionLogicError.intentionIdentityCollision) {
      try fixture.cooking.start(fixture.intention(id: id, time: time, choices: Array(choices.dropLast())))
    }
    #expect(try fixture.recipes.recipe(id: fixture.parent.id)?.revision.components == fixture.links)
  }

  @Test func replacingOneNestedRatioPreservesEveryOtherOccurrenceAcrossBothStarts() throws {
    let fixture = try Fixture(includeNested: true)
    let nestedLink = try #require(fixture.nestedLink)
    let original = fixture.choices() + [
      .init(path: [fixture.links[0].id, nestedLink.id], multiplier: .init(numerator: 5)),
      .init(path: [fixture.links[1].id, nestedLink.id], multiplier: .init(numerator: 4)),
    ]
    let replacement = RecipeComponentWorkingRatio(path: original[2].path, multiplier: .init(numerator: 7))
    let initial = RecipeComponentWorkingRatio.merging(nil, with: original)
    #expect(initial == original)
    let ratios = RecipeComponentWorkingRatio.merging(initial, with: [replacement])
    let time = Date(timeIntervalSince1970: 1_000)
    let recipeSessionID = CookingSession.ID()
    let planSessionID = CookingSession.ID()
    let plan = try fixture.plans.create(
      id: .init(), selection: .init(recipeID: fixture.parent.id, revisionID: fixture.parent.revision.id)
    )

    _ = try fixture.cooking.start(fixture.intention(id: recipeSessionID, time: time, choices: ratios))
    let linked = try fixture.plans.startCooking(
      plan.id, sessionID: planSessionID, startedAt: time,
      componentWorkingRatios: ratios, expectedSelection: .init(plan: plan)
    )

    #expect(linked.sessionIDs == [planSessionID])
    let expected = [3, 21, 2, 8].map { RationalQuantity(numerator: $0) }
    for id in [recipeSessionID, planSessionID] {
      guard case let .session(cook)? = try fixture.cooking.session(id: id) else {
        Issue.record("Each route must capture the complete execution snapshot")
        continue
      }
      #expect(cook.snapshot.components.map(\.relativeScale) == expected)
    }
  }

  @Test func onlyMissingContentWithoutATerminalGraphIssueMakesStartWait() {
    let path = [RecipeComponentLink.ID()]
    let missing = RecipeComponentIssue.unavailable(path: path, recipe: .init(), revision: .init())
    let scaleRequired = RecipeComponentIssue.workingScaleRequired(path: path)
    #expect(RecipeComponentError.invalidGraph([scaleRequired, missing]).isMissingSessionStartContent)
    #expect(!RecipeComponentError.invalidGraph([scaleRequired]).isMissingSessionStartContent)
    #expect(!RecipeComponentError.invalidGraph([missing, .invalidLink(path: path)]).isMissingSessionStartContent)
    #expect(!RecipeComponentError.invalidGraph([]).isMissingSessionStartContent)
    #expect(!RecipeComponentError.workingScalesRequired([]).isMissingSessionStartContent)
    #expect(CookingSessionLogicError.recipeNotFound.isMissingSessionStartContent)
    #expect(CookingSessionLogicError.recipeRevisionNotFound.isMissingSessionStartContent)
    #expect(!CookingSessionLogicError.recipeReadFailed.isMissingSessionStartContent)
    #expect(!CookingSessionLogicError.sessionWriteFailed.isMissingSessionStartContent)
  }

  @Test func anInvalidOrForeignWorkingChoiceCannotPublishASession() throws {
    let fixture = try Fixture()
    let id = CookingSession.ID()
    let time = Date(timeIntervalSince1970: 1_000)
    let choices = fixture.choices()
    let foreign = RecipeComponentWorkingRatio(path: [.init()], multiplier: .init(numerator: 2))
    let zero = RecipeComponentWorkingRatio(path: [fixture.links[0].id], multiplier: .init(numerator: 0))
    let undefined = RecipeComponentWorkingRatio(
      path: [fixture.links[0].id], multiplier: .init(numerator: 1, denominator: 0)
    )
    let plan = try fixture.plans.create(
      id: .init(), selection: .init(recipeID: fixture.parent.id, revisionID: fixture.parent.revision.id)
    )
    let plannedID = CookingSession.ID()
    let operationID = PlannedCookOperation.ID()
    for proposed in [choices + [foreign], choices + [choices[0]], [zero, choices[1]], [undefined, choices[1]]] {
      #expect(throws: CookingSessionLogicError.invalidIntention) {
        try fixture.cooking.start(fixture.intention(id: id, time: time, choices: proposed))
      }
      #expect(throws: CookingSessionLogicError.invalidIntention) {
        try fixture.plans.startCooking(plan.id, sessionID: plannedID, operationID: operationID,
          startedAt: time, componentWorkingRatios: proposed, expectedSelection: .init(plan: plan))
      }
      #expect(try fixture.cooking.session(id: id) == nil)
      #expect(try fixture.cooking.session(id: plannedID) == nil)
      #expect(try fixture.plans.plan(id: plan.id)?.sessionLinks.isEmpty == true)
    }
    guard case .accepted = try fixture.cooking.start(fixture.intention(id: id, time: time, choices: choices)) else {
      Issue.record("Correcting an invalid choice should admit the same unpublished Start")
      return
    }
  }

  @Test func aPendingPlanCannotSilentlyRepinAndAnAcceptedRetryKeepsItsChoices() throws {
    let fixture = try Fixture()
    let planID = PlannedCook.ID()
    let selection = PlannedCookSelection(recipeID: fixture.parent.id, revisionID: fixture.parent.revision.id)
    let initial = try fixture.plans.create(id: planID, selection: selection)
    let frozen = PlannedCookStartSelection(plan: initial)
    let sessionID = CookingSession.ID()
    let operationID = PlannedCookOperation.ID()
    let time = Date(timeIntervalSince1970: 1_000)
    #expect(throws: RecipeComponentError.self) {
      try fixture.plans.startCooking(
        planID, sessionID: sessionID, operationID: operationID, startedAt: time, expectedSelection: frozen
      )
    }
    let repin = try fixture.repinWithChoices(planID)
    #expect(throws: PlannedCookError.startSelectionChanged) {
      try fixture.plans.startCooking(
        planID, sessionID: sessionID, operationID: operationID, startedAt: time,
        componentWorkingRatios: fixture.choices(), expectedSelection: frozen
      )
    }
    #expect(try fixture.cooking.session(id: sessionID) == nil)
    let revised = PlannedCookStartSelection(plan: repin.plan)
    let changed = try fixture.plans.change(.chooseAlternative(repin.group, repin.option), in: planID)
    #expect(throws: PlannedCookError.startSelectionChanged) {
      try fixture.plans.startCooking(
        planID, sessionID: sessionID, operationID: operationID, startedAt: time,
        componentWorkingRatios: fixture.choices(), expectedSelection: revised
      )
    }
    let confirmed = PlannedCookStartSelection(plan: changed)
    let freshID = CookingSession.ID()
    let freshOperation = PlannedCookOperation.ID()
    let ratios = fixture.choices()
    let result = try fixture.plans.startCooking(
      planID, sessionID: freshID, operationID: freshOperation, startedAt: time,
      componentWorkingRatios: ratios, expectedSelection: confirmed
    )
    #expect(result.sessionIDs == [freshID])
    try fixture.expectTwoChoices(in: freshID, expected: confirmed.alternatives)
    #expect(try fixture.plans.startCooking(
      planID, sessionID: freshID, operationID: freshOperation, startedAt: time,
      componentWorkingRatios: ratios, expectedSelection: confirmed
    ) == result)
    #expect(throws: PlannedCookError.operationIdentityCollision) {
      try fixture.plans.startCooking(
        planID, sessionID: freshID, operationID: freshOperation, startedAt: time,
        componentWorkingRatios: [], expectedSelection: confirmed
      )
    }
  }
}

private extension SessionComponentWorkingRatioTests {
  struct Repin {
    let plan: PlannedCook
    let group: IngredientAlternative.ID
    let option: RecipeIngredient.ID
  }

  @MainActor struct Fixture {
    let kitchen = Kitchen(name: "Test")
    let recipes: CoreDataRecipeRepository
    let cooking: CookingSessions
    let plans: PlannedCooks
    let parent: StoredRecipe
    let links: [RecipeComponentLink]
    let nestedLink: RecipeComponentLink?

    init(includeNested: Bool = false) throws {
      let container = try KitchenMemorySchema.makeContainer(inMemory: true)
      recipes = CoreDataRecipeRepository(modelContainer: container)
      cooking = CookingSessions(kitchenID: kitchen.id, recipeRepository: recipes,
        sessionRepository: CoreDataCookingSessionRepository(modelContainer: container))
      plans = PlannedCooks(kitchenID: kitchen.id, recipeRepository: recipes,
        repository: CoreDataPlannedCookRepository(modelContainer: container))
      try recipes.save(kitchen)
      let library = RecipeLibrary(kitchenID: kitchen.id, repository: recipes, samples: NoSamples(),
        importer: RecipeImportService(), sampleFolderName: "Samples", sampleTagName: "Samples")
      let amount = QuantityExpression(kind: .exact, lowerBound: .init(numerator: 1))
      let ingredient = RecipeIngredient(
        originalText: "4 carrots", quantity: .init(kind: .exact, lowerBound: .init(numerator: 4)),
        ingredientText: "carrots"
      )
      let nestedLinks: [RecipeComponentLink]
      if includeNested {
        let spice = try library.create(from: .init(title: "Spice"))
        let pin = RecipeComponentLink(recipeID: spice.id, revisionID: spice.revision.id,
                                     quantity: .init(originalText: "Season to taste"))
        nestedLinks = [pin]
      } else {
        nestedLinks = []
      }
      nestedLink = nestedLinks.first
      let component = try library.create(from: .init(
        title: "Sauce", recipeYield: .init(quantity: amount, unitText: "cup", originalText: "1 cup"),
        ingredientSections: [.init(ingredients: [ingredient])], components: nestedLinks
      ))
      links = (0..<2).map { _ in
        RecipeComponentLink(recipeID: component.id, revisionID: component.revision.id,
          quantity: .init(originalText: "Enough for the dish"))
      }
      parent = try library.create(from: .init(
        title: "Sauce two ways", recipeYield: .init(quantity: amount, unitText: "dish", originalText: "1 dish"),
        components: links
      ))
    }

    func repinWithChoices(_ id: PlannedCook.ID) throws -> Repin {
      let group = IngredientAlternative.ID()
      let first = RecipeIngredient(originalText: "Carrots", alternative: .init(groupID: group, isDefault: true))
      let second = RecipeIngredient(originalText: "Celery", alternative: .init(groupID: group))
      let garnish = IngredientAlternative.ID()
      let third = RecipeIngredient(originalText: "Dill", alternative: .init(groupID: garnish, isDefault: true))
      let fourth = RecipeIngredient(originalText: "Parsley", alternative: .init(groupID: garnish))
      var draft = RecipeDraft(revision: parent.revision)
      draft.title = "Updated sauce choices"
      draft.ingredientSections = [.init(ingredients: [first, second, third, fourth])]
      let updated = try RecipeEditor(repository: recipes).revise(recipeID: parent.id, from: draft)
      let plan = try plans.updateRequirements(.init(recipeID: updated.id, revisionID: updated.revision.id), in: id)
      return Repin(plan: plan, group: group, option: second.id)
    }

    func expectTwoChoices(in id: CookingSession.ID, expected: [IngredientAlternativeSelection]) throws {
      guard case let .session(cook)? = try cooking.session(id: id) else {
        Issue.record("Plan acceptance must publish the Session with both frozen options")
        return
      }
      #expect(cook.workingScale?.alternativeSelections == expected)
      #expect(expected.count == 2)
    }

    func intention(
      id: CookingSession.ID, time: Date, choices: [RecipeComponentWorkingRatio]? = nil
    ) -> StartCookingSessionIntention {
      .init(sessionID: id, recipeID: parent.id, recipeRevisionID: parent.revision.id,
            startedAt: time, componentWorkingRatios: choices)
    }

    func choices() -> [RecipeComponentWorkingRatio] {
      [
        .init(path: [links[0].id], multiplier: .init(numerator: 3)),
        .init(path: [links[1].id], multiplier: .init(numerator: 2)),
      ]
    }
  }

  struct NoSamples: SampleRecipeProviding {
    func recipes(in kitchenID: Kitchen.ID) throws -> [StoredRecipe] { [] }
  }
}
