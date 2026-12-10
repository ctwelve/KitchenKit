// Kitchen Memory
// Copyright © 2026 the Kitchen Memory contributors.
// SPDX-License-Identifier: MIT

import Foundation
import KitchenKit
import UndoKit
import XCTest

@MainActor
final class EmptyDraftHistoryTests: XCTestCase {
  func testUndoOfPrecisionCannotRecreateAnIndependentlyRemovedRow() async throws {
    let subject = try await DraftCommandFixture.open(RecipeDraft(title: "Soup", ingredientLines: ["salt"]))
    defer { subject.removeFiles() }
    let id = try XCTUnwrap(subject.draft.session.ingredientSections.first?.ingredients.first?.id)
    try await subject.edit(.ingredientPrecision(id, .optional(true)))
    XCTAssertTrue(subject.draft.removeIngredient(id))
    let remaining = subject.draft.session.ingredientSections
    let result = await subject.history.undo()
    XCTAssertEqual(result, .rejected)
    XCTAssertEqual(subject.draft.session.ingredientSections, remaining)
    await subject.history.close()
  }

  func testUndoOfGalleryRemovalRequiresTheOriginalGap() async throws {
    var recipe = RecipeDraft(title: "Soup", ingredientLines: ["salt"])
    let gallery = [1, 2, 3].map { RecipeMedia(role: .gallery, imageData: Data([UInt8($0)])) }
    recipe.media = gallery
    let subject = try await DraftCommandFixture.open(recipe)
    defer { subject.removeFiles() }
    let draft = subject.draft
    let removal = try await subject.history.editDraftPhoto(draft.id, command: .removeGallery(gallery[1].id))
    guard case .accepted = removal else {
      XCTFail("Expected removal of the middle photo")
      return
    }
    var corrected = draft.session
    corrected.media?.removeAll { $0.id == gallery[0].id }
    XCTAssertTrue(draft.updateRecipeDetails(from: corrected))
    let result = await subject.history.undo()
    XCTAssertEqual(result, .rejected)
    XCTAssertEqual(draft.session.media, [gallery[2]])
    await subject.history.close()
  }

  func testSectionRemovalBeforeTextEditingRetainsRowsForUndoAndRedo() async throws {
    let subject = try await DraftCommandFixture.open(RecipeDraft(title: "Soup", ingredientLines: ["salt"]))
    defer { subject.removeFiles() }
    let section = try XCTUnwrap(subject.draft.session.ingredientSections.first)
    try await subject.edit(.removeIngredientSection(section.id))
    await subject.undo()
    XCTAssertEqual(subject.draft.session.ingredientSections, [section])
    assertOrganizationHistoryAccepted(await subject.history.redo())
    XCTAssertTrue(subject.draft.session.ingredientSections.isEmpty)
    await subject.history.close()
  }

  func testFirstEquipmentBoundsAndLastSectionStepUndoWithoutPriorSavedContent() async throws {
    let fixture = try HistoryFixture()
    defer { fixture.removeFiles() }
    let drafts = RecipeDrafts(library: fixture.makeDraftLibrary(), store: fixture.draftStore)
    let draft = try XCTUnwrap(drafts.begin())
    let history = try await fixture.openDraftHistory(drafts)
    let subject = DraftCommandFixture(realStore: fixture, draft: draft, history: history)
    var details = draft.session
    details.equipment = nil
    XCTAssertTrue(draft.updateRecipeDetails(from: details))
    let missing = EquipmentItem.ID()
    for command in [RecipeDraftHistoryCommand.removeEquipment(missing), .moveEquipment(missing, by: 1)] {
      guard case .rejected = try await history.editDraft(draft.id, command: command) else {
        XCTFail("Missing equipment cannot be edited")
        return
      }
    }
    try await subject.edit(.addEquipment)
    let item = try XCTUnwrap(draft.session.equipment?.first)
    try await subject.edit(.changeEquipmentQuantity(item.id, .kind(.range)))
    let range = try XCTUnwrap(draft.session.equipment?.first?.quantity)
    XCTAssertEqual(range.lowerBound?.numerator, 1)
    XCTAssertEqual(range.upperBound?.numerator, 2)
    try await subject.edit(.changeEquipmentQuantity(item.id, .kind(.text)))
    XCTAssertEqual(draft.session.equipment?.first?.quantity?.text, "")
    await subject.undo()
    XCTAssertEqual(draft.session.equipment?.first?.quantity, range)
    await subject.undo()
    XCTAssertNil(draft.session.equipment?.first?.quantity)
    try await subject.edit(.addInstructionSection)
    let last = try XCTUnwrap(draft.session.instructionSections.last)
    try await subject.edit(.addInstructionStep(nil))
    XCTAssertEqual(draft.session.instructionSections.last?.steps.count, last.steps.count + 1)
    await subject.undo()
    XCTAssertEqual(draft.session.instructionSections.last, last)
    await history.close()
  }

  func testApproximateAdjustmentRestoresAnUnspecifiedLowerBoundAndRejectsStaleYieldUndo() async throws {
    let subject = try await DraftCommandFixture.open(RecipeDraft(title: "Bread", ingredientLines: ["salt"]))
    defer { subject.removeFiles() }
    var row = try XCTUnwrap(subject.draft.session.ingredientSections.first?.ingredients.first)
    row.quantity = QuantityExpression(kind: .approximate, text: "about a handful")
    XCTAssertTrue(subject.draft.updateIngredient(row))
    try await subject.edit(.ingredientPrecision(row.id, .quantity(.adjust(bound: .lower, by: 1))))
    XCTAssertEqual(subject.draft.session.ingredientSections.first?.ingredients.first?.quantity?.lowerBound?.numerator,
                   2)
    await subject.undo()
    XCTAssertEqual(subject.draft.session.ingredientSections.first?.ingredients.first?.quantity, row.quantity)

    try await subject.edit(.setYieldScaling(true))
    try await subject.edit(.changeYieldQuantity(.kind(.range)))
    var corrected = subject.draft.session
    corrected.recipeYield?.quantity = nil
    XCTAssertTrue(subject.draft.updateRecipeDetails(from: corrected))
    let undo = await subject.history.undo()
    XCTAssertEqual(undo, .rejected)
    XCTAssertNil(subject.draft.session.recipeYield?.quantity)
    await subject.history.close()
  }

  func testFirstPhotoBatchSurvivesHistoryReopenAndCanBeRemovedTogether() async throws {
    let fixture = try HistoryFixture()
    defer { fixture.removeFiles() }
    let drafts = RecipeDrafts(library: fixture.makeDraftLibrary(), store: fixture.draftStore)
    let draft = try XCTUnwrap(drafts.begin())
    let history = try await fixture.openDraftHistory(drafts)
    var details = draft.session
    details.media = nil
    XCTAssertTrue(draft.updateRecipeDetails(from: details))
    let images = [Data([1, 2]), Data([3, 4])]
    guard case .accepted = try await history.editDraftPhoto(draft.id, command: .addGallery(images)) else {
      XCTFail("Draft should accept its first photos")
      return
    }
    await history.close()
    let restored = RecipeDrafts(library: fixture.makeDraftLibrary(), store: fixture.draftStore)
    let reopened = try await fixture.openDraftHistory(restored)
    let live = try XCTUnwrap(restored.drafts.first { $0.id == draft.id })
    XCTAssertEqual(live.session.media?.compactMap(\.imageData), images)
    assertOrganizationHistoryAccepted(await reopened.undo())
    XCTAssertNotEqual(live.session.media?.isEmpty, false)
    assertOrganizationHistoryAccepted(await reopened.redo())
    XCTAssertEqual(live.session.media?.compactMap(\.imageData), images)
    await reopened.close()
  }
}
