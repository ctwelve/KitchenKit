// Kitchen Memory
// Copyright © 2026 the Kitchen Memory contributors.
// SPDX-License-Identifier: MIT

import Foundation
import KitchenKit
import UndoKit
import XCTest

@MainActor
final class RecipeDraftStructuredHistoryTests: XCTestCase {
  func testIngredientMoveCarriesCorrectionAndNewlyFilledAdditionSurvivesUndo() async throws {
    let fixture = try HistoryFixture(draft: RecipeDraft(title: "Soup", ingredientLines: ["salt", "oil"]))
    defer { fixture.removeFiles() }
    let drafts = RecipeDrafts(library: fixture.makeDraftLibrary(), store: fixture.draftStore)
    let draft = try XCTUnwrap(drafts.begin(try fixture.recipes.recipe(id: fixture.recipeID)))
    let section = try XCTUnwrap(draft.session.ingredientSections.first)
    let salt = section.ingredients[0], oil = section.ingredients[1]
    let history = try await fixture.openDraftHistory(drafts)
    assertOrganizationHistoryAccepted(try await history.editDraft(draft.id, command: .moveIngredient(salt.id, by: 1)))
    var corrected = salt
    corrected.preparation = "finely ground"
    XCTAssertTrue(draft.updateIngredient(corrected))
    assertOrganizationHistoryAccepted(await history.undo())
    XCTAssertEqual(draft.session.ingredientSections.first?.ingredients, [corrected, oil])

    assertOrganizationHistoryAccepted(try await history.editDraft(draft.id, command: .addIngredient(section.id)))
    var fill = try XCTUnwrap(draft.session.ingredientSections.first?.ingredients.last)
    fill.ingredientText = "carrots"
    XCTAssertTrue(draft.updateIngredient(fill))
    let undo = await history.undo()
    XCTAssertEqual(undo, .rejected)
    XCTAssertEqual(draft.session.ingredientSections.first?.ingredients, [corrected, oil, fill])
    await history.close()
  }

  func testDeleteIngredientSectionIsAtomicAndUndoRetainsProposalAndLineIdentity() async throws {
    var salt = IngredientLineParser.parse("1 tsp salt")
    salt.parseState = .edited
    let source = IngredientSection(title: "Seasoning", ingredients: [salt])
    let fixture = try HistoryFixture(draft: RecipeDraft(title: "Soup", ingredientSections: [source]))
    defer { fixture.removeFiles() }
    let drafts = RecipeDrafts(library: fixture.makeDraftLibrary(), store: fixture.draftStore)
    let draft = try XCTUnwrap(drafts.begin(try fixture.recipes.recipe(id: fixture.recipeID)))
    let input = draft.beginIngredientTextEditing()
    let sourceText = input.document.text
    let range = (sourceText as NSString).range(of: "1 tsp")
    XCTAssertTrue(input.replaceCharacters(in: range, with: "2 tsp", source: sourceText))
    XCTAssertTrue(input.completeLines(locale: Locale(identifier: "en_US")))
    let section = try XCTUnwrap(draft.session.ingredientSections.first)
    let retainedLines = input.document.lines
    XCTAssertFalse(input.document.conflicts.isEmpty)
    let history = try await fixture.openDraftHistory(drafts)
    let conflicting = RecipeDraftHistoryCommand.alternatives(.init(),
      options: [salt.id, RecipeIngredient.ID()], preferred: nil)
    let change = try await history.editDraft(draft.id, command: conflicting)
    XCTAssertEqual(change, .rejected)
    XCTAssertEqual(input.document.lines, retainedLines)
    assertOrganizationHistoryAccepted(try await history.editDraft(draft.id,
      command: .removeIngredientSection(section.id)))
    XCTAssertTrue(draft.session.ingredientSections.isEmpty)
    XCTAssertEqual(input.document.text, "")
    assertOrganizationHistoryAccepted(await history.undo())
    XCTAssertEqual(draft.session.ingredientSections, [section])
    XCTAssertEqual(input.document.lines, retainedLines)
    XCTAssertTrue(input.isActive)
    await history.close()
  }

  func testQuantityKindInverseRetainsBothBoundsAndLaterPreparation() async throws {
    let range = QuantityExpression(kind: .range, lowerBound: .init(numerator: 2), upperBound: .init(numerator: 4))
    let fixture = try HistoryFixture(draft: RecipeDraft(title: "Soup", ingredientSections: [
      IngredientSection(ingredients: [RecipeIngredient(quantity: range, ingredientText: "onion")]),
    ]))
    defer { fixture.removeFiles() }
    let drafts = RecipeDrafts(library: fixture.makeDraftLibrary(), store: fixture.draftStore)
    let draft = try XCTUnwrap(drafts.begin(try fixture.recipes.recipe(id: fixture.recipeID)))
    let onion = try XCTUnwrap(draft.session.ingredientSections.first?.ingredients.first)
    let history = try await fixture.openDraftHistory(drafts)
    assertOrganizationHistoryAccepted(try await history.editDraft(draft.id,
      command: .ingredientPrecision(onion.id, .quantity(.kind(.exact)))))
    var corrected = try XCTUnwrap(draft.session.ingredientSections.first?.ingredients.first)
    corrected.preparation = "diced"
    XCTAssertTrue(draft.updateIngredient(corrected))
    assertOrganizationHistoryAccepted(await history.undo())
    let row = try XCTUnwrap(draft.session.ingredientSections.first?.ingredients.first)
    XCTAssertEqual(row.quantity, range)
    XCTAssertEqual(row.preparation, "diced")
    await history.close()
  }

  func testAutoCreatedStepAndSectionRestoreAtomicallyWithSameIDs() async throws {
    let fixture = try HistoryFixture()
    defer { fixture.removeFiles() }
    let drafts = RecipeDrafts(library: fixture.makeDraftLibrary(), store: fixture.draftStore)
    let draft = try XCTUnwrap(drafts.begin(try fixture.recipes.recipe(id: fixture.recipeID)))
    let history = try await fixture.openDraftHistory(drafts)
    assertOrganizationHistoryAccepted(try await history.editDraft(draft.id, command: .addInstructionStep(nil)))
    let sections = draft.session.instructionSections
    XCTAssertEqual(sections.count, 1)
    XCTAssertEqual(sections[0].steps.count, 1)
    assertOrganizationHistoryAccepted(await history.undo())
    XCTAssertEqual(draft.session.instructionSections, [])
    assertOrganizationHistoryAccepted(await history.redo())
    XCTAssertEqual(draft.session.instructionSections, sections)

    var authored = draft.session
    authored.instructionSections[0].title = "Bread"
    XCTAssertTrue(draft.updateRecipeDetails(from: authored))
    let undo = await history.undo()
    XCTAssertEqual(undo, .rejected)
    XCTAssertEqual(draft.session.instructionSections, authored.instructionSections)
    await history.close()
  }

  func testYieldScalingRestoresRangeAndUnitsWhilePreservingOtherWindowWording() async throws {
    let original = RecipeYield(quantity: QuantityExpression(kind: .range,
      lowerBound: .init(numerator: 10), upperBound: .init(numerator: 12)),
      unitText: "rolls", originalText: "makes a dozen")
    let fixture = try HistoryFixture(draft: RecipeDraft(title: "Rolls", recipeYield: original))
    defer { fixture.removeFiles() }
    let drafts = RecipeDrafts(library: fixture.makeDraftLibrary(), store: fixture.draftStore)
    let draft = try XCTUnwrap(drafts.begin(try fixture.recipes.recipe(id: fixture.recipeID)))
    let history = try await fixture.openDraftHistory(drafts)
    assertOrganizationHistoryAccepted(try await history.editDraft(draft.id, command: .setYieldScaling(false)))
    var authored = draft.session
    authored.recipeYield?.originalText = "makes a dozen small rolls"
    XCTAssertTrue(draft.updateRecipeDetails(from: authored))
    assertOrganizationHistoryAccepted(await history.undo())
    XCTAssertEqual(draft.session.recipeYield?.quantity, original.quantity)
    XCTAssertEqual(draft.session.recipeYield?.unitText, "rolls")
    XCTAssertEqual(draft.session.recipeYield?.originalText, "makes a dozen small rolls")
    assertOrganizationHistoryAccepted(await history.redo())
    XCTAssertNil(draft.session.recipeYield?.quantity)
    XCTAssertNil(draft.session.recipeYield?.unitText)
    XCTAssertEqual(draft.session.recipeYield?.originalText, "makes a dozen small rolls")
    await history.close()
  }

  func testPendingInterpretationUndoSurvivesRelaunchAfterTheSameIngredientMoves() async throws {
    var salt = IngredientLineParser.parse("1 tsp salt")
    salt.parseState = .edited
    let ingredients = IngredientSection(ingredients: [salt, RecipeIngredient(originalText: "oil")])
    let fixture = try HistoryFixture(draft: RecipeDraft(title: "Soup", ingredientSections: [ingredients]))
    defer { fixture.removeFiles() }
    let library = fixture.makeDraftLibrary()
    let drafts = RecipeDrafts(library: library, store: fixture.draftStore)
    let draft = try XCTUnwrap(drafts.begin(try fixture.recipes.recipe(id: fixture.recipeID)))
    let input = draft.beginIngredientTextEditing()
    XCTAssertTrue(input.replaceCharacters(in: NSRange(location: 0, length: 1), with: "2", source: input.document.text))
    XCTAssertTrue(input.completeLines(locale: Locale(identifier: "en_US")))
    let proposal = try XCTUnwrap(input.document.conflicts.first)
    let prior = try XCTUnwrap(input.document.ingredientLine(proposal.id)?.ingredient)
    let history = try await fixture.openDraftHistory(drafts)
    assertOrganizationHistoryAccepted(try await history.editDraft(draft.id,
      command: .resolveInterpretation(proposal, prior: prior, accepting: false)))
    XCTAssertTrue(input.document.conflicts.isEmpty)
    // An unrelated window can move the live object without submitting to this window's history.
    XCTAssertTrue(draft.moveIngredient(proposal.id, by: 1))
    await history.close()

    let reopened = RecipeDrafts(library: library, store: fixture.draftStore)
    let kept = try XCTUnwrap(reopened.drafts.first)
    let presented = try await fixture.openDraftHistory(reopened)
    assertOrganizationHistoryAccepted(await presented.undo())
    XCTAssertEqual(kept.session.ingredientText?.conflicts, [proposal])
    XCTAssertEqual(kept.session.ingredientSections.first?.ingredients.last?.id, proposal.id)
    assertOrganizationHistoryAccepted(await presented.redo())
    XCTAssertEqual(kept.session.ingredientText?.conflicts, [])
    await presented.close()
  }

  func testYieldEnableFromAbsenceAndThreeIncrementsAreSeparateGroups() async throws {
    let fixture = try HistoryFixture()
    defer { fixture.removeFiles() }
    let drafts = RecipeDrafts(library: fixture.makeDraftLibrary(), store: fixture.draftStore)
    let draft = try XCTUnwrap(drafts.begin(try fixture.recipes.recipe(id: fixture.recipeID)))
    let history = try await fixture.openDraftHistory(drafts)
    assertOrganizationHistoryAccepted(try await history.editDraft(draft.id, command: .setYieldScaling(true)))
    for _ in 0..<3 {
      assertOrganizationHistoryAccepted(try await history.editDraft(draft.id,
        command: .changeYieldQuantity(.adjust(bound: .lower, by: 1))))
    }
    XCTAssertEqual(draft.session.recipeYield?.quantity?.lowerBound?.numerator, 4)
    for expected in [3, 2, 1] {
      assertOrganizationHistoryAccepted(await history.undo())
      XCTAssertEqual(draft.session.recipeYield?.quantity?.lowerBound?.numerator, expected)
    }
    assertOrganizationHistoryAccepted(await history.undo())
    XCTAssertNil(draft.session.recipeYield)

    assertOrganizationHistoryAccepted(await history.redo())
    var authored = draft.session
    authored.recipeYield?.originalText = "Makes one tray"
    XCTAssertTrue(draft.updateRecipeDetails(from: authored))
    assertOrganizationHistoryAccepted(await history.undo())
    XCTAssertEqual(draft.session.recipeYield, RecipeYield(originalText: "Makes one tray"))
    await history.close()
  }

  func testStructuredTailRemovalPreservesEarlierNativeTypingButNeverRevivesRemovedRow() async throws {
    let fixture = try HistoryFixture(draft: RecipeDraft(title: "Soup", ingredientLines: ["salt", "oil"]))
    defer { fixture.removeFiles() }
    let drafts = RecipeDrafts(library: fixture.makeDraftLibrary(), store: fixture.draftStore)
    let draft = try XCTUnwrap(drafts.begin(try fixture.recipes.recipe(id: fixture.recipeID)))
    let input = draft.beginIngredientTextEditing()
    let rows = try XCTUnwrap(draft.session.ingredientSections.first?.ingredients)
    let initialRevision = input.nativeUndoRevision
    XCTAssertTrue(input.replaceCharacters(in: NSRange(location: 4, length: 0), with: "!", source: input.document.text))
    let history = try await fixture.openDraftHistory(drafts)
    assertOrganizationHistoryAccepted(try await history.editDraft(draft.id, command: .removeIngredient(rows[1].id)))
    XCTAssertEqual(input.nativeUndoRevision, initialRevision)
    XCTAssertEqual(input.document.text, "salt!")
    XCTAssertTrue(input.observeNativeUndo(text: "salt", redoing: false))
    XCTAssertEqual(draft.session.ingredientSections.first?.ingredients.map(\.id), [rows[0].id])
    XCTAssertTrue(input.observeNativeUndo(text: "salt!", redoing: true))

    assertOrganizationHistoryAccepted(try await history.editDraft(draft.id, command: .removeIngredient(rows[0].id)))
    XCTAssertNotEqual(input.nativeUndoRevision, initialRevision)
    XCTAssertFalse(input.observeNativeUndo(text: "salt", redoing: false))
    XCTAssertEqual(draft.session.ingredientSections.first?.ingredients, [])
    XCTAssertTrue(input.isActive)
    await history.close()
  }

  func testMovingTheImplicitIngredientSectionCarriesWhitespaceAndInvalidatesOldNativeRanges() async throws {
    let root = IngredientSection(ingredients: [RecipeIngredient(originalText: "onion")])
    let seasoning = IngredientSection(title: "Seasoning", ingredients: [RecipeIngredient(originalText: "salt")])
    let subject = try await DraftCommandFixture.open(RecipeDraft(title: "Soup", ingredientSections: [root, seasoning]))
    defer { subject.removeFiles() }
    let firstInput = subject.draft.beginIngredientTextEditing()
    XCTAssertTrue(firstInput.replaceCharacters(in: NSRange(location: 0, length: 0), with: "  \n",
      source: firstInput.document.text))
    let input = subject.draft.beginIngredientTextEditing()
    let original = input.document.text
    XCTAssertTrue(input.replaceCharacters(in: NSRange(location: original.utf16.count, length: 0),
      with: "!", source: original))
    let nativeRedo = input.document.text
    XCTAssertTrue(input.observeNativeUndo(text: original, redoing: false))
    let revision = input.nativeUndoRevision

    try await subject.edit(.moveIngredientSection(root.id, by: 1))
    XCTAssertEqual(subject.draft.session.ingredientSections, [seasoning, root])
    XCTAssertEqual(input.document.text, "# Seasoning\nsalt\n# \n  \nonion")
    XCTAssertNotEqual(input.nativeUndoRevision, revision)
    XCTAssertFalse(input.observeNativeUndo(text: nativeRedo, redoing: true))
    XCTAssertTrue(input.isActive)
    await subject.history.close()
  }

}
