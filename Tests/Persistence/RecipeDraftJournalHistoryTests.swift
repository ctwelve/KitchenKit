// Kitchen Memory
// Copyright © 2026 the Kitchen Memory contributors.
// SPDX-License-Identifier: MIT

import Foundation
import KitchenKit
import UndoKit
import XCTest

@MainActor
final class RecipeDraftJournalHistoryTests: XCTestCase {
  func testFailedRecoveryJournalLeavesTheDraftUnchangedAndARepeatCreatesExactlyOneGroup() async throws {
    let subject = try await DraftCommandFixture.open(RecipeDraft(title: "Soup", ingredientLines: ["salt"]))
    defer { subject.removeFiles() }
    let ingredient = try XCTUnwrap(subject.draft.session.ingredientSections.first?.ingredients.first)
    let journal = subject.realStore.historyURL.appendingPathExtension("draft-pending.json")
    try FileManager.default.createDirectory(at: journal, withIntermediateDirectories: false)
    let refused = try await subject.history.editDraft(subject.draft.id, command: .removeIngredient(ingredient.id))
    XCTAssertEqual(refused, .rejected)
    XCTAssertEqual(subject.draft.session.ingredientSections.first?.ingredients, [ingredient])
    XCTAssertEqual(subject.history.session?.snapshot.canUndo, false)

    try FileManager.default.removeItem(at: journal)
    try await subject.edit(.removeIngredient(ingredient.id))
    await subject.undo()
    XCTAssertEqual(subject.draft.session.ingredientSections.first?.ingredients, [ingredient])
    XCTAssertEqual(subject.history.session?.snapshot.canUndo, false)
    await subject.history.close()
  }

  func testUnknownDraftJournalFormatIsNotRecreatedOrReplayedOnOpen() async throws {
    let subject = try await DraftCommandFixture.open(RecipeDraft(title: "Soup", ingredientLines: ["salt"]))
    defer { subject.removeFiles() }
    let ingredient = try XCTUnwrap(subject.draft.session.ingredientSections.first?.ingredients.first)
    try await subject.edit(.removeIngredient(ingredient.id))
    await subject.history.close()
    let journal = subject.realStore.historyURL.appendingPathExtension("draft-pending.json")
    let contents = try Data(contentsOf: journal)
    var envelope = try XCTUnwrap(JSONSerialization.jsonObject(with: contents) as? [String: Any])
    envelope["version"] = 999
    let unrecognized = try JSONSerialization.data(withJSONObject: envelope, options: [.sortedKeys])
    try unrecognized.write(to: journal, options: .atomic)

    do {
      try await subject.history.open(scope: subject.realStore.scope, historyURL: subject.realStore.historyURL)
      XCTFail("An unsupported journal must not be treated as missing evidence")
    } catch let failure as RecipeOrganizationHistoryError {
      XCTAssertEqual(failure, .invalidScope)
    }
    XCTAssertNil(subject.history.session)
    XCTAssertEqual(try Data(contentsOf: journal), unrecognized)
    XCTAssertEqual(try subject.realStore.draftStore.load().first?.session.ingredientSections.first?.ingredients, [])
  }
}
