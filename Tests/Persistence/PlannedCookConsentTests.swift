// Kitchen Memory
// Copyright © 2026 the Kitchen Memory contributors.
// SPDX-License-Identifier: MIT

import KitchenKit
import Testing
import UndoKit

@MainActor
struct PlannedCookConsentTests {
  @Test func boughtDoesNotSatisfyARequestChangedSinceItWasShown() async throws {
    let fixture = try HistoryFixture(draft: RecipeDraft(title: "Soup", ingredientLines: ["onions"]))
    defer { fixture.removeFiles() }
    let service = PlannedCooks(
      kitchenID: fixture.kitchenID, recipeRepository: fixture.recipes,
      repository: CoreDataPlannedCookRepository(modelContainer: fixture.container)
    )
    let recipe = try #require(try fixture.recipes.recipe(id: fixture.recipeID))
    let plan = try service.create(id: .init(), selection: .init(recipeID: recipe.id, revisionID: recipe.revision.id))
    let row = try #require(plan.ingredients.first?.id)
    let displayed = try service.change(.readiness(row, .needToBuy(.wording("one bag"))), in: plan.id)
    let request = try #require(displayed.shopping.first)
    #expect(request.outstanding == .wording("one bag"))
    let bought = PlannedCookHistoryCommand.purchase(plan.id, request: request, kind: .bought)
    let history = RecipeOrganizationHistory(repository: fixture.repository, plannedCooks: service)
    try await history.open(scope: fixture.scope, historyURL: fixture.historyURL)

    try service.change(.readiness(row, .needToBuy(.wording("three bags"))), in: plan.id)
    let result = try await history.plan(bought)
    #expect(result == .rejected)
    let changed = try #require(try service.plan(id: plan.id))
    #expect(changed.shopping.first?.outstanding == .wording("three bags"))
    #expect(changed.purchases.isEmpty)
    await history.close()
  }

  @Test(arguments: [false, true])
  func unconfirmedDeletionCannotHideANewlyProtectedPlan(linkingSession: Bool) async throws {
    let fixture = try HistoryFixture(draft: RecipeDraft(title: "Soup", ingredientLines: ["onions"]))
    defer { fixture.removeFiles() }
    let service = PlannedCooks(
      kitchenID: fixture.kitchenID, recipeRepository: fixture.recipes,
      repository: CoreDataPlannedCookRepository(modelContainer: fixture.container)
    )
    let recipe = try #require(try fixture.recipes.recipe(id: fixture.recipeID))
    let displayed = try service.create(
      id: .init(), selection: .init(recipeID: recipe.id, revisionID: recipe.revision.id)
    )
    #expect(!displayed.deletionNeedsConfirmation)
    let deletion = PlannedCookHistoryCommand.delete(.init(plan: displayed))
    let history = RecipeOrganizationHistory(repository: fixture.repository, plannedCooks: service)
    try await history.open(scope: fixture.scope, historyURL: fixture.historyURL)

    if linkingSession {
      try service.startCooking(displayed.id)
    } else {
      let row = try #require(displayed.ingredients.first?.id)
      try service.change(.readiness(row, .needToBuy(.wording("one bag"))), in: displayed.id)
      try service.change(.purchase(row, .bought), in: displayed.id)
    }
    #expect(try service.plan(id: displayed.id)?.deletionNeedsConfirmation == true)
    #expect(try await history.plan(deletion) == .rejected)
    #expect(try service.plan(id: displayed.id)?.isDeleted == false)
    await history.close()
  }

  @Test func unrelatedDateChangePreservesPurchaseAndDeletionConsent() async throws {
    let fixture = try HistoryFixture(draft: RecipeDraft(title: "Soup", ingredientLines: ["onions"]))
    defer { fixture.removeFiles() }
    let plans = PlannedCooks(kitchenID: fixture.kitchenID, recipeRepository: fixture.recipes,
      repository: CoreDataPlannedCookRepository(modelContainer: fixture.container))
    let recipe = try #require(try fixture.recipes.recipe(id: fixture.recipeID))
    let plan = try plans.create(id: .init(), selection: .init(recipeID: recipe.id, revisionID: recipe.revision.id))
    let row = try #require(plan.ingredients.first?.id)
    let shopping = try plans.change(.readiness(row, .needToBuy(.wording("one bag"))), in: plan.id)
    let displayed = try #require(shopping.shopping.first)
    let history = RecipeOrganizationHistory(repository: fixture.repository, plannedCooks: plans)
    try await history.open(scope: fixture.scope, historyURL: fixture.historyURL)
    let day = try #require(PlannedCookDay(year: 2026, month: 12, day: 12))
    try plans.change(.date(day), in: plan.id)
    guard case .accepted = try await history.plan(.purchase(plan.id, request: displayed, kind: .bought)) else {
      Issue.record("Changing the Plan day did not change the displayed shopping contribution")
      return
    }
    let purchased = try #require(try plans.plan(id: plan.id))
    #expect(purchased.day == day && purchased.shopping.isEmpty)
    #expect(purchased.purchases.map(\.current) == [.bought])
    let selection = PlannedCookStartSelection(plan: purchased)
    let started = try plans.startCooking(plan.id, expectedSelection: selection)
    #expect(started.sessionLinks.first?.startSelection == selection)
    #expect(selection.alternatives.isEmpty)

    let consent = PlannedCookDeletionConsent(plan: started)
    try plans.change(.date(nil), in: plan.id)
    guard case .accepted = try await history.plan(.delete(consent)) else {
      Issue.record("Changing the Plan day did not change its purchases or Session links")
      return
    }
    let deleted = try #require(try plans.plan(id: plan.id))
    #expect(deleted.isDeleted && deleted.day == nil)
    #expect(deleted.purchases == started.purchases && deleted.sessionLinks == started.sessionLinks)
    await history.close()
  }
}
