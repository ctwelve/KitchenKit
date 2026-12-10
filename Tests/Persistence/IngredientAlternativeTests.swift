// Kitchen Memory
// Copyright © 2026 the Kitchen Memory contributors.
// SPDX-License-Identifier: MIT

import Foundation
import KitchenKit
import UndoKit
import XCTest

@MainActor
final class IngredientAlternativeTests: XCTestCase {
  func testExplicitImportPreservesDistinctOptionsButLeavesOrProseAlone() throws {
    let data = Data("""
    {"@type":"Recipe","name":"Dressing","recipeIngredient":[
      "salt or pepper",
      {"@type":"IngredientAlternatives","oneOf":["1 tsp lemon juice","2 tsp vinegar"],"defaultIndex":1},
      {"@type":"IngredientAlternatives","oneOf":["1 cup milk","3 cups water"]}],
      "recipeInstructions":["Mix."]}
    """.utf8)
    let option = try XCTUnwrap(RecipeImportService.documentOptions(from: data,
      sourceURL: XCTUnwrap(URL(string: "https://example.com/dressing")), format: .jsonLD).first)
    let rows = option.draft.ingredientSections.flatMap(\.ingredients)
    XCTAssertEqual(rows.map(\.originalText), ["salt or pepper", "1 tsp lemon juice", "2 tsp vinegar",
      "1 cup milk", "3 cups water",
    ])
    guard rows.count == 5 else { return }
    XCTAssertNil(rows[0].alternative)
    XCTAssertEqual(Set(rows.map(\.id)).count, 5)
    XCTAssertEqual(rows[1].alternative?.groupID, rows[2].alternative?.groupID)
    XCTAssertNotEqual(rows[1].alternative?.groupID, rows[3].alternative?.groupID)
    XCTAssertEqual(rows.filter { $0.alternative?.isDefault == true }.map(\.id), [rows[2].id])
    XCTAssertEqual(rows[1].quantity?.lowerBound?.numerator, 1)
    XCTAssertEqual(rows[2].quantity?.lowerBound?.numerator, 2)
    let fixture = try HistoryFixture(draft: option.draft)
    defer { fixture.removeFiles() }
    let read = try XCTUnwrap(fixture.recipes.recipe(id: fixture.recipeID))
    XCTAssertEqual(read.revision.ingredientSections.flatMap(\.ingredients).map(\.alternative), rows.map(\.alternative))
  }

  func testGroupAndDefaultUndoPreservesIndependentChangesAndRelaunchIdentity() async throws {
    let fixture = try HistoryFixture(draft: RecipeDraft(title: "Soup", ingredientLines: ["cream", "milk", "salt"]))
    defer { fixture.removeFiles() }
    let drafts = RecipeDrafts(library: fixture.makeDraftLibrary(), store: fixture.draftStore)
    let draft = try XCTUnwrap(drafts.begin(try fixture.recipes.recipe(id: fixture.recipeID)))
    let history = try await fixture.openDraftHistory(drafts)
    let rows = draft.session.ingredientSections.flatMap(\.ingredients)
    let ids = Set(rows.prefix(2).map(\.id))
    let group = IngredientAlternative.ID()
    assertOrganizationHistoryAccepted(try await history.editDraft(draft.id,
      command: .alternatives(group, options: ids, preferred: nil)))
    assertOrganizationHistoryAccepted(try await history.editDraft(draft.id,
      command: .alternatives(group, options: ids, preferred: rows[1].id)))
    var adjusted = try XCTUnwrap(draft.session.ingredientSections.first?.ingredients.first)
    adjusted.scalingBehavior = .fixed
    XCTAssertTrue(draft.updateIngredient(adjusted))
    assertOrganizationHistoryAccepted(await history.undo())
    XCTAssertEqual(draft.session.ingredientSections.first?.ingredients.first?.scalingBehavior, .fixed)
    XCTAssertEqual(draft.session.ingredientSections.first?.ingredients[1].alternative?.isDefault, false)
    await history.close()
    let restored = RecipeDrafts(library: fixture.makeDraftLibrary(), store: fixture.draftStore)
    let reopened = try await fixture.openDraftHistory(restored)
    assertOrganizationHistoryAccepted(await reopened.redo())
    XCTAssertTrue(try XCTUnwrap(restored.save(draft.id)).removedDraft)
    let revision = try XCTUnwrap(fixture.recipes.recipe(id: fixture.recipeID)).revision
    let saved = revision.ingredientSections.flatMap(\.ingredients)
    XCTAssertEqual(saved.map(\.id), rows.map(\.id))
    XCTAssertEqual(saved[1].alternative, .init(groupID: group, isDefault: true))
    XCTAssertNil(saved.last?.alternative)
    await reopened.close()
  }
}
