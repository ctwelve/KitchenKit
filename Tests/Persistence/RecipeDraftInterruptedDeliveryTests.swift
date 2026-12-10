// Kitchen Memory
// Copyright © 2026 the Kitchen Memory contributors.
// SPDX-License-Identifier: MIT

import Foundation
@testable import KitchenKit
import UndoKit
import XCTest

@MainActor
final class RecipeDraftInterruptedDeliveryTests: XCTestCase {
  func testRelaunchFindsACommittedDraftDeliveryWithoutAnOrganizationReceipt() async throws {
    for persists in [true, false] {
      try await checkLostReply(persists: persists)
    }
  }

  private func checkLostReply(persists: Bool) async throws {
    let fixture = try HistoryFixture(draft: RecipeDraft(title: "Soup", ingredientLines: ["salt", "oil"]))
    defer { fixture.removeFiles() }
    let library = fixture.makeDraftLibrary()
    let store = InterruptedDraftStore(base: fixture.draftStore)
    let drafts = RecipeDrafts(library: library, store: store)
    let draft = try XCTUnwrap(drafts.begin(try fixture.recipes.recipe(id: fixture.recipeID)))
    let ingredients = try XCTUnwrap(draft.session.ingredientSections.first?.ingredients)
    store.rejectWrites = !persists
    try await loseRemovalReply(draftID: draft.id, ingredientID: ingredients[0].id, drafts: drafts, fixture: fixture)
    XCTAssertEqual(draft.session.ingredientSections.first?.ingredients, [ingredients[1]])

    let recovered = RecipeDrafts(library: library, store: fixture.draftStore)
    let retained = try XCTUnwrap(recovered.drafts.first)
    XCTAssertEqual(retained.session.ingredientSections.first?.ingredients, persists ? [ingredients[1]] : ingredients)
    let history = try await fixture.openDraftHistory(recovered)
    let session = try XCTUnwrap(history.session)
    XCTAssertEqual(session.status.phase, .ready)
    XCTAssertFalse(session.snapshot.hasPending)
    XCTAssertEqual(try session.advanced.historyPage(limit: 10).filter { $0.kind == .command }.count, persists ? 1 : 0)
    if persists {
      assertOrganizationHistoryAccepted(await history.undo())
      XCTAssertEqual(retained.session.ingredientSections.first?.ingredients, ingredients)
      assertOrganizationHistoryAccepted(await history.redo())
      XCTAssertEqual(retained.session.ingredientSections.first?.ingredients, [ingredients[1]])
    } else {
      XCTAssertFalse(session.snapshot.canUndo)
    }
    await history.close()
  }

  private func loseRemovalReply(
    draftID: UUID, ingredientID: RecipeIngredient.ID, drafts: RecipeDrafts, fixture: HistoryFixture
  ) async throws {
    let pending = fixture.historyURL.appendingPathExtension("draft-pending.json")
    let product = RecipeDraftHistoryHost(drafts: drafts, scope: fixture.scope, pendingURL: pending)
    let handler = LostDraftReplyHost(product: product)
    let family = try product.operation().erased.operation
    let operation = try HistoryOperation(operation: family, commandCodec: .json(), effectCodec: .json(),
      handler: handler, fingerprint: { try OrganizationCoding.digest($0) })
    let sessions = HistorySessions()
    let session = await sessions.open(configuration: HistorySessionConfiguration(
      historyURL: fixture.historyURL, scope: fixture.scope.identity, workingIdentity: fixture.scope.workingIdentity,
      mode: .create, limits: HistoryLimits(maxUndoGroups: 100)), lease: handler, operations: [operation.erased])
    let commands = try session.commands(for: operation)
    let request = RecipeDraftHistoryRequest(draftID: draftID, command: .removeIngredient(ingredientID))
    let result = await commands.submit(request)
    guard case .unresolved = result else {
      XCTFail("The draft committed locally, but UndoKit must not have received its reply")
      await session.close()
      return
    }
    await session.close()
  }
}

/// Contacts the real draft authority but withholds its successful result from
/// UndoKit, leaving recovery to the production router after reopening.
@MainActor
private final class LostDraftReplyHost: MainActorHistoryOperationHandler, HistoryHostLease {
  typealias Command = RecipeDraftHistoryRequest
  typealias Effect = RecipeDraftHistoryChange

  private let product: RecipeDraftHistoryHost
  init(product: RecipeDraftHistoryHost) { self.product = product }
  func open(_ mode: HistoryOpenMode) async throws {}
  func close() async throws {}

  func apply(_ commands: [(UUID, RecipeDraftHistoryRequest)], context: HistoryOperationContext)
    async -> HistoryTypedOutcome<RecipeDraftHistoryChange> {
    let outcome = await product.apply(commands, context: context)
    if case .accepted = outcome { return .unresolved }
    return outcome
  }

  func undo(_ effects: [(UUID, RecipeDraftHistoryChange)], context: HistoryOperationContext)
    async -> HistoryTypedOutcome<RecipeDraftHistoryChange> { await product.undo(effects, context: context) }

  func redo(_ effects: [(UUID, RecipeDraftHistoryChange)], context: HistoryOperationContext)
    async -> HistoryTypedOutcome<RecipeDraftHistoryChange> { await product.redo(effects, context: context) }

  func outcome(for token: HistoryToken) async -> HistoryTypedOutcome<RecipeDraftHistoryChange> {
    await product.outcome(for: token)
  }
}

@MainActor
private final class InterruptedDraftStore: RecipeEditingStoring {
  private let base: FileRecipeEditingStore
  var rejectWrites = false
  init(base: FileRecipeEditingStore) { self.base = base }

  func load() throws -> [RecipeEditingRecord] { try base.load() }
  func save(_ drafts: [RecipeEditingRecord]) throws {
    if rejectWrites { throw CocoaError(.fileWriteNoPermission) }
    try base.save(drafts)
  }
}
