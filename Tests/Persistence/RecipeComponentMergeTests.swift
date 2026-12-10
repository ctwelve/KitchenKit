// Kitchen Memory
// Copyright © 2026 the Kitchen Memory contributors.
// SPDX-License-Identifier: MIT

import Foundation
import KitchenKit
import UndoKit
import XCTest

@MainActor
final class RecipeComponentMergeTests: XCTestCase {
  func testMergePinsDifferentVersionsAndRestoresWholeGroupThroughReopen() async throws {
    let fixture = try HistoryFixture(draft: componentDraft("Sauce", ingredient: "salt"))
    defer { fixture.removeFiles() }
    let first = try XCTUnwrap(fixture.recipes.recipe(id: fixture.recipeID))
    let editor = RecipeEditor(repository: fixture.recipes)
    let secondDraft = componentDraft("Sauce revised", ingredient: "pepper")
    let second = try editor.revise(recipeID: fixture.recipeID, from: secondDraft)
    let soup = try parent("Soup", using: first.revision.id, scale: 2, in: fixture)
    let stew = try parent("Stew", using: second.revision.id, scale: 3, in: fixture)
    let drafts = RecipeDrafts(library: fixture.makeDraftLibrary(), store: fixture.draftStore)
    let history = try await fixture.openDraftHistory(drafts)
    assertOrganizationHistoryAccepted(try await history.move([fixture.recipeID], to: fixture.first))
    let preview = try history.previewComponentMerge(fixture.recipeID)
    XCTAssertEqual(Set(preview.parents.flatMap(\.sources).map(\.revisionID)), [first.revision.id, second.revision.id])
    assertOrganizationHistoryAccepted(try await history.mergeComponent(preview))
    XCTAssertFalse(history.withheldActions().undo)
    XCTAssertNil(try fixture.recipes.recipe(id: fixture.recipeID))
    XCTAssertEqual(try fixture.recipes.recipe(id: soup.id)?.revision.ingredientSections.first?
      .ingredients.first?.quantity?.lowerBound?.numerator, 2)
    let mergedStew = try XCTUnwrap(fixture.recipes.recipe(id: stew.id))
    XCTAssertEqual(mergedStew.revision.ingredientSections.first?.ingredients.first?.quantity?.lowerBound?.numerator, 3)
    XCTAssertEqual(mergedStew.revision.ingredientSections.first?.ingredients.first?.ingredientText, "pepper")
    XCTAssertEqual(mergedStew.revision.mergedComponentSources?.first?.revisionID, second.revision.id)
    await history.close()

    let reopened = try await fixture.openDraftHistory(drafts)
    assertOrganizationHistoryAccepted(await reopened.undo())
    XCTAssertNotNil(try fixture.recipes.recipe(id: fixture.recipeID))
    XCTAssertEqual(try fixture.recipes.recipe(id: soup.id)?.revision.id, soup.revision.id)
    XCTAssertEqual(try fixture.recipes.recipe(id: stew.id)?.revision.id, stew.revision.id)
    assertOrganizationHistoryAccepted(await reopened.undo())
    XCTAssertNil(try fixture.placement())
    assertOrganizationHistoryAccepted(await reopened.redo())
    XCTAssertEqual(try fixture.placement(), fixture.first)
    assertOrganizationHistoryAccepted(await reopened.redo())
    XCTAssertNil(try fixture.recipes.recipe(id: fixture.recipeID))
    XCTAssertEqual(try fixture.recipes.revisions(for: soup.id).count, 2)
    XCTAssertEqual(try fixture.recipes.revisions(for: stew.id).count, 2)
    await reopened.close()
  }

  func testRetainedDraftAndUnresolvedScalePreventAnyMerge() async throws {
    let fixture = try HistoryFixture()
    defer { fixture.removeFiles() }
    let source = try XCTUnwrap(fixture.recipes.recipe(id: fixture.recipeID))
    let parent = try parent("Parent", using: source.revision.id, scale: 2, in: fixture)
    let drafts = RecipeDrafts(library: fixture.makeDraftLibrary(), store: fixture.draftStore)
    let history = try await fixture.openDraftHistory(drafts)
    let preview = try history.previewComponentMerge(source.id)
    let retained = try XCTUnwrap(drafts.begin(parent))
    do {
      _ = try await history.mergeComponent(preview)
      XCTFail("A draft opened after preview is still protected")
    } catch let error as RecipeComponentMergeError {
      XCTAssertEqual(error, .retainedDraft(parent.id))
    }
    XCTAssertEqual(try fixture.recipes.recipe(id: parent.id)?.revision.id, parent.revision.id)
    XCTAssertTrue(drafts.discard(retained.id))
    var ambiguous = RecipeDraft(revision: parent.revision)
    ambiguous.components[0].chosenRatio = nil
    _ = try RecipeEditor(repository: fixture.recipes).revise(recipeID: parent.id, from: ambiguous)
    XCTAssertThrowsError(try history.previewComponentMerge(source.id)) {
      XCTAssertEqual($0 as? RecipeComponentMergeError, .unresolvedScale(parent.id))
    }
    XCTAssertNotNil(try fixture.recipes.recipe(id: source.id))
    await history.close()
  }

  func testConcurrentParentChangeAndNewDependentRejectReviewedTransaction() async throws {
    for newDependent in [false, true] {
      let fixture = try HistoryFixture()
      defer { fixture.removeFiles() }
      let source = try XCTUnwrap(fixture.recipes.recipe(id: fixture.recipeID))
      let first = try parent("First", using: source.revision.id, scale: 1, in: fixture)
      let second = try parent("Second", using: source.revision.id, scale: 2, in: fixture)
      let boundary = ControlledHistoryRepository(fixture.repository)
      let history = RecipeOrganizationHistory(repository: boundary)
      try await history.open(scope: fixture.scope, historyURL: fixture.historyURL)
      let preview = try history.previewComponentMerge(source.id)
      boundary.beforeNextAcceptance = {
        if newDependent {
          _ = try self.parent("Late", using: source.revision.id, scale: 3, in: fixture)
        } else {
          var draft = RecipeDraft(revision: second.revision)
          draft.title = "Changed in another scene"
          _ = try RecipeEditor(repository: fixture.recipes).revise(recipeID: second.id, from: draft)
        }
      }
      let result = try await history.mergeComponent(preview)
      guard case .rejected = result else { XCTFail("Expected stale preview rejection, got \(result)"); return }
      XCTAssertNotNil(try fixture.recipes.recipe(id: source.id))
      XCTAssertEqual(try fixture.recipes.revisions(for: first.id).count, 1)
      XCTAssertEqual(try fixture.recipes.revisions(for: second.id).count, newDependent ? 1 : 2)
      await history.close()
    }
  }

  func testReplyLossBeforeAndAfterTransactionRecoversWithoutDuplicateRevisions() async throws {
    for acceptedBeforeReply in [false, true] {
      let fixture = try HistoryFixture()
      defer { fixture.removeFiles() }
      let source = try XCTUnwrap(fixture.recipes.recipe(id: fixture.recipeID))
      let first = try parent("First", using: source.revision.id, scale: 1, in: fixture)
      let second = try parent("Second", using: source.revision.id, scale: 2, in: fixture)
      let boundary = ControlledHistoryRepository(fixture.repository)
      let history = RecipeOrganizationHistory(repository: boundary)
      try await history.open(scope: fixture.scope, historyURL: fixture.historyURL)
      let preview = try history.previewComponentMerge(source.id)
      boundary.failNextAcceptance = !acceptedBeforeReply
      boundary.loseNextReply = acceptedBeforeReply
      boundary.withholdReceipts = true
      let result = try await history.mergeComponent(preview)
      guard case .unresolved = result else { XCTFail("Expected interrupted delivery, got \(result)"); return }
      XCTAssertFalse(try XCTUnwrap(history.session).status.canUndo)
      XCTAssertEqual(try fixture.recipes.recipe(id: source.id) == nil, acceptedBeforeReply)
      XCTAssertEqual(try fixture.recipes.revisions(for: first.id).count, acceptedBeforeReply ? 2 : 1)
      XCTAssertEqual(try fixture.recipes.revisions(for: second.id).count, acceptedBeforeReply ? 2 : 1)
      let originalDelivery = try XCTUnwrap(boundary.deliveries.last)
      await history.close()

      boundary.withholdReceipts = false
      let reopened = RecipeOrganizationHistory(repository: boundary)
      try await reopened.open(scope: fixture.scope, historyURL: fixture.historyURL)
      _ = try await reopened.retryPending()
      XCTAssertEqual(boundary.deliveries.last, originalDelivery)
      XCTAssertEqual(try fixture.recipes.revisions(for: first.id).count, 2)
      XCTAssertEqual(try fixture.recipes.revisions(for: second.id).count, 2)
      assertOrganizationHistoryAccepted(await reopened.undo())
      XCTAssertNotNil(try fixture.recipes.recipe(id: source.id))
      await reopened.close()
    }
  }

  func testUndoRefusesAllIfOtherSceneChangesOneParent() async throws {
    let fixture = try HistoryFixture()
    defer { fixture.removeFiles() }
    let source = try XCTUnwrap(fixture.recipes.recipe(id: fixture.recipeID))
    let first = try parent("First", using: source.revision.id, scale: 1, in: fixture)
    let second = try parent("Second", using: source.revision.id, scale: 2, in: fixture)
    let history = RecipeOrganizationHistory(repository: fixture.repository)
    try await history.open(scope: fixture.scope, historyURL: fixture.historyURL)
    assertOrganizationHistoryAccepted(try await history.mergeComponent(history.previewComponentMerge(source.id)))
    let mergedFirst = try XCTUnwrap(fixture.recipes.recipe(id: first.id))
    let mergedSecond = try XCTUnwrap(fixture.recipes.recipe(id: second.id))
    var draft = RecipeDraft(revision: mergedSecond.revision)
    draft.title = "A later outside edit"
    let latestSecond = try RecipeEditor(repository: fixture.recipes).revise(recipeID: second.id, from: draft)
    _ = await history.undo()
    XCTAssertNil(try fixture.recipes.recipe(id: source.id))
    XCTAssertEqual(try fixture.recipes.recipe(id: first.id)?.revision.id, mergedFirst.revision.id)
    XCTAssertEqual(try fixture.recipes.recipe(id: second.id)?.revision.id, latestSecond.revision.id)
    XCTAssertEqual(latestSecond.revision.mergedComponentSources, mergedSecond.revision.mergedComponentSources)
    await history.close()
  }

  private func componentDraft(_ title: String, ingredient: String) -> RecipeDraft {
    let ingredients = IngredientSection(ingredients: [
      RecipeIngredient(originalText: "1 tsp \(ingredient)", presentationMode: .structured,
        quantity: QuantityExpression(kind: .exact, lowerBound: RationalQuantity(numerator: 1)),
        unitText: "tsp", ingredientText: ingredient),
    ])
    return RecipeDraft(title: title, ingredientSections: [ingredients],
      instructionSections: [InstructionSection(steps: [InstructionStep(text: "Stir.")])])
  }

  private func parent(_ title: String, using revisionID: RecipeRevision.ID, scale: Int,
                      in fixture: HistoryFixture) throws -> StoredRecipe {
    var draft = RecipeDraft(title: title, ingredientLines: ["Parent ingredient"], instructionLines: ["Finish."])
    draft.components = [
      RecipeComponentLink(recipeID: fixture.recipeID, revisionID: revisionID,
        quantity: RecipeYield(originalText: "to taste"), chosenRatio: RationalQuantity(numerator: scale),
        ingredientPosition: 0, instructionPosition: 0),
    ]
    return try RecipeEditor(repository: fixture.recipes).create(in: fixture.kitchenID, from: draft)
  }
}

extension RecipeComponentMergeTests {
  func testNestedRepeatedEquipmentKeepsFixedCountsAndUnmergedLinkPlacement() async throws {
    let fixture = try HistoryFixture(draft: componentDraft("Sauce", ingredient: "salt"))
    defer { fixture.removeFiles() }
    let editor = RecipeEditor(repository: fixture.recipes)
    var spiceDraft = componentDraft("Spice", ingredient: "pepper")
    spiceDraft.equipment = [equipment("grinder", count: 1)]
    let spice = try editor.create(in: fixture.kitchenID, from: spiceDraft)
    let sauce = try makeEquippedSauce(fixture, editor: editor, using: spice)
    let other = try editor.create(in: fixture.kitchenID, from: componentDraft("Cream", ingredient: "milk"))
    var parentDraft = componentDraft("Dinner", ingredient: "rice")
    parentDraft.equipment = [equipment("bowl", count: 3)]
    let retained = pin(other, ratio: 1)
    let late = RecipeComponentLink(recipeID: other.id, revisionID: other.revision.id,
      quantity: RecipeYield(originalText: "another measure"), chosenRatio: .init(numerator: 2))
    var lastSauce = pin(sauce, ratio: 4)
    lastSauce.ingredientPosition = nil
    lastSauce.instructionPosition = nil
    parentDraft.components = [pin(sauce, ratio: 2), retained, lastSauce, late]
    let parent = try editor.create(in: fixture.kitchenID, from: parentDraft)

    let history = RecipeOrganizationHistory(repository: fixture.repository)
    try await history.open(scope: fixture.scope, historyURL: fixture.historyURL)
    let preview = try history.previewComponentMerge(sauce.id)
    assertOrganizationHistoryAccepted(try await history.mergeComponent(preview))
    let merged = try XCTUnwrap(fixture.recipes.recipe(id: parent.id)?.revision)
    XCTAssertEqual(merged.equipment.map(\.name), ["bowl", "pan", "grinder", "pan", "grinder"])
    XCTAssertEqual(merged.equipment.compactMap { $0.quantity?.lowerBound?.numerator }, [3, 2, 1, 2, 1])
    XCTAssertEqual(merged.equipment.map(\.isOptional), [false, false, true, false, true])
    XCTAssertEqual(Set(merged.equipment.map(\.id)).count, 5)
    XCTAssertFalse(merged.equipment.contains { $0.id == spice.revision.equipment[0].id })
    XCTAssertEqual(merged.components.map(\.id), [retained.id, late.id])
    XCTAssertEqual(merged.components.first?.ingredientPosition, 2)
    XCTAssertEqual(merged.components.first?.instructionPosition, 2)
    XCTAssertEqual(merged.components.last?.ingredientPosition, 5)
    XCTAssertEqual(merged.components.last?.instructionPosition, 5)
    let rows = merged.ingredientSections.flatMap(\.ingredients)
    let groups = rows.compactMap { $0.alternative?.groupID }
    XCTAssertEqual(groups.count, 4)
    XCTAssertEqual(Set(groups).count, 2)
    XCTAssertEqual(rows.filter { $0.ingredientText == "pepper" }.compactMap {
      $0.quantity?.lowerBound?.numerator
    }, [6, 12])

    assertOrganizationHistoryAccepted(await history.undo())
    XCTAssertEqual(try fixture.recipes.recipe(id: parent.id)?.revision.equipment, parent.revision.equipment)
    assertOrganizationHistoryAccepted(await history.redo())
    XCTAssertEqual(try fixture.recipes.recipe(id: parent.id)?.revision.equipment, merged.equipment)
    await history.close()
  }

  func testSubsequentMergeRetainsEarlierProvenanceAndComposesItsMultiplier() async throws {
    let fixture = try HistoryFixture(draft: componentDraft("Sauce", ingredient: "salt"))
    defer { fixture.removeFiles() }
    let source = try XCTUnwrap(fixture.recipes.recipe(id: fixture.recipeID))
    let intermediate = try parent("Intermediate", using: source.revision.id, scale: 2, in: fixture)
    let history = RecipeOrganizationHistory(repository: fixture.repository)
    try await history.open(scope: fixture.scope, historyURL: fixture.historyURL)
    assertOrganizationHistoryAccepted(try await history.mergeComponent(history.previewComponentMerge(source.id)))
    let latest = try XCTUnwrap(fixture.recipes.recipe(id: intermediate.id))
    let editor = RecipeEditor(repository: fixture.recipes)
    let parent = try editor.create(in: fixture.kitchenID,
      from: RecipeDraft(title: "Dinner", components: [pin(latest, ratio: 3)]))
    let preview = try history.previewComponentMerge(intermediate.id)
    assertOrganizationHistoryAccepted(try await history.mergeComponent(preview))
    let sources = try XCTUnwrap(fixture.recipes.recipe(id: parent.id)?.revision.mergedComponentSources)
    XCTAssertEqual(sources.map(\.revisionID), [latest.revision.id, source.revision.id])
    XCTAssertEqual(sources.map(\.multiplier), [.init(numerator: 3), .init(numerator: 6)])
    XCTAssertEqual(sources.last?.quantity.originalText, "to taste")
    await history.close()
  }

  func testUnsafeScaledIngredientRefusesReviewWithoutTouchingEitherRecipe() async throws {
    let fixture = try HistoryFixture(draft: componentDraft("Sauce", ingredient: "salt"))
    defer { fixture.removeFiles() }
    let editor = RecipeEditor(repository: fixture.recipes)
    var draft = componentDraft("Sauce", ingredient: "salt")
    draft.ingredientSections[0].ingredients[0].quantity = .init(kind: .exact, lowerBound: .init(numerator: Int.max))
    let large = try editor.revise(recipeID: fixture.recipeID, from: draft)
    let dependent = try parent("Dinner", using: large.revision.id, scale: 2, in: fixture)
    let history = RecipeOrganizationHistory(repository: fixture.repository)
    try await history.open(scope: fixture.scope, historyURL: fixture.historyURL)
    XCTAssertThrowsError(try history.previewComponentMerge(large.id)) {
      XCTAssertEqual($0 as? RecipeComponentMergeError, .unresolvedScale(large.id))
    }
    XCTAssertEqual(try fixture.recipes.recipe(id: dependent.id)?.revision, dependent.revision)
    XCTAssertEqual(try fixture.recipes.recipe(id: large.id)?.revision, large.revision)
    await history.close()
  }

  private func makeEquippedSauce(_ fixture: HistoryFixture, editor: RecipeEditor, using spice: StoredRecipe)
    throws -> StoredRecipe {
    var draft = componentDraft("Sauce", ingredient: "salt")
    let group = IngredientAlternative.ID()
    draft.ingredientSections[0].ingredients[0].alternative = .init(groupID: group, isDefault: true)
    draft.ingredientSections[0].ingredients.append(
      RecipeIngredient(originalText: "sea salt", ingredientText: "sea salt", alternative: .init(groupID: group)))
    draft.equipment = [equipment("pan", count: 2)]
    draft.components = [pin(spice, ratio: 3)]
    return try editor.revise(recipeID: fixture.recipeID, from: draft)
  }

  private func equipment(_ name: String, count: Int) -> EquipmentItem {
    EquipmentItem(originalText: "\(count) \(name)", quantity: .init(kind: .exact, lowerBound: .init(numerator: count)),
      name: name, isOptional: name == "grinder")
  }

  private func pin(_ recipe: StoredRecipe, ratio: Int) -> RecipeComponentLink {
    RecipeComponentLink(recipeID: recipe.id, revisionID: recipe.revision.id,
      quantity: RecipeYield(originalText: "to taste"), chosenRatio: .init(numerator: ratio), ingredientPosition: 0,
      instructionPosition: 0)
  }
}

extension ControlledHistoryRepository: RecipeComponentMergeHistoryRepository {
  func previewComponentMerge(_ component: Recipe.ID, in scope: RecipeOrganizationHistoryScope)
    throws -> RecipeComponentMergePreview {
    try base.previewComponentMerge(component, in: scope)
  }
}
