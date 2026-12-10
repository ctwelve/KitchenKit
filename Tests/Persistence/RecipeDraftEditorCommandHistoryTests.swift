// Kitchen Memory
// Copyright © 2026 the Kitchen Memory contributors.
// SPDX-License-Identifier: MIT

import Foundation
import KitchenKit
import UndoKit
import XCTest

@MainActor
final class RecipeDraftEditorCommandHistoryTests: XCTestCase {
  func testImportReviewCanCorrectInstructionsBeforeAcceptance() async throws {
    let fixture = try HistoryFixture()
    defer { fixture.removeFiles() }
    let drafts = RecipeDrafts(library: fixture.makeDraftLibrary(), store: fixture.draftStore)
    let candidate = try XCTUnwrap(drafts.review(RecipeImportOption(
      id: .init(blockIndex: 0, objectIndex: 0), draft: RecipeDraft(title: "Imported Soup"), concerns: [])))
    let history = try await fixture.openDraftHistory(drafts)

    assertOrganizationHistoryAccepted(try await history.editDraft(candidate.id, command: .addInstructionSection))
    XCTAssertEqual(candidate.session.instructionSections.count, 1)
    XCTAssertTrue(candidate.isImportCandidate)

    XCTAssertTrue(drafts.accept(candidate.id))
    assertOrganizationHistoryAccepted(await history.undo())
    XCTAssertTrue(candidate.session.instructionSections.isEmpty)
    XCTAssertFalse(candidate.isImportCandidate)
    await history.close()
  }

  func testEquipmentMembershipOrderAndPrecisionUndoOfferIndependentSteps() async throws {
    let initial = RecipeDraft(title: "Soup", equipment: [
      EquipmentItem(originalText: "pots", quantity: QuantityExpression(
        kind: .range, lowerBound: .init(numerator: 2), upperBound: .init(numerator: 4)), name: "Pot"),
      EquipmentItem(originalText: "strainer", name: "Strainer"),
    ])
    let subject = try await DraftCommandFixture.open(initial)
    defer { subject.removeFiles() }
    let items = try XCTUnwrap(subject.draft.session.equipment)
    let pot = items[0], strainer = items[1]
    try await subject.edit(.addEquipment)
    let spare = try XCTUnwrap(subject.draft.session.equipment?.last)
    XCTAssertNotEqual(spare.id, strainer.id)
    try await subject.edit(.removeEquipment(pot.id))
    XCTAssertEqual(subject.draft.session.equipment, [strainer, spare])
    await subject.undo()
    XCTAssertEqual(subject.draft.session.equipment, [pot, strainer, spare])
    try await subject.edit(.moveEquipment(pot.id, by: 1))
    try await subject.edit(.setEquipmentOptional(pot.id, true))
    try await subject.edit(.changeEquipmentQuantity(pot.id, .kind(.exact)))

    var detailEdit = subject.draft.session
    detailEdit.equipment?[1].name = "Stockpot"
    XCTAssertTrue(subject.draft.updateRecipeDetails(from: detailEdit))
    await subject.undo()
    XCTAssertEqual(subject.draft.session.equipment?[1].quantity, pot.quantity)
    XCTAssertEqual(subject.draft.session.equipment?[1].name, "Stockpot")
    XCTAssertEqual(subject.draft.session.equipment?[1].isOptional, true)
    await subject.undo()
    XCTAssertEqual(subject.draft.session.equipment?[1].isOptional, false)
    await subject.undo()
    XCTAssertEqual(subject.draft.session.equipment?.map(\.id), [pot.id, strainer.id, spare.id])
    XCTAssertEqual(subject.draft.session.equipment?.first?.name, "Stockpot")
    await subject.undo()
    XCTAssertEqual(subject.draft.session.equipment?.map(\.id), [pot.id, strainer.id])
    await subject.history.close()
  }

  func testInstructionStepAndSectionMovesCarryLiveCorrectionsAndDeletionRestoresChildren() async throws {
    let subject = try await DraftCommandFixture.open(RecipeDraft(title: "Bread", instructionSections: [
      InstructionSection(title: "Dough", steps: [InstructionStep(text: "Mix"), InstructionStep(text: "Knead")]),
    ]))
    defer { subject.removeFiles() }
    let first = try XCTUnwrap(subject.draft.session.instructionSections.first)
    let mix = first.steps[0], knead = first.steps[1]
    try await subject.edit(.addInstructionSection)
    let blank = try XCTUnwrap(subject.draft.session.instructionSections.last)
    XCTAssertNotEqual(first.id, blank.id)
    try await subject.edit(.addInstructionStep(first.id))
    let finish = try XCTUnwrap(subject.draft.session.instructionSections.first?.steps.last)
    XCTAssertNotEqual(finish.id, knead.id)
    XCTAssertEqual(subject.draft.session.instructionSections.last?.steps, [])
    try await subject.edit(.moveInstructionStep(mix.id, by: 1))
    try await subject.edit(.moveInstructionSection(first.id, by: 1))

    var detailEdit = subject.draft.session
    detailEdit.instructionSections[1].steps[1].text = "Mix until smooth"
    XCTAssertTrue(subject.draft.updateRecipeDetails(from: detailEdit))
    await subject.undo()
    XCTAssertEqual(subject.draft.session.instructionSections.map(\.id), [first.id, blank.id])
    await subject.undo()
    let moved = try XCTUnwrap(subject.draft.session.instructionSections.first)
    XCTAssertEqual(moved.steps.map(\.id), [mix.id, knead.id, finish.id])
    XCTAssertEqual(moved.steps.first?.text, "Mix until smooth")

    try await subject.edit(.removeInstructionStep(knead.id))
    XCTAssertEqual(subject.draft.session.instructionSections.first?.steps.map(\.id), [mix.id, finish.id])
    await subject.undo()
    try await subject.edit(.removeInstructionSection(first.id))
    XCTAssertEqual(subject.draft.session.instructionSections, [blank])
    await subject.undo()
    XCTAssertEqual(subject.draft.session.instructionSections, [moved, blank])
    await subject.history.close()
  }

  func testTemperatureHistoryRestoresExactScaleAndValueWithoutOverwritingStepText() async throws {
    let original = RecipeTemperature(value: .init(numerator: -11, denominator: 2), unit: .celsius)
    let revised = RecipeTemperature(value: .init(numerator: 335), unit: .fahrenheit)
    let subject = try await DraftCommandFixture.open(RecipeDraft(title: "Synthetic", instructionSections: [
      InstructionSection(steps: [InstructionStep(text: "Keep this wording.", temperature: original)]),
    ]))
    defer { subject.removeFiles() }
    let step = try XCTUnwrap(subject.draft.session.instructionSections.first?.steps.first)

    try await subject.edit(.setInstructionTemperature(step.id, from: original, to: revised))
    var detailEdit = subject.draft.session
    detailEdit.instructionSections[0].steps[0].text = "Keep new independent wording."
    XCTAssertTrue(subject.draft.updateRecipeDetails(from: detailEdit))
    await subject.undo()
    XCTAssertEqual(subject.draft.session.instructionSections[0].steps[0].temperature, original)
    XCTAssertEqual(subject.draft.session.instructionSections[0].steps[0].text, "Keep new independent wording.")
    assertOrganizationHistoryAccepted(await subject.history.redo())
    XCTAssertEqual(subject.draft.session.instructionSections[0].steps[0].temperature, revised)

    let stale = try await subject.history.editDraft(
      subject.draft.id, command: .setInstructionTemperature(step.id, from: original, to: nil)
    )
    guard case .rejected = stale else {
      XCTFail("Stale temperature edits must not overwrite a newer value")
      return
    }
    try await subject.edit(.setInstructionTemperature(step.id, from: revised, to: nil))
    XCTAssertNil(subject.draft.session.instructionSections[0].steps[0].temperature)
    await subject.undo()
    XCTAssertEqual(subject.draft.session.instructionSections[0].steps[0].temperature, revised)
    await subject.history.close()
  }

  func testMovingIngredientSectionCarriesNewChildrenAndEmptySectionCanStillBeUndone() async throws {
    let subject = try await DraftCommandFixture.open(RecipeDraft(title: "Soup", ingredientSections: [
      IngredientSection(title: "Seasoning", ingredients: [RecipeIngredient(originalText: "salt")]),
    ]))
    defer { subject.removeFiles() }
    let original = try XCTUnwrap(subject.draft.session.ingredientSections.first)
    try await subject.edit(.addIngredientSection)
    let added = try XCTUnwrap(subject.draft.session.ingredientSections.last)
    let temporary = try XCTUnwrap(subject.draft.addIngredient(to: added.id))
    XCTAssertTrue(subject.draft.removeIngredient(temporary))
    await subject.undo()
    XCTAssertEqual(subject.draft.session.ingredientSections, [original])
    assertOrganizationHistoryAccepted(await subject.history.redo())
    XCTAssertEqual(subject.draft.session.ingredientSections, [original, added])

    try await subject.edit(.moveIngredientSection(original.id, by: 1))
    let retainedChild = try XCTUnwrap(subject.draft.addIngredient(to: original.id))
    await subject.undo()
    XCTAssertEqual(subject.draft.session.ingredientSections.map(\.id), [original.id, added.id])
    XCTAssertEqual(subject.draft.session.ingredientSections.first?.ingredients.last?.id, retainedChild)
    await subject.history.close()
  }
}

@MainActor
struct DraftCommandFixture {
  let realStore: HistoryFixture
  let draft: RecipeEditingDraft
  let history: RecipeOrganizationHistory

  static func open(_ source: RecipeDraft) async throws -> Self {
    let realStore = try HistoryFixture(draft: source)
    do {
      let drafts = RecipeDrafts(library: realStore.makeDraftLibrary(), store: realStore.draftStore)
      let original = try realStore.recipes.recipe(id: realStore.recipeID)
      let draft = try XCTUnwrap(drafts.begin(original))
      return Self(realStore: realStore, draft: draft, history: try await realStore.openDraftHistory(drafts))
    } catch {
      realStore.removeFiles()
      throw error
    }
  }

  func edit(_ command: RecipeDraftHistoryCommand, file: StaticString = #filePath, line: UInt = #line) async throws {
    let result = try await history.editDraft(draft.id, command: command)
    assertOrganizationHistoryAccepted(result, file: file, line: line)
  }

  func undo(file: StaticString = #filePath, line: UInt = #line) async {
    assertOrganizationHistoryAccepted(await history.undo(), file: file, line: line)
  }

  func removeFiles() { realStore.removeFiles() }
}
