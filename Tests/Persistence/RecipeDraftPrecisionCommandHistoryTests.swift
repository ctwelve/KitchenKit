// Kitchen Memory
// Copyright © 2026 the Kitchen Memory contributors.
// SPDX-License-Identifier: MIT

import Foundation
import KitchenKit
import UndoKit
import XCTest

@MainActor
final class RecipeDraftPrecisionCommandHistoryTests: XCTestCase {
  func testPresentationOptionalAndScalingChoicesDoNotOverwriteAnUnchosenDisplayOverride() async throws {
    let salt = RecipeIngredient(originalText: "a little salt", customDisplayText: "flaky salt", ingredientText: "Salt")
    let subject = try await open(salt)
    defer { subject.removeFiles() }
    let id = try XCTUnwrap(ingredient(in: subject)?.id)
    try await subject.edit(.ingredientPrecision(id, .presentation(.custom)))
    try await subject.edit(.ingredientPrecision(id, .optional(true)))
    try await subject.edit(.ingredientPrecision(id, .scaling(.fixed)))
    var corrected = try XCTUnwrap(ingredient(in: subject))
    corrected.customDisplayText = "sea salt flakes"
    XCTAssertTrue(subject.draft.updateIngredient(corrected))
    await subject.undo()
    XCTAssertEqual(ingredient(in: subject)?.scalingBehavior, .linear)
    XCTAssertEqual(ingredient(in: subject)?.isOptional, true)
    await subject.undo()
    XCTAssertEqual(ingredient(in: subject)?.isOptional, false)
    await subject.undo()
    XCTAssertEqual(ingredient(in: subject)?.presentationMode, .structured)
    XCTAssertEqual(ingredient(in: subject)?.customDisplayText, "sea salt flakes")
    XCTAssertEqual(ingredient(in: subject)?.originalText, "a little salt")
    assertOrganizationHistoryAccepted(await subject.history.redo())
    XCTAssertEqual(ingredient(in: subject)?.presentationMode, .custom)
    await subject.history.close()
  }

  func testPackageAddAdjustmentAndRemovalRestoreExactPackageAndKeepRowQuantitySeparate() async throws {
    let rowQuantity = QuantityExpression(kind: .exact, lowerBound: .init(numerator: 3))
    let subject = try await open(RecipeIngredient(originalText: "three bags of rice", quantity: rowQuantity))
    defer { subject.removeFiles() }
    let id = try XCTUnwrap(ingredient(in: subject)?.id)
    let missing = try await subject.history.editDraft(subject.draft.id,
      command: .ingredientPrecision(id, .packageQuantity(.kind(.range))))
    XCTAssertEqual(missing, .rejected)
    try await subject.edit(.ingredientPrecision(id, .addPackage))
    try await subject.edit(.ingredientPrecision(id, .packageQuantity(.kind(.range))))
    try await subject.edit(.ingredientPrecision(id, .packageQuantity(.adjust(bound: .upper, by: 1))))
    let unavailable = try await subject.history.editDraft(subject.draft.id,
      command: .ingredientPrecision(id, .packageQuantity(.kind(.none))))
    XCTAssertEqual(unavailable, .rejected)

    var corrected = try XCTUnwrap(ingredient(in: subject))
    corrected.package?.unitText = "cups"
    XCTAssertTrue(subject.draft.updateIngredient(corrected))
    try await subject.edit(.ingredientPrecision(id, .removePackage))
    XCTAssertNil(ingredient(in: subject)?.package)
    await subject.undo()
    let restored = try XCTUnwrap(ingredient(in: subject)?.package)
    XCTAssertEqual(restored.unitText, "cups")
    XCTAssertEqual(restored.quantity.kind, .range)
    XCTAssertEqual(restored.quantity.lowerBound?.numerator, 1)
    XCTAssertEqual(restored.quantity.upperBound?.numerator, 3)
    await subject.undo()
    XCTAssertEqual(ingredient(in: subject)?.package?.quantity.upperBound?.numerator, 2)
    XCTAssertEqual(ingredient(in: subject)?.package?.unitText, "cups")
    XCTAssertEqual(ingredient(in: subject)?.quantity, rowQuantity)
    await subject.history.close()
  }

  func testWrittenQuantityAndNoQuantityChoicesRestorePreviouslyAuthoredBoundsAndWording() async throws {
    let original = QuantityExpression(kind: .approximate, lowerBound: .init(numerator: 3, denominator: 2),
      text: "a generous scoop")
    let subject = try await open(RecipeIngredient(originalText: "a generous scoop of rice", quantity: original))
    defer { subject.removeFiles() }
    let id = try XCTUnwrap(ingredient(in: subject)?.id)
    try await subject.edit(.ingredientPrecision(id, .quantity(.kind(.text))))
    XCTAssertEqual(ingredient(in: subject)?.quantity, QuantityExpression(kind: .text, text: "a generous scoop"))
    try await subject.edit(.ingredientPrecision(id, .quantity(.kind(.none))))
    XCTAssertNil(ingredient(in: subject)?.quantity)
    await subject.undo()
    XCTAssertEqual(ingredient(in: subject)?.quantity?.text, "a generous scoop")
    await subject.undo()
    XCTAssertEqual(ingredient(in: subject)?.quantity, original)
    await subject.history.close()
  }

  private func open(_ item: RecipeIngredient) async throws -> DraftCommandFixture {
    try await DraftCommandFixture.open(RecipeDraft(title: "Soup", ingredientSections: [
      IngredientSection(ingredients: [item]),
    ]))
  }

  private func ingredient(in subject: DraftCommandFixture) -> RecipeIngredient? {
    subject.draft.session.ingredientSections.first?.ingredients.first
  }
}
