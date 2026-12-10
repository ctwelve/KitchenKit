// Kitchen Memory
// Copyright © 2026 the Kitchen Memory contributors.
// SPDX-License-Identifier: MIT

import Foundation
import KitchenKit
import UndoKit
import XCTest

@MainActor
final class RecipeClaimTests: XCTestCase {
  func testReconciliationHonorsTheChosenAbsenceOfClaims() throws {
    let fixture = try HistoryFixture(draft: importedDraft())
    defer { fixture.removeFiles() }
    let original = try XCTUnwrap(fixture.recipes.recipe(id: fixture.recipeID))
    XCTAssertNotNil(original.revision.attributedClaims)
    let removed = RecipeRevision(recipeID: original.id, revisionNumber: 2, title: "No claims")
    var comparison = try RecipeReconciliation(kitchenID: fixture.kitchenID, revisions: [original.revision, removed],
                                              observedSelectionIDs: [])
    try comparison.chooseRevision(original.revision.id)
    try comparison.choose(.attributedClaims, from: removed.id)
    let session = RecipeEditSession(draft: try XCTUnwrap(comparison.draft))
    let prepared = try RecipeEditor(repository: fixture.recipes).prepareReconciliationSave(comparison, session: session)
    XCTAssertNil(prepared.revision.attributedClaims)
    XCTAssertEqual(prepared.revision.title, original.revision.title)
  }

  func testSuppliedClaimsRemainLiteralWithBasisAndProvenanceThroughSaveAndCodec() throws {
    let fixture = try HistoryFixture(draft: importedDraft())
    defer { fixture.removeFiles() }
    let original = try XCTUnwrap(fixture.recipes.recipe(id: fixture.recipeID))
    let claims = try XCTUnwrap(original.revision.attributedClaims)
    XCTAssertEqual(claims.map(\.wording), ["about 90 kcal", "https://schema.org/GlutenFreeDiet"])
    XCTAssertEqual(claims.map(\.basis), ["per bowl", nil])
    XCTAssertEqual(claims.first?.sourceField, "calories")
    guard case .supplied(let source) = claims.first?.attribution else {
      XCTFail("Import must retain attribution")
      return
    }
    XCTAssertEqual(source.authorName, "Original publisher")
    XCTAssertNotNil(original.revision.sourceCapture)
    XCTAssertTrue(claims.allSatisfy { !original.revision.claimNeedsReview($0) })
    let encoded = try RecipeRevisionCodec.encode(original.revision)
    XCTAssertEqual(try RecipeRevisionCodec.decode(formatVersion: encoded.formatVersion, data: encoded.data),
                   original.revision)
  }

  func testIngredientAndYieldEditsNeedReviewAndExplicitResolutionUndoesNormally() async throws {
    let fixture = try HistoryFixture(draft: importedDraft())
    defer { fixture.removeFiles() }
    let drafts = RecipeDrafts(library: fixture.makeDraftLibrary(), store: fixture.draftStore)
    let draft = try XCTUnwrap(drafts.begin(try fixture.recipes.recipe(id: fixture.recipeID)))
    let claim = try XCTUnwrap(draft.session.attributedClaims?.first)
    let history = try await fixture.openDraftHistory(drafts)
    let row = try XCTUnwrap(draft.session.ingredientSections.first?.ingredients.first)
    assertOrganizationHistoryAccepted(try await history.editDraft(draft.id, command: .removeIngredient(row.id)))
    XCTAssertTrue(draft.session.claimNeedsReview(claim))
    assertOrganizationHistoryAccepted(await history.undo())
    XCTAssertFalse(draft.session.claimNeedsReview(claim))
    var details = draft.session
    details.recipeYield = RecipeYield(originalText: "two large bowls")
    XCTAssertTrue(draft.updateRecipeDetails(from: details))
    XCTAssertTrue(draft.session.claimNeedsReview(claim))

    let context = try XCTUnwrap(draft.session.claimReviewContext)
    assertOrganizationHistoryAccepted(try await history.editDraft(draft.id,
      command: .reaffirmClaim(claim, context: context)))
    let reaffirmed = try XCTUnwrap(draft.session.attributedClaims?.first)
    XCTAssertEqual(reaffirmed.attribution, claim.attribution)
    XCTAssertTrue(reaffirmed.wasReaffirmed)
    XCTAssertFalse(draft.session.claimNeedsReview(reaffirmed))
    assertOrganizationHistoryAccepted(try await history.editDraft(draft.id,
      command: .correctClaim(reaffirmed, context: context, wording: "Cook’s note", basis: nil, author: "Ada")))
    let corrected = try XCTUnwrap(draft.session.attributedClaims?.first)
    XCTAssertEqual(corrected.attribution, .cook(author: "Ada"))
    XCTAssertEqual(corrected.wording, "Cook’s note")
    XCTAssertNil(corrected.basis)
    assertOrganizationHistoryAccepted(try await history.editDraft(draft.id, command: .removeClaim(corrected)))
    XCTAssertEqual(draft.session.attributedClaims?.count, 1)
    assertOrganizationHistoryAccepted(await history.undo())
    XCTAssertEqual(draft.session.attributedClaims?.first, corrected)
    assertOrganizationHistoryAccepted(await history.undo())
    XCTAssertEqual(draft.session.attributedClaims?.first, reaffirmed)
    assertOrganizationHistoryAccepted(await history.undo())
    XCTAssertTrue(draft.session.claimNeedsReview(claim))
    let saved = await drafts.save(draft.id, history: history)
    XCTAssertEqual(saved?.removedDraft, true)
    let revision = try XCTUnwrap(fixture.recipes.recipe(id: fixture.recipeID)?.revision)
    XCTAssertTrue(revision.claimNeedsReview(claim))
    await history.close()
  }

  func testStaleConfirmationCannotReaffirmAnUnreviewedYield() async throws {
    let fixture = try HistoryFixture(draft: importedDraft())
    defer { fixture.removeFiles() }
    let drafts = RecipeDrafts(library: fixture.makeDraftLibrary(), store: fixture.draftStore)
    let draft = try XCTUnwrap(drafts.begin(try fixture.recipes.recipe(id: fixture.recipeID)))
    let claim = try XCTUnwrap(draft.session.attributedClaims?.first)
    let shown = try XCTUnwrap(draft.session.claimReviewContext)
    let history = try await fixture.openDraftHistory(drafts)
    var edited = draft.session
    edited.recipeYield = RecipeYield(originalText: "different yield")
    XCTAssertTrue(draft.updateRecipeDetails(from: edited))
    let stale = try await history.editDraft(draft.id, command: .reaffirmClaim(claim, context: shown))
    XCTAssertEqual(stale, .rejected)
    XCTAssertEqual(draft.session.attributedClaims?.first, claim)
    XCTAssertTrue(draft.session.claimNeedsReview(claim))
    XCTAssertFalse(try XCTUnwrap(history.session).status.canUndo)
    await history.close()
  }

  func testStaleComponentConfirmationCannotReaffirmAChangedAmountOrRatio() async throws {
    let fixture = try HistoryFixture(draft: importedDraft())
    defer { fixture.removeFiles() }
    let drafts = RecipeDrafts(library: fixture.makeDraftLibrary(), store: fixture.draftStore)
    let draft = try XCTUnwrap(drafts.begin(try fixture.recipes.recipe(id: fixture.recipeID)))
    let claim = try XCTUnwrap(draft.session.attributedClaims?.first)
    let history = try await fixture.openDraftHistory(drafts)
    let component = try RecipeEditor(repository: fixture.recipes).create(in: fixture.kitchenID,
      from: RecipeDraft(title: "Stock"))
    let link = RecipeComponentLink(recipeID: component.id, revisionID: component.revision.id,
      quantity: RecipeYield(originalText: "one batch"), chosenRatio: RationalQuantity(numerator: 1))
    assertOrganizationHistoryAccepted(try await history.editDraft(draft.id, command: .addComponent(link)))
    XCTAssertTrue(draft.session.claimNeedsReview(claim))
    let shown = try XCTUnwrap(draft.session.claimReviewContext)

    for replacement in [
      RecipeComponentLink(id: link.id, recipeID: link.recipeID, revisionID: link.revisionID,
        quantity: RecipeYield(originalText: "two batches"), chosenRatio: link.chosenRatio),
      RecipeComponentLink(id: link.id, recipeID: link.recipeID, revisionID: link.revisionID,
        quantity: link.quantity, chosenRatio: RationalQuantity(numerator: 2)),
    ] {
      assertOrganizationHistoryAccepted(try await history.editDraft(draft.id,
        command: .editComponent(from: link, to: replacement)))
      let stale = try await history.editDraft(draft.id, command: .reaffirmClaim(claim, context: shown))
      XCTAssertEqual(stale, .rejected)
      XCTAssertEqual(draft.session.attributedClaims?.first, claim)
      assertOrganizationHistoryAccepted(await history.undo())
      XCTAssertEqual(draft.session.claimReviewContext, shown)
    }
    await history.close()
  }

  func testChangedVersionOnlyNeedsReviewWhenRepinnedAndRemainsStaleAfterStoreReopen() async throws {
    let fixture = try HistoryFixture(draft: importedDraft())
    defer { fixture.removeFiles() }
    let editor = RecipeEditor(repository: fixture.recipes)
    let first = try editor.create(in: fixture.kitchenID,
      from: RecipeDraft(title: "Stock", ingredientLines: ["salt"]))
    let original = try XCTUnwrap(fixture.recipes.recipe(id: fixture.recipeID))
    let drafts = RecipeDrafts(library: fixture.makeDraftLibrary(), store: fixture.draftStore)
    let draft = try XCTUnwrap(drafts.begin(original))
    let history = try await fixture.openDraftHistory(drafts)
    let pin = RecipeComponentLink(recipeID: first.id, revisionID: first.revision.id,
      quantity: RecipeYield(originalText: "one batch"), chosenRatio: RationalQuantity(numerator: 1))
    assertOrganizationHistoryAccepted(try await history.editDraft(draft.id, command: .addComponent(pin)))
    let claim = try XCTUnwrap(draft.session.attributedClaims?.first)
    let shown = try XCTUnwrap(draft.session.claimReviewContext)
    assertOrganizationHistoryAccepted(try await history.editDraft(draft.id,
      command: .reaffirmClaim(claim, context: shown)))
    let reaffirmed = try XCTUnwrap(draft.session.attributedClaims?.first)

    let second = try editor.revise(recipeID: first.id, from: RecipeDraft(title: "Stock", ingredientLines: ["pepper"]))
    XCTAssertFalse(draft.session.claimNeedsReview(reaffirmed), "Changing an unpinned current version is irrelevant")
    var repin = pin
    repin.revisionID = second.revision.id
    assertOrganizationHistoryAccepted(try await history.editDraft(draft.id,
      command: .editComponent(from: pin, to: repin)))
    XCTAssertTrue(draft.session.claimNeedsReview(reaffirmed))
    let saved = await drafts.save(draft.id, history: history)
    XCTAssertEqual(saved?.removedDraft, true)
    await history.close()

    let storeURL = fixture.directory.appendingPathComponent("Kitchen.store")
    let reopened = try KitchenMemorySchema.makeContainer(storeURL: storeURL)
    let stored = try XCTUnwrap(CoreDataRecipeRepository(modelContainer: reopened).recipe(id: original.id)?.revision)
    XCTAssertEqual(stored.components.first, repin)
    XCTAssertEqual(stored.attributedClaims?.first, reaffirmed, "Repinning must not alter the evidence")
    XCTAssertTrue(stored.claimNeedsReview(reaffirmed))
  }

  func testClaimReviewUsesOrderedComponentMeaningNotPlacementOrOccurrenceID() {
    let amount = RecipeYield(originalText: "a batch")
    let first = RecipeComponentLink(recipeID: .init(), revisionID: .init(), quantity: amount)
    let second = RecipeComponentLink(recipeID: .init(), revisionID: .init(), quantity: amount)
    let relocated = RecipeComponentLink(recipeID: first.recipeID, revisionID: first.revisionID, quantity: amount,
      ingredientPosition: 0, instructionPosition: 0)
    var recipe = RecipeRevision(recipeID: .init(), revisionNumber: 1, title: "Parent", components: [first, second])
    let context = recipe.claimReviewContext
    XCTAssertNotNil(context)
    recipe.components = [relocated, second]
    XCTAssertEqual(recipe.claimReviewContext, context)
    recipe.components = [second, first]
    XCTAssertNotEqual(recipe.claimReviewContext, context)
    recipe.components = [first]
    XCTAssertNotEqual(recipe.claimReviewContext, context)
  }

  func testLiteralNumbersAndNamedDietReferencesRetainBasisAndIgnoreBooleanFields() throws {
    let data = Data("""
    {"@type":"Recipe","name":"Cake","nutrition":{"calories":220,"proteinContent":false,"servingSize":"a slice"},
     "suitableForDiet":[{"@id":"https://schema.org/VegetarianDiet"},{"name":"Publisher description"}],
     "tool":[{"@type":false,"name":"Unknown object"}]}
    """.utf8)
    let url = try XCTUnwrap(URL(string: "https://example.org/cake"))
    let draft = try XCTUnwrap(RecipeImportService.documentOptions(from: data, sourceURL: url, format: .jsonLD).first)
    let claims = try XCTUnwrap(draft.draft.attributedClaims)
    XCTAssertEqual(claims.map(\.wording), ["220", "https://schema.org/VegetarianDiet", "Publisher description"])
    XCTAssertEqual(claims.map(\.basis), ["a slice", nil, nil])
    XCTAssertNotEqual(draft.draft.equipment?.isEmpty, false)
  }

  func testMissingClaimsRemainAbsent() throws {
    let draft = SchemaOrgRecipeImporter().importJSONLD(Data(#"{"@type":"Recipe","name":"Simple soup"}"#.utf8))
    XCTAssertNil(draft.unambiguousCandidate?.draft.attributedClaims)
    let fixture = try HistoryFixture()
    defer { fixture.removeFiles() }
    XCTAssertNil(try fixture.recipes.recipe(id: fixture.recipeID)?.revision.attributedClaims)
  }

  private func importedDraft() throws -> RecipeDraft {
    let json = """
      {"@type":"Recipe","name":"Soup","author":{"name":"Original publisher"},
       "recipeIngredient":["1 tsp salt"],"recipeYield":"1 bowl","recipeInstructions":"Bring to a boil.",
       "nutrition":{"@type":"NutritionInformation","calories":"about 90 kcal","servingSize":"per bowl"},
       "suitableForDiet":"https://schema.org/GlutenFreeDiet"}
      """
    let url = try XCTUnwrap(URL(string: "https://example.com/soup"))
    let options = try RecipeImportService.documentOptions(from: Data(json.utf8), sourceURL: url, format: .jsonLD)
    return try XCTUnwrap(options.first).draft
  }
}
