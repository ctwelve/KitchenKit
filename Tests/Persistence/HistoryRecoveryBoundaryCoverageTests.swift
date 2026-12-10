// Kitchen Memory
// Copyright © 2026 the Kitchen Memory contributors.
// SPDX-License-Identifier: MIT

import Foundation
@testable import KitchenKit
import CoreData
import UndoKit
import XCTest

@MainActor
final class HistoryRecoveryBoundaryCoverageTests: XCTestCase {
  func testPhotoRecoveryRefusesABatchWithAReplacedFactIdentity() async throws {
    let fixture = try ProgressHistoryFixture()
    defer { fixture.base.removeFiles() }
    let repository = fixture.base.repository
    let scope = fixture.base.scope
    let store = SessionPhotoStagingStore(directory: fixture.base.directory.appendingPathComponent("PhotoStage"))
    let photo = try SessionPhotoInput(jpeg: makeSessionPhotoJPEGFixture(), caption: "Soup")
    let batch = try store.stage([photo], sessionID: fixture.id, failedSelections: 0, at: Date())
    let change = try XCTUnwrap(repository.prepareHistoryPhoto(fixture.id, operation: .attach(batch), in: scope))
    let history = RecipeOrganizationHistory(repository: repository, photoStaging: store)
    try await history.open(scope: scope, historyURL: fixture.base.historyURL)
    let identity = try XCTUnwrap(history.session?.configuration?.scope)
    let token = HistoryToken(scope: identity, generation: UUID(), sequence: 1, command: UUID())
    let exact = try repository.prepareHistoryDelivery(change, memberID: UUID(), token: token, in: scope)
    var damaged = exact
    let original = try XCTUnwrap(exact.sessionFact)
    damaged.sessionFact = .init(id: .init(), authoredAt: original.authoredAt,
                                heads: original.heads, payload: original.payload)

    XCTAssertThrowsError(try repository.acceptPhotoHistory(damaged, inputs: [photo])) {
      XCTAssertEqual($0 as? RecipeOrganizationHistoryError, .invalidEvidence)
    }
    XCTAssertTrue(try fixture.session().photos.isEmpty)
    XCTAssertNil(try repository.historyReceipt(for: token, in: scope))
    XCTAssertEqual(try store.load(), [batch])
    _ = try repository.acceptPhotoHistory(exact, inputs: [photo])
    XCTAssertEqual(try fixture.session().photos.map(\.id), [photo.photo.id])
    await history.close()
  }

  func testUnavailableLocalDeliveryLocationDoesNotProveAnEmptyQueue() throws {
    let fixture = try HistoryFixture()
    defer { fixture.removeFiles() }
    let url = try XCTUnwrap(URL(string: "unsupported-kitchenmemory-storage://queue/delivery"))
    let staging = SessionPhotoStagingStore(directory: url)
    XCTAssertThrowsError(try staging.load())
    XCTAssertThrowsError(try staging.reset())
    XCTAssertThrowsError(try RecipeOrganizationHistory.pendingSessionID(in: fixture.scope, historyURL: url))
  }

  func testRestorationCannotReuseAnOlderDeletionIdentity() async throws {
    let fixture = try ProgressHistoryFixture()
    defer { fixture.base.removeFiles() }
    let kitchen = fixture.base.kitchenID
    let session = fixture.id
    let target = SessionDeletion.ID()
    let restore = RestoreCookingSessionIntention.ID()
    let peer = try CoreDataCookingSessionRepository(modelContainer: KitchenMemorySchema.makeContainer(inMemory: true))
    let root = try XCTUnwrap(fixture.repository.evidence(id: session)?.roots.first)
    try peer.append(.start(root))
    let peerService = CookingSessions(kitchenID: kitchen, recipeRepository: fixture.base.recipes,
                                      sessionRepository: peer)
    _ = try peerService.perform(.delete(.init(deletionID: target, sessionID: session, deletedAt: Date())))
    _ = try peerService.perform(.restore(.init(id: restore, sessionID: session, restoredAt: Date(),
                                               observedDeletionIDs: [target])))
    let generated = try XCTUnwrap(peer.evidence(id: session)?.restorations.first?.id)
    let older = SessionDeletion.ID(rawValue: generated.rawValue)
    let sessions = fixture.sessions
    _ = try sessions.perform(.delete(.init(deletionID: older, sessionID: session, deletedAt: Date())))
    _ = try sessions.perform(.restore(.init(id: .init(), sessionID: session, restoredAt: Date(),
                                           observedDeletionIDs: [older])))
    _ = try sessions.perform(.delete(.init(deletionID: target, sessionID: session, deletedAt: Date())))
    let before = try fixture.repository.evidence(id: session)
    let repository = fixture.base.repository
    let scope = fixture.base.scope
    let history = RecipeOrganizationHistory(repository: repository)
    try await history.open(scope: scope, historyURL: fixture.base.historyURL)
    let change = try XCTUnwrap(repository.prepareHistoryDisposition(session, deleting: false,
      intentionID: restore.rawValue, observedDeletionIDs: [target], in: scope))
    let token = HistoryToken(scope: try XCTUnwrap(history.session?.configuration?.scope),
                             generation: UUID(), sequence: 1, command: UUID())
    let delivery = try repository.prepareHistoryDelivery(change, memberID: UUID(), token: token, in: scope)

    XCTAssertThrowsError(try repository.acceptHistory(delivery)) {
      XCTAssertEqual($0 as? RecipeOrganizationHistoryError, .ineligible)
    }
    XCTAssertEqual(try fixture.repository.evidence(id: session), before)
    XCTAssertNil(try repository.historyReceipt(for: token, in: scope))
    await history.close()
  }

  func testPendingDeleteCannotDeleteAgainAfterTheSameScenesRedo() async throws {
    let fixture = try ProgressHistoryFixture()
    defer { fixture.base.removeFiles() }
    let repository = fixture.base.repository
    let scope = fixture.base.scope
    let history = RecipeOrganizationHistory(repository: repository)
    try await history.open(scope: scope, historyURL: fixture.base.historyURL)
    assertOrganizationHistoryAccepted(try await history.disposition(fixture.id, deleting: true))
    assertOrganizationHistoryAccepted(await history.undo())
    XCTAssertEqual(try fixture.session().disposition, .ordinary)
    let pending = try XCTUnwrap(repository.prepareHistoryDisposition(fixture.id, deleting: true,
      intentionID: UUID(), observedDeletionIDs: [], in: scope))

    guard case let .accepted(redone) = await history.redo() else {
      await history.close()
      XCTFail("Expected Redo to delete the Session again")
      return
    }
    let token = HistoryToken(scope: redone.token.scope, generation: redone.token.generation,
      sequence: redone.token.sequence + 1, command: UUID())
    let delivery = try repository.prepareHistoryDelivery(pending, memberID: UUID(), token: token, in: scope)
    let retained = try fixture.repository.evidence(id: fixture.id)
    XCTAssertEqual(try fixture.session().disposition, .deleted(needsAttention: false))

    XCTAssertThrowsError(try repository.acceptHistory(delivery)) {
      XCTAssertEqual($0 as? RecipeOrganizationHistoryError, .ineligible)
    }
    XCTAssertEqual(try fixture.repository.evidence(id: fixture.id), retained)
    XCTAssertNil(try repository.historyReceipt(for: token, in: scope))
    assertOrganizationHistoryAccepted(await history.undo())
    XCTAssertEqual(try fixture.session().disposition, .ordinary)
    await history.close()
  }

  func testIncompleteDependencyEvidencePreventsDeletingAComponent() throws {
    let fixture = try HistoryFixture()
    defer { fixture.removeFiles() }
    let source = try XCTUnwrap(fixture.recipes.recipe(id: fixture.recipeID))
    let link = RecipeComponentLink(recipeID: source.id, revisionID: source.revision.id,
      quantity: .init(originalText: "One portion"), chosenRatio: .init(numerator: 1))
    let parent = try RecipeEditor(repository: fixture.recipes).create(in: fixture.kitchenID,
      from: RecipeDraft(title: "Meal", components: [link]))
    let context = fixture.container.newSiblingContext()
    let revisionID = parent.revision.id.rawValue
    let record = try XCTUnwrap(context.fetch(RecipeRevisionRecord.request(
      predicate: NSPredicate(format: "id == %@", revisionID as NSUUID))).first)
    let retained = try XCTUnwrap(record.componentsData)
    record.componentsData = Data("Incomplete synchronized payload".utf8)
    try context.save()

    let deletion = RecipeDeleteCommand(kitchenID: fixture.kitchenID, recipeID: source.id)
    XCTAssertThrowsError(try fixture.recipes.delete(deletion)) {
      XCTAssertEqual($0 as? RecipeComponentError, .dependencyEvidenceUnavailable)
    }
    XCTAssertEqual(try fixture.recipes.recipe(id: source.id)?.revision, source.revision)

    record.componentsData = retained
    try context.save()
    let reloaded = CoreDataRecipeRepository(modelContainer: fixture.container)
    XCTAssertEqual(try reloaded.currentComponentDependents(of: source.id, in: fixture.kitchenID), [parent.id])
    XCTAssertThrowsError(try reloaded.delete(deletion)) {
      XCTAssertEqual($0 as? RecipeComponentError, .maintainedDependents([parent.id]))
    }
  }
}
