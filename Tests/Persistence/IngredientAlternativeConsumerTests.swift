// Kitchen Memory
// Copyright © 2026 the Kitchen Memory contributors.
// SPDX-License-Identifier: MIT

import Foundation
import KitchenKit
import CoreData
import Testing
import UndoKit

@MainActor
struct IngredientAlternativeConsumerTests {
  @Test func switchingAPlanUsesTheNewAuthoredAmountAndRetainsOldPurchases() throws {
    let fixture = try AlternativeConsumerFixture()
    defer { fixture.base.removeFiles() }
    let planID = PlannedCook.ID()
    let plan = try fixture.plans.create(id: planID, selection: fixture.selection)
    #expect(plan.alternatives.first?.selectedOptionID == fixture.first.id)
    try fixture.plans.change(.readiness(fixture.first.id, .needToBuy(.requirement)), in: planID)
    try fixture.plans.change(.purchase(fixture.first.id, .partial(.init(quantity: .init(numerator: 1)))), in: planID)
    let remaining = try fixture.plans.plan(id: planID)?.shopping.first?.outstanding
    #expect(remaining == .exact(.init(quantity: .init(numerator: 1))))

    let changed = try fixture.plans.change(.chooseAlternative(fixture.group, fixture.second.id), in: planID)
    #expect(changed.alternatives.first?.selectedOptionID == fixture.second.id)
    #expect(changed.shopping.isEmpty)
    #expect(changed.purchases.first?.ingredient.id == fixture.first.id)
    #expect(changed.ingredients.first?.previousChoices.first?.decision == .needToBuy(.requirement))
    let selected = try fixture.plans.change(.readiness(fixture.second.id, .needToBuy(.requirement)), in: planID)
    #expect(selected.shopping.first?.outstanding == .exact(.init(quantity: .init(numerator: 7))))
  }
}

@MainActor
struct AlternativeConsumerFixture {
  let base: HistoryFixture
  let plans: PlannedCooks
  let group: IngredientAlternative.ID
  let first: RecipeIngredient
  let second: RecipeIngredient
  let selection: PlannedCookSelection

  init(hasDefault: Bool = true, additionalIngredients: [RecipeIngredient] = []) throws {
    group = .init()
    first = RecipeIngredient(originalText: "2 limes", quantity: .init(kind: .exact, lowerBound: .init(numerator: 2)),
      ingredientText: "limes", alternative: .init(groupID: group, isDefault: hasDefault))
    second = RecipeIngredient(originalText: "7 lemons", quantity: .init(kind: .exact, lowerBound: .init(numerator: 7)),
      ingredientText: "lemons", scalingBehavior: .fixed, alternative: .init(groupID: group))
    let yield = RecipeYield(quantity: .init(kind: .exact, lowerBound: .init(numerator: 2)), originalText: "2 bowls")
    let ingredients = [first, second] + additionalIngredients
    let draft = RecipeDraft(title: "Soup", recipeYield: yield, ingredientSections: [.init(ingredients: ingredients)])
    base = try HistoryFixture(draft: draft)
    let recipe = try #require(try base.recipes.recipe(id: base.recipeID))
    selection = .init(recipeID: recipe.id, revisionID: recipe.revision.id)
    plans = PlannedCooks(kitchenID: base.kitchenID, recipeRepository: base.recipes,
                         repository: CoreDataPlannedCookRepository(modelContainer: base.container))
  }
}

extension IngredientAlternativeConsumerTests {
  @Test func handoffAndSessionSwitchDoNotRewriteProgressOrPerOptionAmounts() throws {
    let fixture = try AlternativeConsumerFixture()
    defer { fixture.base.removeFiles() }
    let selection = PlannedCookSelection(recipeID: fixture.selection.recipeID, revisionID: fixture.selection.revisionID,
      yield: .scaled(base: .init(numerator: 2), desired: .init(numerator: 4)))
    let plan = try fixture.plans.create(id: .init(), selection: selection)
    _ = try fixture.plans.change(.chooseAlternative(fixture.group, fixture.second.id), in: plan.id)
    let sessionID = CookingSession.ID()
    _ = try fixture.plans.startCooking(plan.id, sessionID: sessionID)
    let sessions = CookingSessions(kitchenID: fixture.base.kitchenID, recipeRepository: fixture.base.recipes,
      sessionRepository: CoreDataCookingSessionRepository(modelContainer: fixture.base.container))
    let started = try session(sessionID, from: sessions)
    #expect(started.alternatives.first?.selectedOptionID == fixture.second.id)
    let ingredients = started.snapshot.ingredientSections.flatMap(\.ingredients)
    let limes = try #require(ingredients.first)
    let lemons = try #require(ingredients.last)
    #expect(started.workingScale?.quantities.first { $0.ingredientID == limes.id }?.quantity.lowerBound?.numerator == 4)
    let lemonAmount = started.workingScale?.quantities.first { $0.ingredientID == lemons.id }?.quantity.lowerBound
    #expect(lemonAmount?.numerator == 7)

    _ = try sessions.perform(.progress(.init(id: .init(), sessionID: sessionID, authoredAt: Date()),
      .init(target: .ingredient(lemons.id), state: .ingredient(.accounted))))
    let accounted = try session(sessionID, from: sessions)
    let proposed = try #require(accounted.workingScale(choosing: fixture.first.id, in: fixture.group))
    let change = SessionFactIntention(id: .init(), sessionID: sessionID, authoredAt: Date())
    _ = try sessions.perform(.replaceWorkingScale(change, proposed))
    let switched = try session(sessionID, from: sessions)
    #expect(switched.alternatives.first?.selectedOptionID == fixture.first.id)
    #expect(switched.workingScale?.quantities == started.workingScale?.quantities)
    #expect(switched.progress == accounted.progress)
    #expect(switched.alternativeMismatches.map(\.id) == [lemons.id])

    _ = try sessions.perform(.finish(.init(closureID: .init(), sessionID: sessionID,
                                           finishedAt: Date(), hasMeaningfulDraft: false)))
    let continuationID = CookingSession.ID()
    _ = try sessions.perform(.continueSession(.init(sessionID: continuationID, sourceSessionID: sessionID,
                                                    startedAt: Date())))
    let continuation = try session(continuationID, from: sessions)
    #expect(continuation.alternatives.first?.selectedOptionID == fixture.first.id)
    #expect(continuation.alternativeMismatches.map(\.value.id) == [fixture.second.id])
  }

  private func session(_ id: CookingSession.ID, from service: CookingSessions) throws -> CookingSessionProjection {
    guard case let .session(value)? = try service.session(id: id)
    else { throw CookingSessionLogicError.sessionReadFailed }
    return value
  }
}

extension IngredientAlternativeConsumerTests {
  @Test func planAndSessionChoiceHistoryNeverRewritesTheOtherOwner() async throws {
    let fixture = try AlternativeConsumerFixture()
    defer { fixture.base.removeFiles() }
    let planID = PlannedCook.ID()
    _ = try fixture.plans.create(id: planID, selection: fixture.selection)
    let history = RecipeOrganizationHistory(
      repository: fixture.base.repository, plannedCooks: fixture.plans
    )
    try await history.open(scope: fixture.base.scope, historyURL: fixture.base.historyURL)
    let planChoice = PlannedCookChange.chooseAlternative(fixture.group, fixture.second.id)
    #expect(accepted(try await history.plan(.change(planID, planChoice))))
    let sessionID = CookingSession.ID()
    _ = try fixture.plans.startCooking(planID, sessionID: sessionID)
    let repository = CoreDataCookingSessionRepository(modelContainer: fixture.base.container)
    let sessions = CookingSessions(kitchenID: fixture.base.kitchenID, recipeRepository: fixture.base.recipes,
                                   sessionRepository: repository)
    let prior = try session(sessionID, from: sessions)
    let changed = try #require(prior.workingScale(choosing: fixture.first.id, in: fixture.group))
    #expect(accepted(try await history.scale(sessionID, to: changed)))
    let selected = try session(sessionID, from: sessions)
    #expect(selected.alternatives.first?.selectedOptionID == fixture.first.id)
    let unchanged = try #require(selected.workingScale(choosing: fixture.first.id, in: fixture.group))
    #expect(unchanged == selected.workingScale)
    #expect(try await history.scale(sessionID, to: unchanged) == .rejected)
    await history.close()

    let restored = RecipeOrganizationHistory(
      repository: fixture.base.repository, plannedCooks: fixture.plans
    )
    try await restored.open(scope: fixture.base.scope, historyURL: fixture.base.historyURL)
    #expect(accepted(await restored.undo()))
    #expect(try session(sessionID, from: sessions).alternatives.first?.selectedOptionID == fixture.second.id)
    #expect(accepted(await restored.undo()))
    #expect(try fixture.plans.plan(id: planID)?.alternatives.first?.selectedOptionID == fixture.first.id)
    #expect(try session(sessionID, from: sessions).alternatives.first?.selectedOptionID == fixture.second.id)
    #expect(accepted(await restored.redo()))
    #expect(accepted(await restored.redo()))
    #expect(try session(sessionID, from: sessions).alternatives.first?.selectedOptionID == fixture.first.id)
    await restored.close()
  }

  @Test func undecidedGroupDoesNotBlockCookingAndASoleSurvivorBecomesOrdinary() throws {
    let fixture = try AlternativeConsumerFixture(hasDefault: false)
    defer { fixture.base.removeFiles() }
    let plan = try fixture.plans.create(id: .init(), selection: fixture.selection)
    #expect(plan.alternatives.first?.selectedOptionID == nil)
    #expect(plan.ingredients.allSatisfy { !$0.participatesInRequirements })
    #expect(plan.shopping.isEmpty)
    let sessionID = CookingSession.ID()
    _ = try fixture.plans.startCooking(plan.id, sessionID: sessionID)
    let sessions = CookingSessions(kitchenID: fixture.base.kitchenID, recipeRepository: fixture.base.recipes,
      sessionRepository: CoreDataCookingSessionRepository(modelContainer: fixture.base.container))
    #expect(try session(sessionID, from: sessions).alternatives.first?.selectedOptionID == nil)
    _ = try sessions.perform(.finish(.init(closureID: .init(), sessionID: sessionID, finishedAt: Date(),
                                           hasMeaningfulDraft: false)))
    #expect(try session(sessionID, from: sessions).lifecycle == .finished)

    let recipe = try #require(try fixture.base.recipes.recipe(id: fixture.base.recipeID))
    var draft = RecipeDraft(revision: recipe.revision)
    draft.ingredientSections[0].ingredients.removeFirst()
    let later = try RecipeEditor(repository: fixture.base.recipes).revise(recipeID: recipe.id, from: draft)
    let updated = try fixture.plans.updateRequirements(.init(recipeID: later.id, revisionID: later.revision.id),
                                                        in: plan.id)
    #expect(updated.alternatives.isEmpty)
    #expect(updated.ingredients.first?.participatesInRequirements == true)
    let bought = try fixture.plans.change(.readiness(fixture.second.id, .needToBuy(.requirement)), in: plan.id)
    #expect(bought.shopping.first?.id == fixture.second.id)
  }

  private func accepted(_ result: HistorySubmissionResult) -> Bool {
    if case .accepted = result { return true }
    return false
  }
}

extension IngredientAlternativeConsumerTests {
  @Test func selectingOneGroupNeverResolvesAnUnrelatedConflictingGroup() throws {
    let groupID = IngredientAlternative.ID()
    let third = RecipeIngredient(originalText: "Miso", alternative: .init(groupID: groupID))
    let fourth = RecipeIngredient(originalText: "Salt", alternative: .init(groupID: groupID))
    let fixture = try AlternativeConsumerFixture(hasDefault: false, additionalIngredients: [third, fourth])
    defer { fixture.base.removeFiles() }
    let peers = try AlternativeSessionPeers(fixture)
    let baseline = try #require(try peers.current().workingScale)
    let left = baseline.replacingAlternativeSelections(with: [
      .init(groupID: fixture.group, optionID: fixture.first.id), .init(groupID: groupID, optionID: third.id),
    ])
    let right = baseline.replacingAlternativeSelections(with: [
      .init(groupID: fixture.group, optionID: fixture.second.id), .init(groupID: groupID, optionID: fourth.id),
    ])
    let conflicted = try peers.conflict(left, right)
    #expect(conflicted.alternatives.filter(\.hasCompetingChoices).count == 2)
    #expect(!conflicted.canChooseAlternative(in: fixture.group))
    #expect(conflicted.workingScale(choosing: fixture.first.id, in: fixture.group) == nil)
    #expect(conflicted.workingScale(choosing: fourth.id, in: groupID) == nil)
    #expect(conflicted.workingScale(retainingChoicesWith: baseline) == nil)
    #expect(try peers.factCount() == 2)

    let frontier = try #require(conflicted.alternativeResolutionFrontier)
    #expect(conflicted.workingScale(keeping: baseline, from: frontier) == nil)
    let keepRight = try #require(conflicted.workingScale(keeping: right, from: frontier))
    let ids = conflicted.workingScaleConflictIDs
    let resolve = peers.intention(observing: ids)
    let stale = peers.intention(observing: [try #require(ids.first)])
    let partial = left.replacingAlternativeSelections(with: [.init(groupID: fixture.group, optionID: fixture.first.id)])
    #expect(throws: CookingSessionLogicError.invalidIntention) { try peers.submit(partial, resolve) }
    #expect(throws: CookingSessionLogicError.invalidIntention) { try peers.submit(right, peers.intention()) }
    #expect(try peers.submit(right, stale) == .attention(.workingScaleConsentChanged))
    #expect(try peers.factCount() == 2)

    _ = try peers.submit(keepRight, resolve)
    _ = try peers.submit(keepRight, resolve)
    let resolved = try peers.current()
    #expect(resolved.workingScale == right)
    #expect(resolved.alternatives.first { $0.id == fixture.group }?.selectedOptionID == fixture.second.id)
    #expect(resolved.alternatives.first { $0.id == groupID }?.selectedOptionID == fourth.id)
    #expect(resolved.alternativeResolutionFrontier == nil)
    #expect(try peers.factCount() == 3)
  }

  @Test func sameAmountCompetingSessionChoicesRemainVisibleUntilAnExplicitSelection() throws {
    let fixture = try AlternativeConsumerFixture(hasDefault: false)
    defer { fixture.base.removeFiles() }
    let peers = try AlternativeSessionPeers(fixture)
    let started = try peers.current()
    let left = try #require(started.workingScale(choosing: fixture.first.id, in: fixture.group))
    let right = try #require(started.workingScale(choosing: fixture.second.id, in: fixture.group))
    let conflicted = try peers.conflict(left, right)
    #expect(conflicted.alternatives.first?.hasCompetingChoices == true)
    #expect(conflicted.alternatives.first?.selectedOptionID == nil)
    #expect(conflicted.alternativeResolutionFrontier == nil)
    let selected = try #require(conflicted.workingScale(choosing: fixture.second.id, in: fixture.group))
    #expect(selected.quantities == left.quantities)
    let resolution = peers.intention(observing: conflicted.workingScaleConflictIDs)
    #expect(throws: CookingSessionLogicError.invalidIntention) {
      try peers.submit(selected.replacingAlternativeSelections(with: nil), resolution)
    }
    _ = try peers.submit(selected, resolution)
    let resolved = try peers.current()
    #expect(resolved.alternatives.first?.selectedOptionID == fixture.second.id)
    #expect(resolved.progress.isEmpty)
    #expect(try peers.factCount() == 3)
  }

  @Test(arguments: [false, true]) func amountConflictsPreserveOrExplicitlyResolveChoices(choicesDiffer: Bool) throws {
    let fixture = try AlternativeConsumerFixture()
    defer { fixture.base.removeFiles() }
    let peers = try AlternativeSessionPeers(fixture)
    let started = try peers.current()
    let left = try #require(started.workingScale(choosing: fixture.second.id, in: fixture.group))
    let scale = try #require(RecipeScale(baseYield: .init(numerator: 2), workingYield: .init(numerator: 4)))
    let proposedAmounts = try #require(started.workingScale(replacingAmountsWith: scale))
    let rightOption = choicesDiffer ? fixture.first.id : fixture.second.id
    let right = proposedAmounts.replacingAlternativeSelections(with: [
      .init(groupID: fixture.group, optionID: rightOption),
    ])
    let conflicted = try peers.conflict(left, right)
    #expect(!conflicted.canChooseAlternative(in: fixture.group))
    let replacement: SessionWorkingScale
    if choicesDiffer {
      let frontier = try #require(conflicted.alternativeResolutionFrontier)
      #expect(conflicted.workingScale(replacingAmountsWith: scale) == nil)
      replacement = try #require(conflicted.workingScale(keeping: right, from: frontier))
    } else {
      #expect(conflicted.alternativeResolutionFrontier == nil)
      replacement = try #require(conflicted.workingScale(replacingAmountsWith: scale))
    }
    #expect(replacement == right)
    _ = try peers.submit(replacement, peers.intention(observing: conflicted.workingScaleConflictIDs))
    let resolved = try peers.current()
    #expect(resolved.alternatives.first?.selectedOptionID == rightOption)
    #expect(resolved.workingScale?.quantities == proposedAmounts.quantities)
  }
}

@MainActor
private struct AlternativeSessionPeers {
  private let id = CookingSession.ID()
  private let origin: CoreDataCookingSessionRepository
  private let peer: CoreDataCookingSessionRepository
  private let main: CookingSessions
  private let other: CookingSessions

  init(_ fixture: AlternativeConsumerFixture) throws {
    origin = CoreDataCookingSessionRepository(modelContainer: fixture.base.container)
    peer = try CoreDataCookingSessionRepository(modelContainer: KitchenMemorySchema.makeContainer(inMemory: true))
    main = CookingSessions(kitchenID: fixture.base.kitchenID, recipeRepository: fixture.base.recipes,
                           sessionRepository: origin)
    other = CookingSessions(kitchenID: fixture.base.kitchenID, recipeRepository: fixture.base.recipes,
                            sessionRepository: peer)
    _ = try main.start(.init(sessionID: id, recipeID: fixture.selection.recipeID,
                             recipeRevisionID: fixture.selection.revisionID, startedAt: Date()))
    let root = try #require(try origin.evidence(id: id)?.roots.first)
    try peer.append(.start(root))
  }

  func intention(observing conflict: [SessionFact.ID]? = nil) -> SessionFactIntention {
    .init(id: .init(), sessionID: id, authoredAt: Date(), observedWorkingScaleConflict: conflict)
  }

  func submit(_ scale: SessionWorkingScale, _ intention: SessionFactIntention) throws -> CookingSessionCommandResult {
    try main.perform(.replaceWorkingScale(intention, scale))
  }

  func current() throws -> CookingSessionProjection {
    guard case let .session(value)? = try main.session(id: id) else { throw CookingSessionLogicError.sessionReadFailed }
    return value
  }

  func conflict(_ left: SessionWorkingScale, _ right: SessionWorkingScale) throws -> CookingSessionProjection {
    _ = try submit(left, intention())
    _ = try other.perform(.replaceWorkingScale(intention(), right))
    try origin.append(.activity(try #require(try peer.evidence(id: id)?.facts.first)))
    origin.refreshFromPersistentStore()
    return try current()
  }

  func factCount() throws -> Int? { try origin.evidence(id: id)?.facts.count }
}
