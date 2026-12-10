// Kitchen Memory
// Copyright © 2026 the Kitchen Memory contributors.
// SPDX-License-Identifier: MIT

import Foundation
import KitchenKit
import Testing

@MainActor
struct SessionAlternativeDefaultEvidenceTests {
  @Test func snapshotWithoutAnyScaleFactStillExposesTheAuthoredOption() throws {
    let fixture = try AlternativeConsumerFixture()
    defer { fixture.base.removeFiles() }
    let repository = CoreDataCookingSessionRepository(modelContainer: fixture.base.container)
    let id = CookingSession.ID()
    let first = SessionIngredient(sourceIngredientID: fixture.first.id, value: fixture.first)
    let second = SessionIngredient(sourceIngredientID: fixture.second.id, value: fixture.second)
    let snapshot = ExecutionSnapshot(title: "Soup", ingredientSections: [
      .init(title: nil, ingredients: [first, second]),
    ])
    let encoded = try ExecutionSnapshotCodec.encode(snapshot)
    try repository.append(.start(.init(id: id, kitchenID: fixture.base.kitchenID,
      recipeID: fixture.selection.recipeID, recipeRevisionID: fixture.selection.revisionID, startedAt: Date(),
      snapshotFormatVersion: encoded.formatVersion, snapshotData: encoded.data, snapshotDigest: encoded.digest)))
    guard case let .session(session)? = try repository.session(id: id) else {
      Issue.record("Retained cooking evidence should expose the authored ingredient choices")
      return
    }
    #expect(session.workingScale == nil)
    #expect(session.alternatives.first?.selectedOptionID == fixture.first.id)
    #expect(session.progress.isEmpty)
  }
}
