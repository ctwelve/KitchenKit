// Kitchen Memory
// Copyright © 2026 the Kitchen Memory contributors.
// SPDX-License-Identifier: MIT

import Foundation
import KitchenKit
import Testing

@MainActor
struct PlannedCookSessionHandoffTests {
  @Test func concurrentStartsPreserveBothSessionRootsAndDoNotConfirmPlannedChoices() throws {
    let fixture = try PlannedCookSynchronizationTests.Fixture()
    let first = try fixture.device()
    let second = try fixture.device()
    let planID = PlannedCook.ID()
    let scale = PlannedCookYield.scaled(base: .init(numerator: 2), desired: .init(numerator: 3))
    let selection = PlannedCookSelection(
      recipeID: fixture.revision.recipeID, revisionID: fixture.revision.id, yield: scale
    )
    _ = try first.plans.create(id: planID, selection: selection)
    _ = try first.plans.change(.readiness(fixture.onions.id, .needToBuy(.requirement)), in: planID)
    _ = try first.plans.change(.readiness(fixture.oil.id, .skip), in: planID)
    try first.sync(planID, to: second)
    let left = CookingSession.ID()
    let right = CookingSession.ID()
    let startID = PlannedCookOperation.ID()
    let time = Date(timeIntervalSince1970: 1_800_000_000)
    _ = try first.plans.startCooking(planID, sessionID: left, operationID: startID, startedAt: time)
    _ = try first.plans.startCooking(planID, sessionID: left, operationID: startID, startedAt: time)
    #expect(try first.plans.startCooking(planID).sessionIDs == [left])
    _ = try second.plans.startCooking(planID, sessionID: right)
    try second.sync(planID, to: first)

    let secondRoot = try #require(try second.sessions.evidence(id: right)?.roots.first)
    try first.sessions.append(.start(secondRoot))
    #expect(try first.sessions.sessions(in: fixture.kitchen.id).count == 2)
    let linked = try #require(try first.plans.plan(id: planID))
    #expect(Set(linked.sessionIDs) == [left, right])
    #expect(!linked.shopping.isEmpty)

    guard case let .session(cook)? = try first.sessions.session(id: left) else {
      Issue.record("The linked Session should be readable")
      return
    }
    #expect(try first.sessions.evidence(id: left)?.roots.first?.recipeRevisionID == fixture.revision.id)
    #expect(cook.workingScale?.workingYield?.quantity?.lowerBound == .init(numerator: 3))
    #expect(cook.progress.isEmpty)

    _ = try first.plans.change(.purchase(fixture.onions.id, .bought), in: planID)
    let new = try first.plans.planAgain(from: planID, id: .init())
    #expect(new.requirements.selection == selection)
    #expect(new.ingredients.allSatisfy { $0.decision == .unchecked })
    #expect(new.sessionIDs.isEmpty && new.purchases.isEmpty)
    #expect(try first.sessions.session(id: left) == .session(cook))
  }
}
