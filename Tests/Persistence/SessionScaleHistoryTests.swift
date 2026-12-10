// Kitchen Memory
// Copyright © 2026 the Kitchen Memory contributors.
// SPDX-License-Identifier: MIT

import Foundation
import KitchenKit
import UndoKit
import XCTest

@MainActor
final class SessionScaleHistoryTests: XCTestCase {
  func testUpperYieldBasisRemainsExactAfterReopeningAndRepeatedAbsoluteAdjustment() async throws {
    var draft = RecipeDraft(title: "Soup", ingredientLines: ["2 cups water"], instructionLines: ["Simmer"])
    draft.recipeYield = RecipeYield(quantity: .init(kind: .range,
      lowerBound: .init(numerator: 2), upperBound: .init(numerator: 4)),
      unitText: "bowls", originalText: "2–4 bowls")
    draft.ingredientSections[0].ingredients[0].quantity = .init(kind: .exact, lowerBound: .init(numerator: 2))
    draft.ingredientSections[0].ingredients[0].ingredientText = "water"
    let fixture = try ProgressHistoryFixture(draft: draft)
    defer { fixture.base.removeFiles() }
    let scale = try XCTUnwrap(RecipeScale(baseYield: .init(numerator: 4), workingYield: .init(numerator: 6)))
    let initial = try fixture.session()
    XCTAssertEqual(initial.workingScale?.workingYield, draft.recipeYield)
    let replacement = try XCTUnwrap(initial.workingScale(replacingAmountsWith: scale))
    let history = RecipeOrganizationHistory(repository: fixture.base.repository)
    try await history.open(scope: fixture.base.scope, historyURL: fixture.base.historyURL)
    assertOrganizationHistoryAccepted(try await history.scale(fixture.id, to: replacement))
    await history.close()

    let reopened = try fixture.session()
    XCTAssertEqual(reopened.workingScale, replacement)
    XCTAssertEqual(reopened.workingScale?.workingYield?.quantity,
      .init(kind: .exact, lowerBound: .init(numerator: 6)))
    XCTAssertEqual(reopened.workingScale?.exactScale, .init(numerator: 3, denominator: 2))
    XCTAssertEqual(reopened.workingScale?.quantities.map(\.quantity),
      [.init(kind: .exact, lowerBound: .init(numerator: 3)), ])
    XCTAssertEqual(reopened.workingScale(replacingAmountsWith: scale), replacement)
    XCTAssertEqual(reopened.snapshot, initial.snapshot)
    try await history.open(scope: fixture.base.scope, historyURL: fixture.base.historyURL)
    assertOrganizationHistoryAccepted(await history.undo())
    XCTAssertEqual(try fixture.session().workingScale, initial.workingScale)
    assertOrganizationHistoryAccepted(await history.redo())
    XCTAssertEqual(try fixture.session().workingScale, replacement)
    let facts = try XCTUnwrap(fixture.repository.evidence(id: fixture.id)?.facts)
    XCTAssertEqual(Set(facts.map(\.id)).count, 3)
    await history.close()
    let invalidBasis = try XCTUnwrap(RecipeScale(baseYield: .init(numerator: 3), workingYield: .init(numerator: 6)))
    XCTAssertNil(reopened.workingScale(replacingAmountsWith: invalidBasis))
  }

  func testFactorOnlyAdjustmentPreservesCulinaryContentWithMissingOrTextualYield() throws {
    for yield in [nil, RecipeYield(quantity: .init(kind: .text, text: "one pot"), originalText: "one pot"), ] {
      let draft = factorOnlyDraft(yield: yield)
      let fixture = try ProgressHistoryFixture(draft: draft)
      defer { fixture.base.removeFiles() }
      let started = try fixture.session()
      XCTAssertEqual(started.workingScale?.workingYield, yield)
      let scale = try XCTUnwrap(RecipeScale(baseYield: .init(numerator: 1), workingYield: .init(numerator: 2)))
      let recipe = try XCTUnwrap(fixture.base.recipes.recipe(id: fixture.base.recipeID))
      let invalidStart = StartCookingSessionIntention(sessionID: .init(), recipeID: fixture.base.recipeID,
        recipeRevisionID: recipe.revision.id, startedAt: Date(), workingScale: scale)
      XCTAssertThrowsError(try fixture.sessions.start(invalidStart))
      XCTAssertNil(try fixture.sessions.session(id: invalidStart.sessionID))
      let replacement = try XCTUnwrap(started.workingScale(replacingAmountsWith: scale))
      XCTAssertNil(replacement.workingYield)
      XCTAssertEqual(replacement.exactScale, .init(numerator: 2))
      XCTAssertEqual(replacement.quantities.count, 4)
      let amounts = Dictionary(uniqueKeysWithValues: replacement.quantities.map { ($0.ingredientID, $0.quantity) })
      let rows = started.snapshot.ingredientSections.flatMap(\.ingredients)
      XCTAssertEqual(rows.map { amounts[$0.id] }, [
        .init(kind: .exact, lowerBound: .init(numerator: 4)),
        .init(kind: .exact, lowerBound: .init(numerator: 1)),
        .init(kind: .exact, lowerBound: .init(numerator: 3)),
        .init(kind: .text, text: "to taste"),
        nil,
      ])

      let intention = SessionFactIntention(id: .init(), sessionID: fixture.id, authoredAt: Date())
      guard case let .accepted(adjusted) = try fixture.sessions.perform(.replaceWorkingScale(intention, replacement))
      else {
        XCTFail("A factor-only adjustment must be accepted")
        return
      }
      XCTAssertEqual(adjusted.snapshot, started.snapshot)
      XCTAssertEqual(adjusted.snapshot.instructionSections.first?.steps.first?.value,
        draft.instructionSections.first?.steps.first)
      XCTAssertEqual(adjusted.snapshot.ingredientSections.first?.ingredients.first?.value.unitText, "cans")
      XCTAssertEqual(adjusted.snapshot.ingredientSections.first?.ingredients.first?.value.package,
        draft.ingredientSections.first?.ingredients.first?.package)
      XCTAssertEqual(adjusted.workingScale, replacement)
    }
  }

  func testArithmeticFailurePreservesTheLastAcceptedAmounts() async throws {
    var draft = factorOnlyDraft(yield: nil)
    draft.ingredientSections[0].ingredients[1].scalingBehavior = .linear
    draft.ingredientSections[0].ingredients[1].quantity = .init(kind: .exact,
      lowerBound: .init(numerator: Int.max / 2))
    let fixture = try ProgressHistoryFixture(draft: draft)
    defer { fixture.base.removeFiles() }
    let history = RecipeOrganizationHistory(repository: fixture.base.repository)
    try await history.open(scope: fixture.base.scope, historyURL: fixture.base.historyURL)
    let doubled = try XCTUnwrap(RecipeScale(baseYield: .init(numerator: 1), workingYield: .init(numerator: 2)))
    let replacement = try XCTUnwrap(fixture.session().workingScale(replacingAmountsWith: doubled))
    assertOrganizationHistoryAccepted(try await history.scale(fixture.id, to: replacement))
    let accepted = try fixture.session()
    let overflow = try XCTUnwrap(RecipeScale(baseYield: .init(numerator: 1), workingYield: .init(numerator: 3)))
    XCTAssertNil(accepted.workingScale(replacingAmountsWith: overflow))
    XCTAssertEqual(try fixture.session().workingScale, replacement)
    XCTAssertEqual(try fixture.repository.evidence(id: fixture.id)?.facts.count, 1)
    assertOrganizationHistoryAccepted(await history.undo())
    XCTAssertEqual(try fixture.session().workingScale, accepted.snapshot.initialWorkingScale)
    await history.close()
  }

  private func factorOnlyDraft(yield: RecipeYield?) -> RecipeDraft {
    RecipeDraft(title: "Soup", recipeYield: yield, ingredientSections: [.init(ingredients: [
      .init(originalText: "2 cans beans", quantity: .init(kind: .exact, lowerBound: .init(numerator: 2)),
        unitText: "cans", package: .init(quantity: .init(kind: .exact, lowerBound: .init(numerator: 400)),
          unitText: "g"), ingredientText: "beans"),
      .init(originalText: "1 bay leaf", quantity: .init(kind: .exact, lowerBound: .init(numerator: 1)),
        ingredientText: "bay leaf", scalingBehavior: .fixed),
      .init(originalText: "3 chilies", quantity: .init(kind: .exact, lowerBound: .init(numerator: 3)),
        ingredientText: "chilies", scalingBehavior: .manualReview),
      .init(originalText: "salt to taste", quantity: .init(kind: .text, text: "to taste"), ingredientText: "salt"),
      .init(originalText: "pepper"),
    ]), ], instructionSections: [.init(steps: [
      .init(text: "Bake gently", duration: .init(seconds: 600),
        temperature: .init(value: .init(numerator: 180), unit: .celsius)),
    ]), ])
  }

  func testUndoRestoresCompletePriorScaleAndRedoAppendsFreshFacts() async throws {
    var draft = RecipeDraft(title: "Soup", ingredientLines: ["2 cups water"], instructionLines: ["Simmer"])
    draft.recipeYield = RecipeYield(quantity: QuantityExpression(kind: .exact,
      lowerBound: RationalQuantity(numerator: 2)), unitText: "bowls", originalText: "2 bowls")
    draft.ingredientSections[0].ingredients[0].quantity = QuantityExpression(kind: .exact,
      lowerBound: RationalQuantity(numerator: 2))
    let fixture = try ProgressHistoryFixture(draft: draft)
    defer { fixture.base.removeFiles() }
    let original = try XCTUnwrap(fixture.session().workingScale)
    let replacement = SessionWorkingScale(workingYield: RecipeYield(originalText: "A bigger pot"),
      exactScale: RationalQuantity(numerator: 3, denominator: 2), quantities: [SessionIngredientQuantity(
        ingredientID: original.quantities[0].ingredientID,
        quantity: QuantityExpression(kind: .approximate, lowerBound: RationalQuantity(numerator: 3))),
      ])
    let history = RecipeOrganizationHistory(repository: fixture.base.repository)
    try await history.open(scope: fixture.base.scope, historyURL: fixture.base.historyURL)
    assertOrganizationHistoryAccepted(try await history.scale(fixture.id, to: replacement))
    XCTAssertEqual(try fixture.session().workingScale, replacement)
    assertOrganizationHistoryAccepted(await history.undo())
    XCTAssertEqual(try fixture.session().workingScale, original)
    assertOrganizationHistoryAccepted(await history.redo())
    XCTAssertEqual(try fixture.session().workingScale, replacement)
    XCTAssertEqual(try fixture.repository.evidence(id: fixture.id)?.facts.count, 3)
    XCTAssertEqual(try fixture.session().snapshot.initialWorkingScale, original)
    await history.close()
  }

  func testRepeatedScaleProgressFolderAndTagChangesKeepOneTimelineAndNoOpsKeepRedo() async throws {
    let fixture = try ProgressHistoryFixture()
    defer { fixture.base.removeFiles() }
    let original = try XCTUnwrap(fixture.session().workingScale)
    let double = SessionWorkingScale(exactScale: RationalQuantity(numerator: 2))
    let half = SessionWorkingScale(exactScale: RationalQuantity(numerator: 1, denominator: 2))
    let tag = Tag.ID()
    try fixture.base.repository.accept(fixture.base.repository.load(in: fixture.base.kitchenID).prepare(
      tag: .create(id: tag, name: "Dinner")))
    let history = RecipeOrganizationHistory(repository: fixture.base.repository)
    try await history.open(scope: fixture.base.scope, historyURL: fixture.base.historyURL)
    assertOrganizationHistoryAccepted(try await history.scale(fixture.id, to: double))
    assertOrganizationHistoryAccepted(try await history.progress(fixture.id, to: fixture.completed))
    assertOrganizationHistoryAccepted(try await history.move([fixture.base.recipeID], to: fixture.base.first))
    assertOrganizationHistoryAccepted(try await history.classify([fixture.base.recipeID], tagID: tag, adding: true))
    assertOrganizationHistoryAccepted(try await history.scale(fixture.id, to: half))
    assertOrganizationHistoryAccepted(await history.undo())
    XCTAssertEqual(try fixture.session().workingScale, double)
    let noOp = try await history.scale(fixture.id, to: double)
    XCTAssertEqual(noOp, .rejected)
    XCTAssertTrue(try XCTUnwrap(history.session).status.canRedo)
    assertOrganizationHistoryAccepted(await history.undo())
    assertOrganizationHistoryAccepted(await history.undo())
    XCTAssertNil(try fixture.base.placement())
    assertOrganizationHistoryAccepted(await history.undo())
    XCTAssertEqual(try fixture.progress(), .instruction(.open))
    assertOrganizationHistoryAccepted(await history.undo())
    XCTAssertEqual(try fixture.session().workingScale, original)
    assertOrganizationHistoryAccepted(await history.redo())
    assertOrganizationHistoryAccepted(try await history.scale(fixture.id, to: half))
    XCTAssertFalse(try XCTUnwrap(history.session).status.canRedo)
    await history.close()
  }

  func testScaleHistoryWaitsForOrdinaryWorkAndRejectsUnopenedOrUnadmittedSubmissions() async throws {
    let fixture = try ProgressHistoryFixture()
    defer { fixture.base.removeFiles() }
    var pending = false
    let history = RecipeOrganizationHistory(repository: fixture.base.repository, sessionAdmission: { _ in !pending })
    let double = SessionWorkingScale(exactScale: RationalQuantity(numerator: 2))
    do {
      _ = try await history.scale(fixture.id, to: double)
      XCTFail("Closed history must refuse")
    } catch { XCTAssertEqual(error as? RecipeOrganizationHistoryError, .notOpen) }
    try await history.open(scope: fixture.base.scope, historyURL: fixture.base.historyURL)
    pending = true
    do {
      _ = try await history.scale(fixture.id, to: double)
      XCTFail("Pending work must refuse")
    } catch { XCTAssertEqual(error as? RecipeOrganizationHistoryError, .ineligible) }
    pending = false
    assertOrganizationHistoryAccepted(try await history.scale(fixture.id, to: double))
    pending = true
    XCTAssertTrue(history.sessionDeliveryIsBlocked)
    let refused = await history.undo()
    XCTAssertEqual(refused, .rejected)
    pending = false
    assertOrganizationHistoryAccepted(await history.undo())
    pending = true
    let nativeRefused = await history.session?.redo()
    XCTAssertEqual(nativeRefused, .rejected)
    XCTAssertNil(history.pendingSessionID)
    await history.close()
  }

  func testStopRetiresScaleAndInterleavedFolderHistoryAcrossResumeAndReopen() async throws {
    let fixture = try ProgressHistoryFixture()
    defer { fixture.base.removeFiles() }
    let history = RecipeOrganizationHistory(repository: fixture.base.repository)
    try await history.open(scope: fixture.base.scope, historyURL: fixture.base.historyURL)
    assertOrganizationHistoryAccepted(try await history.scale(fixture.id,
      to: SessionWorkingScale(exactScale: RationalQuantity(numerator: 2))))
    assertOrganizationHistoryAccepted(try await history.move([fixture.base.recipeID], to: fixture.base.first))
    _ = try fixture.sessions.perform(.stop(.init(id: .init(), sessionID: fixture.id, authoredAt: Date())))
    let refused = await history.undo()
    XCTAssertEqual(refused, .rejected)
    XCTAssertEqual(try fixture.base.placement(), fixture.base.first)
    _ = try fixture.sessions.perform(.resume(.init(id: .init(), sessionID: fixture.id, authoredAt: Date())))
    await history.close()
    try await history.open(scope: fixture.base.scope, historyURL: fixture.base.historyURL)
    XCTAssertFalse(try XCTUnwrap(history.session).status.canUndo)
    XCTAssertFalse(try XCTUnwrap(history.session).status.canRedo)
    await history.close()
  }

}

extension ProgressHistoryFixture {
  func session() throws -> CookingSessionProjection {
    guard case let .session(value) = try repository.session(id: id) else {
      throw NSError(domain: "ProgressHistoryFixture", code: 2)
    }
    return value
  }
}
