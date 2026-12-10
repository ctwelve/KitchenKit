// Kitchen Memory
// Copyright © 2026 the Kitchen Memory contributors.
// SPDX-License-Identifier: MIT

import Foundation
@testable import KitchenKit
import UndoKit
import XCTest

@MainActor
final class RecipeAuthorityAcceptanceTests: XCTestCase {
  func testFrozenSaveRejectsSubstitutedPayloadAndDifferentScopeButExactCommandCanStillCommit() throws {
    let fixture = try HistoryFixture()
    defer { fixture.removeFiles() }
    let save = try prepareSave("B", in: fixture)
    let substitute = try prepareSave("Not B", in: fixture)
    let change = try fixture.repository.prepareHistorySave(save, in: fixture.scope)
    let transaction = token(fixture.scope)
    let delivery = try fixture.repository.prepareHistoryDelivery(
      change, memberID: UUID(), token: transaction, in: fixture.scope)
    let sister = RecipeOrganizationHistoryScope(ownerID: fixture.scope.ownerID, storeID: fixture.scope.storeID,
      kitchenID: fixture.kitchenID, logicalSceneID: UUID())
    let wrongScope = RecipeOrganizationHistoryDelivery(scope: sister, token: delivery.token,
      memberID: delivery.memberID, change: change, command: delivery.command, beforeWitness: delivery.beforeWitness,
      recipeAuthorityIntent: delivery.recipeAuthorityIntent)
    assertRefusal(.invalidScope) { try fixture.repository.acceptHistory(wrongScope, save: save) }
    assertRefusal { try fixture.repository.acceptHistory(delivery, save: substitute) }
    XCTAssertEqual(try fixture.recipes.revisions(for: fixture.recipeID).count, 1)
    XCTAssertNil(try fixture.repository.historyReceipt(for: transaction, in: fixture.scope))
    _ = try fixture.repository.acceptHistory(delivery, save: save)
    XCTAssertEqual(try fixture.recipes.recipe(id: fixture.recipeID)?.revision.title, "B")

    let secondToken = token(fixture.scope, generation: transaction.generation, sequence: 2)
    let duplicate = try fixture.repository.prepareHistoryDelivery(
      change, memberID: UUID(), token: secondToken, in: fixture.scope)
    assertRefusal { try fixture.repository.acceptHistory(duplicate, save: save) }
    XCTAssertNil(try fixture.repository.historyReceipt(for: secondToken, in: fixture.scope))
    XCTAssertEqual(try fixture.recipes.revisions(for: fixture.recipeID).count, 2)
  }

  func testSaveInverseRefusesAnotherGenerationOrARecipeStillHiddenByTrackedDelete() throws {
    let fixture = try HistoryFixture()
    defer { fixture.removeFiles() }
    let first = token(fixture.scope)
    let save = try prepareSave("B", in: fixture)
    let change = try fixture.repository.prepareHistorySave(save, in: fixture.scope)
    let publication = try fixture.repository.prepareHistoryDelivery(
      change, memberID: UUID(), token: first, in: fixture.scope)
    _ = try fixture.repository.acceptHistory(publication, save: save)

    let unowned = try fixture.repository.prepareHistoryDelivery(
      change.inverse, memberID: UUID(), token: token(fixture.scope), in: fixture.scope)
    assertRefusal { try fixture.repository.acceptHistory(unowned) }

    let delete = RecipeDeleteCommand(kitchenID: fixture.kitchenID, recipeID: fixture.recipeID)
    let deletion = try XCTUnwrap(fixture.repository.prepareHistoryDelete(delete, in: fixture.scope))
    let hide = try fixture.repository.prepareHistoryDelivery(deletion, memberID: UUID(),
      token: token(fixture.scope, generation: first.generation, sequence: 2), in: fixture.scope)
    _ = try fixture.repository.acceptHistory(hide)
    let inverse = try fixture.repository.prepareHistoryDelivery(change.inverse, memberID: UUID(),
      token: token(fixture.scope, generation: first.generation, sequence: 3), in: fixture.scope)
    assertRefusal { try fixture.repository.acceptHistory(inverse) }
    let deleted = try XCTUnwrap(fixture.recipes.deletedRecipes(in: fixture.kitchenID).first)
    XCTAssertEqual(deleted.recoverableRecipe?.current.title, "B")
    XCTAssertEqual(deleted.observedDeletionIDs, [delete.id])
  }

  func testOutsideNamedRestorationRejectsPreparedRestoreAndNewTokenCannotReuseResolvedUndo() throws {
    let fixture = try HistoryFixture()
    defer { fixture.removeFiles() }
    let first = token(fixture.scope)
    let command = RecipeDeleteCommand(kitchenID: fixture.kitchenID, recipeID: fixture.recipeID)
    let deletion = try XCTUnwrap(fixture.repository.prepareHistoryDelete(command, in: fixture.scope))
    let hide = try fixture.repository.prepareHistoryDelivery(deletion, memberID: UUID(), token: first,
                                                              in: fixture.scope)
    _ = try fixture.repository.acceptHistory(hide)
    let named = RecipeRestoreCommand(kitchenID: fixture.kitchenID, recipeID: fixture.recipeID,
                                    observedDeletionIDs: [command.id])
    let change = try XCTUnwrap(fixture.repository.prepareHistoryRestore(named, in: fixture.scope))
    let ordinary = try fixture.repository.prepareHistoryDelivery(change, memberID: UUID(),
      token: token(fixture.scope, generation: first.generation, sequence: 2), in: fixture.scope)
    let undoToken = token(fixture.scope, generation: first.generation, sequence: 3)
    let inverse = try fixture.repository.prepareHistoryDelivery(deletion.inverse, memberID: UUID(),
                                                               token: undoToken, in: fixture.scope)
    let accepted = try fixture.repository.acceptHistory(inverse)
    XCTAssertEqual(try fixture.repository.acceptHistory(inverse), accepted)
    assertRefusal { try fixture.repository.acceptHistory(ordinary) }
    let repeatedUndo = try fixture.repository.prepareHistoryDelivery(deletion.inverse, memberID: UUID(),
      token: token(fixture.scope, generation: first.generation, sequence: 4), in: fixture.scope)
    assertRefusal { try fixture.repository.acceptHistory(repeatedUndo) }
    XCTAssertNotNil(try fixture.recipes.recipe(id: fixture.recipeID))
    XCTAssertTrue(try fixture.recipes.deletedRecipes(in: fixture.kitchenID).isEmpty)
  }

  private func prepareSave(_ title: String, in fixture: HistoryFixture) throws -> RecipeSaveCommand {
    let original = try XCTUnwrap(fixture.recipes.recipe(id: fixture.recipeID))
    return try RecipeEditor(repository: fixture.recipes).prepareSave(in: fixture.kitchenID,
      from: RecipeDraft(title: title), original: original,
      observedSelectionIDs: fixture.recipes.selectionHeads(for: fixture.recipeID))
  }

  private func token(_ scope: RecipeOrganizationHistoryScope, generation: UUID = UUID(), sequence: Int64 = 1)
    -> HistoryToken {
    HistoryToken(scope: scope.identity, generation: generation, sequence: sequence, command: UUID())
  }

  private func assertRefusal(_ error: RecipeOrganizationHistoryError = .ineligible,
                             file: StaticString = #filePath, line: UInt = #line,
                             _ accept: () throws -> RecipeOrganizationHistoryReceipt) {
    XCTAssertThrowsError(try accept(), file: file, line: line) {
      XCTAssertEqual($0 as? RecipeOrganizationHistoryError, error, file: file, line: line)
    }
  }
}
