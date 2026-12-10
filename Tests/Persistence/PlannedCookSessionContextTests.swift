// Kitchen Memory
// Copyright © 2026 the Kitchen Memory contributors.
// SPDX-License-Identifier: MIT

import Foundation
import KitchenKit
import Testing

@MainActor
struct PlannedCookSessionContextTests {
  @Test func sessionContextFollowsItsExactOriginalPlanAndReportsUnavailableEvidence() throws {
    let fixture = try PlannedCookSynchronizationTests.Fixture()
    let origin = try fixture.device()
    let peer = try fixture.device()
    _ = try origin.plans.create(id: .init(), selection: fixture.selection)
    let plan = try origin.plans.create(id: .init(), selection: fixture.selection)
    let sessionID = CookingSession.ID()
    let startID = PlannedCookOperation.ID()
    try origin.plans.startCooking(plan.id, sessionID: sessionID, operationID: startID)
    #expect(try origin.plans.originalPlan(for: sessionID) == .available(plan.id))

    let standalone = CookingSession.ID()
    let sessions = CookingSessions(kitchenID: fixture.kitchen.id, recipeRepository: origin.recipes,
                                   sessionRepository: origin.sessions)
    _ = try sessions.start(.init(sessionID: standalone, recipeID: fixture.revision.recipeID,
                                recipeRevisionID: fixture.revision.id, startedAt: Date()))
    #expect(try origin.plans.originalPlan(for: standalone) == nil)

    try origin.sync(plan.id, to: peer, ids: [startID])
    #expect(try peer.plans.originalPlan(for: sessionID) == .unavailable)
    try origin.sync(plan.id, to: peer)
    #expect(try peer.plans.originalPlan(for: sessionID) == .available(plan.id))

    try origin.plans.change(.delete, in: plan.id)
    #expect(try origin.plans.originalPlan(for: sessionID) == .unavailable)
    #expect(try origin.sessions.session(id: sessionID) != nil)
  }
}
