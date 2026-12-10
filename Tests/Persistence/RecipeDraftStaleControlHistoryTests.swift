// Kitchen Memory
// Copyright © 2026 the Kitchen Memory contributors.
// SPDX-License-Identifier: MIT

import Foundation
import KitchenKit
import UndoKit
import XCTest

@MainActor
final class RecipeDraftStaleControlHistoryTests: XCTestCase {
  func testDelayedInterpretationChoiceDoesNotAcceptANewerProposal() async throws {
    let locale = Locale(identifier: "en_US")
    var authored = IngredientLineParser.parse("1 tsp salt", locale: locale)
    authored.parseState = .edited
    let subject = try await DraftCommandFixture.open(RecipeDraft(title: "Soup", ingredientSections: [
      IngredientSection(ingredients: [authored]),
    ]))
    defer { subject.removeFiles() }
    let native = subject.draft.beginIngredientTextEditing()
    XCTAssertTrue(native.replaceCharacters(
      in: NSRange(location: 0, length: 1), with: "2", source: native.document.text))
    XCTAssertTrue(native.completeLines(locale: locale))
    let displayed = try XCTUnwrap(native.document.conflicts.first)
    let prior = try XCTUnwrap(native.document.ingredientLine(displayed.id)?.ingredient)
    let choice = RecipeDraftHistoryCommand.resolveInterpretation(displayed, prior: prior, accepting: true)

    XCTAssertTrue(native.replaceCharacters(
      in: NSRange(location: 0, length: 1), with: "3", source: native.document.text))
    XCTAssertTrue(native.completeLines(locale: locale))
    let newer = try XCTUnwrap(native.document.conflicts.first)
    XCTAssertEqual(newer.id, displayed.id)
    XCTAssertEqual(newer.proposed.originalText, "3 tsp salt")

    let result = try await subject.history.editDraft(subject.draft.id, command: choice)
    await subject.history.close()
    guard case .rejected = result else {
      XCTFail("A choice for a replaced interpretation must be refused, got \(result)")
      return
    }
    XCTAssertEqual(native.document.conflicts, [newer])
    XCTAssertEqual(subject.draft.session.ingredientSections.first?.ingredients.first?.quantity?.lowerBound?.numerator, 1)
  }

  func testUndoOfAcceptedInterpretationDoesNotEraseANewerQuantityCorrection() async throws {
    var authored = IngredientLineParser.parse("1 tsp salt", locale: Locale(identifier: "en_US"))
    authored.parseState = .edited
    let subject = try await DraftCommandFixture.open(RecipeDraft(title: "Soup", ingredientSections: [
      IngredientSection(ingredients: [authored]),
    ]))
    defer { subject.removeFiles() }
    let native = subject.draft.beginIngredientTextEditing()
    XCTAssertTrue(native.replaceCharacters(
      in: NSRange(location: 0, length: 1), with: "2", source: native.document.text))
    XCTAssertTrue(native.completeLines(locale: Locale(identifier: "en_US")))
    let proposal = try XCTUnwrap(native.document.conflicts.first)
    let prior = try XCTUnwrap(native.document.ingredientLine(proposal.id)?.ingredient)
    try await subject.edit(.resolveInterpretation(proposal, prior: prior, accepting: true))
    let accepted = try XCTUnwrap(subject.draft.session.ingredientSections.first?.ingredients.first)
    XCTAssertEqual(accepted.quantity?.lowerBound?.numerator, 2)

    var corrected = try XCTUnwrap(subject.draft.session.ingredientSections.first?.ingredients.first)
    corrected.quantity?.lowerBound?.numerator = 3
    XCTAssertTrue(subject.draft.updateIngredient(corrected))
    let undo = await subject.history.undo()
    XCTAssertEqual(undo, .rejected)
    XCTAssertEqual(subject.draft.session.ingredientSections.first?.ingredients.first, corrected)
    XCTAssertTrue(native.document.conflicts.isEmpty)
    await subject.history.close()
  }

  func testEquipmentQuantityKindUndoRefusesToEraseLaterNativeNumericEdit() async throws {
    let equipment = EquipmentItem(originalText: "pots", quantity: QuantityExpression(
      kind: .range, lowerBound: .init(numerator: 2), upperBound: .init(numerator: 3)), name: "Pots")
    let subject = try await DraftCommandFixture.open(RecipeDraft(title: "Soup", equipment: [equipment]))
    defer { subject.removeFiles() }
    let id = try XCTUnwrap(subject.draft.session.equipment?.first?.id)
    try await subject.edit(.changeEquipmentQuantity(id, .kind(.exact)))
    var corrected = subject.draft.session
    corrected.equipment?[0].quantity?.lowerBound = .init(numerator: 4)
    XCTAssertTrue(subject.draft.updateRecipeDetails(from: corrected))
    let undo = await subject.history.undo()
    XCTAssertEqual(undo, .rejected)
    XCTAssertEqual(subject.draft.session.equipment, corrected.equipment)
    await subject.history.close()
  }

  func testInstructionStepUndoNeverRecreatesASectionRemovedElsewhere() async throws {
    let subject = try await DraftCommandFixture.open(RecipeDraft(title: "Bread", instructionSections: [
      InstructionSection(title: "Dough", steps: [InstructionStep(text: "Mix")]),
    ]))
    defer { subject.removeFiles() }
    let section = try XCTUnwrap(subject.draft.session.instructionSections.first)
    try await subject.edit(.addInstructionStep(section.id))
    var newer = subject.draft.session
    newer.instructionSections = []
    XCTAssertTrue(subject.draft.updateRecipeDetails(from: newer))
    let undo = await subject.history.undo()
    XCTAssertEqual(undo, .rejected)
    XCTAssertEqual(subject.draft.session.instructionSections, [])
    await subject.history.close()
  }
}
