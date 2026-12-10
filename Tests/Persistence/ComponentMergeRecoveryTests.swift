// Kitchen Memory
// Copyright © 2026 the Kitchen Memory contributors.
// SPDX-License-Identifier: MIT

import Foundation
@testable import KitchenKit
import CoreData
import UndoKit
import XCTest

@MainActor
final class ComponentMergeRecoveryTests: XCTestCase {
  func testFrozenMergeRejectsChangedParentsAndCannotReuseAnAcceptedPlanIdentity() async throws {
    let fixture = try HistoryFixture()
    defer { fixture.removeFiles() }
    let source = try XCTUnwrap(fixture.recipes.recipe(id: fixture.recipeID))
    let parent = try makeParent(source, in: fixture)
    let repository = fixture.repository
    let scope = fixture.scope
    let history = RecipeOrganizationHistory(repository: repository)
    try await history.open(scope: scope, historyURL: fixture.historyURL)
    let preview = try history.previewComponentMerge(source.id)
    let plan = preview.plan
    let member = try XCTUnwrap(plan.parents.first)
    let wrongRevision = RecipeComponentMergePlan.Parent(recipeID: member.recipeID, original: .init(),
                                                         merged: member.merged, baseline: member.baseline)
    let identity = try XCTUnwrap(history.session?.configuration?.scope)
    let generation = UUID()
    for (members, error) in [([member, member], RecipeOrganizationHistoryError.invalidEvidence),
                             ([wrongRevision], .ineligible)] {
      let altered = RecipeComponentMergePlan(id: plan.id, component: plan.component,
                                             componentBaseline: plan.componentBaseline, parents: members)
      let token = HistoryToken(scope: identity, generation: generation, sequence: 1, command: UUID())
      let change = RecipeOrganizationHistoryChange(componentMerge: .init(plan: altered, step: .publish))
      let delivery = try repository.prepareHistoryDelivery(change, memberID: UUID(), token: token, in: scope)
      XCTAssertThrowsError(try repository.acceptHistory(delivery)) {
        XCTAssertEqual($0 as? RecipeOrganizationHistoryError, error)
      }
      XCTAssertEqual(try fixture.recipes.recipe(id: source.id)?.revision.id, source.revision.id)
      XCTAssertEqual(try fixture.recipes.recipe(id: parent.id)?.revision.id, parent.revision.id)
      XCTAssertNil(try repository.historyReceipt(for: token, in: scope))
    }

    guard case let .accepted(accepted) = try await history.mergeComponent(preview) else {
      XCTFail("The originally confirmed merge should still be eligible")
      return
    }
    let token = HistoryToken(scope: accepted.token.scope, generation: accepted.token.generation,
                             sequence: accepted.token.sequence + 1, command: UUID())
    let replaced = RecipeComponentMergePlan(id: plan.id, component: plan.component,
                                            componentBaseline: plan.componentBaseline, parents: [wrongRevision])
    let change = RecipeOrganizationHistoryChange(componentMerge: .init(plan: replaced, step: .publish))
    let recovered = try repository.prepareHistoryDelivery(change, memberID: UUID(), token: token, in: scope)
    XCTAssertThrowsError(try repository.recoverHistory(recovered)) {
      XCTAssertEqual($0 as? RecipeOrganizationHistoryError, .invalidEvidence)
    }
    XCTAssertNil(try repository.historyReceipt(for: token, in: scope))
    XCTAssertEqual(try fixture.recipes.recipe(id: parent.id)?.revision.id, member.merged)
    XCTAssertNil(try fixture.recipes.recipe(id: source.id))
    await history.close()
  }

  func testMissingPinnedRevisionWithholdsMergeWhileTheCurrentSourceRemainsReadable() throws {
    let fixture = try HistoryFixture()
    defer { fixture.removeFiles() }
    let source = try XCTUnwrap(fixture.recipes.recipe(id: fixture.recipeID))
    let parent = Recipe.ID()
    let missing = RecipeComponentLink(recipeID: source.id, revisionID: .init(),
      quantity: .init(originalText: "One portion"), chosenRatio: .init(numerator: 1))
    let received = RecipeRevision(recipeID: parent, revisionNumber: 1, title: "Meal", components: [missing])
    // A received parent may be readable before the exact component Revision arrives.
    let context = fixture.container.newSiblingContext()
    context.insert(RecipeRecord(id: parent.rawValue, kitchenID: fixture.kitchenID.rawValue,
                                currentRevisionID: received.id.rawValue))
    try RecipePayloadStore(context: context).replace(received)
    try context.save()

    XCTAssertThrowsError(try fixture.repository.previewComponentMerge(source.id, in: fixture.scope)) {
      XCTAssertEqual($0 as? RecipeComponentMergeError, .unavailable)
    }
    XCTAssertEqual(try fixture.recipes.recipe(id: source.id)?.revision, source.revision)
    XCTAssertEqual(try fixture.recipes.recipe(id: parent)?.revision.components, [missing])
  }

  func testMergePreviewRefusesAnUnrepresentableNextRevisionAndLeavesBothRecipesReadable() throws {
    let fixture = try HistoryFixture()
    defer { fixture.removeFiles() }
    let source = try XCTUnwrap(fixture.recipes.recipe(id: fixture.recipeID))
    let parentID = Recipe.ID()
    let link = RecipeComponentLink(recipeID: source.id, revisionID: source.revision.id,
      quantity: .init(originalText: "One portion"), chosenRatio: .init(numerator: 1))
    let current = RecipeRevision(recipeID: parentID, revisionNumber: Int.max, title: "Meal", components: [link])
    let parent = Recipe(id: parentID, kitchenID: fixture.kitchenID, currentRevisionID: current.id)
    try fixture.recipes.save(recipe: parent, revision: current)

    XCTAssertThrowsError(try fixture.repository.previewComponentMerge(source.id, in: fixture.scope)) {
      XCTAssertEqual($0 as? RecipeComponentMergeError, .unavailable)
    }
    XCTAssertEqual(try fixture.recipes.recipe(id: source.id)?.revision, source.revision)
    XCTAssertEqual(try fixture.recipes.recipe(id: parentID)?.revision, current)
    XCTAssertEqual(try fixture.recipes.revisions(for: parentID), [current])
  }

  func testNativeUndoCallbackCannotReplaceAParentWithARetainedDraft() async throws {
    let fixture = try HistoryFixture()
    defer { fixture.removeFiles() }
    let source = try XCTUnwrap(fixture.recipes.recipe(id: fixture.recipeID))
    let parent = try makeParent(source, in: fixture)
    let library = RecipeLibrary(kitchenID: fixture.kitchenID, repository: fixture.recipes,
      samples: EmptySamples(), importer: RecipeImportService(), sampleFolderName: "Samples", sampleTagName: "Samples")
    let drafts = RecipeDrafts(library: library, store: VolatileRecipeEditingStore())
    let history = RecipeOrganizationHistory(repository: fixture.repository, drafts: drafts)
    try await history.open(scope: fixture.scope, historyURL: fixture.historyURL)
    assertOrganizationHistoryAccepted(try await history.mergeComponent(history.previewComponentMerge(source.id)))
    let merged = try XCTUnwrap(fixture.recipes.recipe(id: parent.id))
    let draft = try XCTUnwrap(drafts.begin(merged))

    let result = await history.session?.undo()
    XCTAssertEqual(result, .rejected)
    XCTAssertEqual(draft.original?.revision.id, merged.revision.id)
    XCTAssertEqual(try fixture.recipes.recipe(id: parent.id)?.revision.id, merged.revision.id)
    XCTAssertNil(try fixture.recipes.recipe(id: source.id))
    XCTAssertNotEqual(history.session?.status.canRedo, true)
    await history.close()
  }

  private func makeParent(_ source: StoredRecipe, in fixture: HistoryFixture) throws -> StoredRecipe {
    let link = RecipeComponentLink(recipeID: source.id, revisionID: source.revision.id,
      quantity: .init(originalText: "One portion"), chosenRatio: .init(numerator: 1))
    return try RecipeEditor(repository: fixture.recipes).create(in: fixture.kitchenID,
      from: RecipeDraft(title: "Meal", components: [link]))
  }

  private struct EmptySamples: SampleRecipeProviding {
    func recipes(in kitchenID: Kitchen.ID) throws -> [StoredRecipe] { [] }
  }
}
