// Kitchen Memory
// Copyright © 2026 the Kitchen Memory contributors.
// SPDX-License-Identifier: MIT

import Foundation
import KitchenKit
import XCTest

@MainActor
final class InterleavedRecipeHistoryTests: XCTestCase {
  func testSaveCanUndoAcrossReopenWithoutDiscardingSessionOrFolderHistory() async throws {
    let cook = try ProgressHistoryFixture()
    let base = cook.base
    defer { base.removeFiles() }
    let original = try XCTUnwrap(base.recipes.recipe(id: base.recipeID))
    let history = RecipeOrganizationHistory(repository: base.repository)
    try await history.open(scope: base.scope, historyURL: base.historyURL)
    assertOrganizationHistoryAccepted(try await history.move([base.recipeID], to: base.first))
    assertOrganizationHistoryAccepted(try await history.progress(cook.id, to: cook.completed))
    let command = try RecipeEditor(repository: base.recipes).prepareSave(in: base.kitchenID,
      from: RecipeDraft(title: "Revised soup"), original: original,
      observedSelectionIDs: base.recipes.selectionHeads(for: base.recipeID))
    assertOrganizationHistoryAccepted(try await history.save(command))
    await history.close()
    try await history.open(scope: base.scope, historyURL: base.historyURL)
    assertOrganizationHistoryAccepted(await history.undo())
    XCTAssertEqual(try base.recipes.recipe(id: base.recipeID)?.revision.id, original.revision.id)
    XCTAssertEqual(try base.placement(), base.first)
    XCTAssertEqual(try cook.progress(), .instruction(.completed))
    assertOrganizationHistoryAccepted(await history.undo())
    XCTAssertEqual(try cook.progress(), .instruction(.open))
    assertOrganizationHistoryAccepted(await history.undo())
    XCTAssertNil(try base.placement())
    for _ in 0..<3 { assertOrganizationHistoryAccepted(await history.redo()) }
    XCTAssertEqual(try base.recipes.recipe(id: base.recipeID)?.revision.id, command.revision.id)
    await history.close()
  }
}
