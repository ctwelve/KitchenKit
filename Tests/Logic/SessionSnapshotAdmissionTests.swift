// Kitchen Memory
// Copyright © 2026 the Kitchen Memory contributors.
// SPDX-License-Identifier: MIT

import Foundation
@testable import KitchenKit
import XCTest

final class SessionSnapshotAdmissionTests: XCTestCase {
  private let factory = CookingSessionSnapshotFactory(encoding: CanonicalCookingSessionEncoding())

  func testDuplicateIngredientOrStepAcrossSectionsCannotShareASnapshotIdentity() {
    let ingredient = RecipeIngredient(originalText: "salt")
    let step = InstructionStep(text: "Stir")
    let recipes = [
      RecipeRevision(recipeID: .init(), revisionNumber: 1, title: "Soup", ingredientSections: [
        IngredientSection(ingredients: [ingredient]), IngredientSection(ingredients: [ingredient]),
      ]),
      RecipeRevision(recipeID: .init(), revisionNumber: 1, title: "Soup", instructionSections: [
        InstructionSection(steps: [step]), InstructionSection(steps: [step]),
      ]),
    ]
    for recipe in recipes {
      XCTAssertThrowsError(try factory.root(for: start(recipe), kitchenID: .init(), revision: recipe)) {
        XCTAssertEqual($0 as? CookingSessionLogicError, .insufficientSnapshot)
      }
    }
  }

  func testSnapshotCannotSubstituteUnitScaleForAnUnresolvedOccurrence() {
    let component = RecipeRevision(recipeID: .init(), revisionNumber: 1, title: "Stock")
    let link = RecipeComponentLink(recipeID: component.recipeID, revisionID: component.id,
                                   quantity: RecipeYield(originalText: "as needed"))
    var parent = RecipeRevision(recipeID: .init(), revisionNumber: 1, title: "Soup")
    parent.components = [link]
    let occurrence = ResolvedRecipeComponent(path: [link.id], link: link, revision: component, ratio: nil)
    XCTAssertThrowsError(try factory.root(for: start(parent), kitchenID: .init(), revision: parent,
                                          components: [occurrence])) {
      XCTAssertEqual($0 as? RecipeComponentError, .invalidGraph([.workingScaleRequired(path: [link.id])]))
    }
  }

  private func start(_ recipe: RecipeRevision) -> StartCookingSessionIntention {
    .init(sessionID: .init(), recipeID: recipe.recipeID, recipeRevisionID: recipe.id, startedAt: Date())
  }
}
