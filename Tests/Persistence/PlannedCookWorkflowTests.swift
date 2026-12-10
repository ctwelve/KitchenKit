// Kitchen Memory
// Copyright © 2026 the Kitchen Memory contributors.
// SPDX-License-Identifier: MIT

import Foundation
import KitchenKit
import Testing
import UndoKit

@MainActor
struct PlannedCookWorkflowTests {
  @Test func planningShoppingAndFinishedCookingKeepTheirIndependentEvidence() async throws {
    let fixture = try HistoryFixture(draft: soup)
    defer { fixture.removeFiles() }
    let service = PlannedCooks(kitchenID: fixture.kitchenID, recipeRepository: fixture.recipes,
                               repository: CoreDataPlannedCookRepository(modelContainer: fixture.container))
    let recipe = try #require(try fixture.recipes.recipe(id: fixture.recipeID))
    let onion = try #require(recipe.revision.ingredientSections.first?.ingredients.first?.id)
    let salt = try #require(recipe.revision.ingredientSections.first?.ingredients.last?.id)
    let history = RecipeOrganizationHistory(repository: fixture.repository, plannedCooks: service)
    try await history.open(scope: fixture.scope, historyURL: fixture.historyURL)

    let id = PlannedCook.ID()
    let base = PlannedCookSelection(recipeID: recipe.id, revisionID: recipe.revision.id)
    try await accept(history.plan(.create(id, base, nil)))
    try await accept(history.plan(.change(id, .readiness(salt, .skip))))
    try await accept(history.plan(.change(id, .readiness(onion, .needToBuy(.requirement)))))
    try await accept(history.plan(.change(id, .purchase(onion, .partial(measure(1))))))
    #expect(try service.plan(id: id)?.shopping.first?.outstanding == .exact(measure(3)))

    let doubled = PlannedCookSelection(
      recipeID: recipe.id, revisionID: recipe.revision.id,
      yield: .scaled(base: .init(numerator: 2), desired: .init(numerator: 4))
    )
    try await accept(history.plan(.requirements(id, doubled)))
    #expect(try service.plan(id: id)?.ingredients.first?.decision == .unchecked)
    try await accept(history.undo())
    #expect(try service.plan(id: id)?.shopping.first?.outstanding == .exact(measure(3)))
    try await accept(history.redo())
    try await accept(history.plan(.change(id, .readiness(onion, .needToBuy(.requirement)))))
    #expect(try service.plan(id: id)?.shopping.first?.outstanding == .exact(measure(7)))
    let purchase = try #require(try service.plan(id: id)?.purchases.first?.id)
    try await accept(history.plan(.change(id, .correctPurchase(purchase, replacement: .partial(measure(2))))))
    try await accept(history.undo())
    #expect(try service.plan(id: id)?.shopping.first?.outstanding == .exact(measure(7)))
    try await accept(history.redo())

    let finished = try startAndFinish(id, service: service, in: fixture)
    #expect(try service.plan(id: id)?.shopping.first?.outstanding == .exact(measure(6)))
    try await accept(history.plan(.change(id, .purchase(onion, .bought))))
    #expect(try service.plan(id: id)?.shopping.isEmpty == true)
    try await accept(history.undo())
    #expect(try service.plan(id: id)?.shopping.first?.outstanding == .exact(measure(6)))
    try await accept(history.redo())

    let repeatID = PlannedCook.ID()
    try await accept(history.plan(.planAgain(source: id, id: repeatID)))
    let repeated = try #require(try service.plan(id: repeatID))
    #expect(repeated.requirements.selection == doubled)
    #expect(repeated.ingredients.allSatisfy { $0.decision == .unchecked })
    #expect(repeated.purchases.isEmpty && repeated.sessionLinks.isEmpty)
    let sessions = CoreDataCookingSessionRepository(modelContainer: fixture.container)
    #expect(try sessions.session(id: finished.id) == .session(finished))
    await history.close()
  }

  private var soup: RecipeDraft {
    RecipeDraft(title: "Soup", recipeYield: .init(quantity: .init(kind: .exact, lowerBound: .init(numerator: 2)),
                                                  originalText: "2 plates"),
      ingredientSections: [.init(ingredients: [
        .init(originalText: "4 onions", quantity: .init(kind: .exact, lowerBound: .init(numerator: 4)),
              ingredientText: "onions"),
        .init(originalText: "salt", scalingBehavior: .fixed),
      ]),
      ])
  }

  private func measure(_ numerator: Int) -> PlannedCookMeasure {
    .init(quantity: .init(numerator: numerator))
  }

  private func accept(_ result: HistorySubmissionResult) throws {
    guard case .accepted = result else { throw UnexpectedHistoryResult(result: result) }
  }

  private struct UnexpectedHistoryResult: Error {
    let result: HistorySubmissionResult
  }

  private func startAndFinish(
    _ id: PlannedCook.ID, service: PlannedCooks, in fixture: HistoryFixture
  ) throws -> CookingSessionProjection {
    let planned = try service.startCooking(id)
    let sessionID = try #require(planned.sessionIDs.first)
    let sessions = CookingSessions(kitchenID: fixture.kitchenID, recipeRepository: fixture.recipes,
      sessionRepository: CoreDataCookingSessionRepository(modelContainer: fixture.container))
    let result = try sessions.perform(.finish(FinishCookingSessionIntention(
      closureID: .init(), sessionID: sessionID, finishedAt: Date(), hasMeaningfulDraft: false
    )))
    guard case let .accepted(session) = result else { throw PlannedCookError.planUnavailable }
    #expect(session.lifecycle == .finished)
    #expect(session.progress.isEmpty)
    return session
  }
}
