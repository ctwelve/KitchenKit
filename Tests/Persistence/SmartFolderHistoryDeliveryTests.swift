// Kitchen Memory
// Copyright © 2026 the Kitchen Memory contributors.
// SPDX-License-Identifier: MIT

import Foundation
@testable import KitchenKit
import CoreData
import Testing
import UndoKit
import XCTest

@MainActor
struct SmartFolderHistoryDeliveryTests {
  @Test func acceptedAndReplayedDeliveryUsesOneOperationEvenAfterRelaunch() async throws {
    let fixture = try makeFixture()
    defer { fixture.removeFiles() }
    let history = fixture.history()
    try await history.open(scope: fixture.scope, historyURL: fixture.historyURL)
    let first = try await history.changeSmartFolder(.create(fixture.id, fixture.definition))
    guard case .accepted = first else { Issue.record("Create was not accepted"); return }
    #expect(history.latestSmartFolderReceiptID != nil)
    let original = try #require(fixture.service.load().first)
    let rename = try SmartFolderCommand.rename(original, to: "Lunch")
    guard case .accepted = try await history.changeSmartFolder(rename) else {
      Issue.record("Rename was not accepted")
      return
    }
    let renamed = try #require(fixture.service.load().first)
    guard case .accepted = try await history.changeSmartFolder(.delete(renamed)) else {
      Issue.record("Delete was not accepted")
      return
    }
    await history.close()

    let reopened = fixture.history()
    try await reopened.open(scope: fixture.scope, historyURL: fixture.historyURL)
    for expected in ["Lunch", "Dinner", nil] as [String?] {
      guard case .accepted = await reopened.undo() else { Issue.record("Undo was not accepted"); return }
      #expect(try fixture.service.load().first?.definition?.name == expected)
    }
    guard case .accepted = await reopened.redo() else { Issue.record("Redo was not accepted"); return }
    let restored = try #require(fixture.service.load().first)
    #expect(restored.id == fixture.id)
    try fixture.repository.append(.init(folderID: fixture.id, parents: restored.frontier, choice: .deleted),
                                  in: fixture.kitchenID)
    guard case .rejected = await reopened.undo() else { Issue.record("Stale Undo changed evidence"); return }
    #expect(try fixture.service.load().isEmpty)
    await reopened.close()
  }

  @Test func interruptedReceiptIsOwnedByTheCorrectFamilyAndUnknownLookupNeverReappliesACommand() async throws {
    let fixture = try makeFixture()
    defer { fixture.removeFiles() }
    let host = fixture.host()
    _ = try host.operation()
    let token = fixture.token(1)
    let member = UUID()
    let request = SmartFolderHistoryRequest(group: UUID(), command: .create(fixture.id, fixture.definition))
    let delivered = await host.apply([(member, request)], context: .init(token: token))
    guard case .accepted(let original) = delivered else { Issue.record("Initial write failed"); return }

    let reopened = fixture.host()
    _ = try reopened.operation()
    #expect(reopened.ownsPendingOutcome(for: token))
    #expect(!reopened.ownsPendingOutcome(for: fixture.token(2)))
    guard case .unresolved = await reopened.outcome(for: fixture.token(2)) else {
      Issue.record("Unknown token was treated as a terminal outcome")
      return
    }
    let replay = await reopened.apply([(member, request)], context: .init(token: token))
    guard case .accepted(let evidence) = replay else { Issue.record("Lost reply could not be reconciled"); return }
    #expect(evidence.first?.undo.group == original.first?.undo.group)
    #expect(try fixture.repository.operations(for: fixture.id, in: fixture.kitchenID).count == 1)
    try CoreDataKitchenResetRepository(modelContainer: fixture.container).reset(kitchenID: fixture.kitchenID, to: [])
    let noCommit = await fixture.loadOutcome(token)
    guard case .rejected = noCommit else { Issue.record("Sidecar alone proved a Save that was absent"); return }

    try FileManager.default.removeItem(at: fixture.sidecarURL)
    let noSidecar = await fixture.loadOutcome(token)
    guard case .unresolved = noSidecar else { Issue.record("No receipt must not claim rejection"); return }
    #expect(try fixture.service.load().isEmpty)
  }

  @Test func committedOperationReconstructsExactUndoAfterTheLocalSidecarIsLost() async throws {
    let fixture = try makeFixture()
    defer { fixture.removeFiles() }
    let host = fixture.host()
    let create = SmartFolderHistoryRequest(group: UUID(), command: .create(fixture.id, fixture.definition))
    let firstToken = fixture.token(1)
    let firstMember = UUID()
    guard case .accepted = await host.apply([(firstMember, create)], context: .init(token: firstToken)) else {
      Issue.record("Create was not accepted")
      return
    }
    let original = try #require(fixture.service.load().first)
    let rename = SmartFolderHistoryRequest(group: UUID(), command: try .rename(original, to: "Breakfast"))
    let renameToken = fixture.token(2)
    let renameMember = UUID()
    guard case .accepted = await host.apply([(renameMember, rename)], context: .init(token: renameToken)) else {
      Issue.record("Rename was not accepted")
      return
    }
    try FileManager.default.removeItem(at: fixture.sidecarURL)
    let reopened = fixture.host()
    _ = try reopened.operation()
    #expect(reopened.ownsPendingOutcome(for: renameToken))
    guard case .accepted(let reconstructed) = await reopened.outcome(for: renameToken),
          case .accepted(let older) = await reopened.outcome(for: firstToken) else {
      Issue.record("A committed delivery could not be reconstructed")
      return
    }
    #expect(reconstructed.first?.memberID == renameMember)
    #expect(older.first?.memberID == firstMember)
    let undoEvidence = try #require(reconstructed.first?.undo)
    let undoToken = fixture.token(3)
    let replay = HistoryOperationContext(token: undoToken)
    guard case .accepted = await reopened.undo([(renameMember, undoEvidence)], context: replay),
          case .accepted = await reopened.undo([(renameMember, undoEvidence)], context: replay) else {
      Issue.record("Reconstructed Undo or its retry was not accepted")
      return
    }
    #expect(try fixture.service.load().first?.definition == fixture.definition)
    try FileManager.default.removeItem(at: fixture.sidecarURL)
    guard case .accepted(let compensation) = await fixture.loadOutcome(undoToken) else {
      Issue.record("Committed compensation could not be reconstructed")
      return
    }
    #expect(compensation.first?.undo.before == reconstructed.first?.undo.before)
    #expect(compensation.first?.redo.after == reconstructed.first?.redo.after)
  }

  @Test func unsafeSubmissionsAndMismatchedReceiptsNeverWriteAnUnrelatedFolder() async throws {
    let fixture = try makeFixture()
    defer { fixture.removeFiles() }
    let host = fixture.host()
    let command = SmartFolderHistoryRequest(group: UUID(), command: .create(fixture.id, fixture.definition))
    let token = fixture.token(1)
    let foreignContext = HistoryOperationContext(token: fixture.token(1, scope: UUID()))
    guard case .rejected = await host.apply([], context: .init(token: token)),
          case .rejected = await host.undo([], context: .init(token: token)),
          case .unresolved = await host.apply([(UUID(), command)], context: foreignContext)
    else { Issue.record("Invalid submission did not fail safely"); return }
    #expect(try fixture.service.load().isEmpty)

    let collision = SmartFolderOperation.ID(rawValue: OrganizationHistoryToken(token).receiptID)
    try fixture.repository.append(.init(id: collision, folderID: fixture.id, parents: [],
                                       choice: .definition(fixture.definition)), in: fixture.kitchenID)
    let original = try #require(fixture.service.load().first)
    let sameValue = SmartFolderHistoryRequest(group: UUID(), command: .update(original, to: fixture.definition))
    let unchanged = HistoryOperationContext(token: fixture.token(2))
    guard case .rejected = await host.apply([(UUID(), sameValue)], context: unchanged) else {
      Issue.record("A no-op entered history")
      return
    }
    guard case .rejected = await host.apply([(UUID(), command)], context: .init(token: fixture.token(3))) else {
      Issue.record("Stale create entered history")
      return
    }
    let proposed = try SmartFolderCommand.rename(original, to: "Not accepted")
    let newValue = SmartFolderHistoryRequest(group: UUID(), command: proposed)
    guard case .unresolved = await host.apply([(UUID(), newValue)], context: .init(token: token)),
          case .unresolved = await fixture.loadOutcome(token) else {
      Issue.record("Mismatched retained identity was treated as a completed operation")
      return
    }
    #expect(try fixture.service.load().first?.definition == fixture.definition)
    #expect(!FileManager.default.fileExists(atPath: fixture.sidecarURL.path))
    guard case .accepted = await host.apply([(UUID(), newValue)], context: .init(token: fixture.token(4))) else {
      Issue.record("A fresh, valid token did not create the sidecar fixture")
      return
    }
    let foreign = SmartFolderHistoryHost(service: fixture.service, scope: fixture.scope.replacingKitchen(),
                                        url: fixture.sidecarURL)
    #expect(throws: RecipeOrganizationHistoryError.invalidScope) { try foreign.operation() }
    let otherScene = SmartFolderHistoryHost(service: fixture.service, scope: fixture.scope.replacingScene(),
                                           url: fixture.sidecarURL)
    #expect(throws: RecipeOrganizationHistoryError.invalidScope) { try otherScene.operation() }
    try FileManager.default.removeItem(at: fixture.sidecarURL)
    guard case .unresolved = await fixture.loadOutcome(token) else {
      Issue.record("An untracked operation reused as a token was treated as accepted")
      return
    }
  }

  @Test func aCommittedReceiptWhoseCausalAnchorHasNotArrivedRemainsUnresolved() async throws {
    let fixture = try makeFixture()
    defer { fixture.removeFiles() }
    let token = fixture.token(1)
    let operationID = SmartFolderOperation.ID(rawValue: OrganizationHistoryToken(token).receiptID)
    let anchor = SmartFolderOperation.ID()
    let choice = SmartFolderOperation.Choice.definition(fixture.definition)
    let stamp = SmartFolderOperation.History(group: UUID(), timeline: token.generation, forward: true,
                                             member: UUID(), anchor: anchor)
    try fixture.repository.append(.init(id: operationID, folderID: fixture.id, parents: [anchor],
                                       choices: [choice], history: stamp), in: fixture.kitchenID)
    let host = fixture.host()
    #expect(host.ownsPendingOutcome(for: token))
    guard case .unresolved = await host.outcome(for: token) else {
      Issue.record("Partial receipt history produced a conclusive result")
      return
    }
    #expect(try fixture.service.load().first?.definition == nil)
    let different = try SmartFolderDefinition(name: "Different", query: fixture.definition.query)
    try fixture.repository.append(.init(id: anchor, folderID: fixture.id, parents: [],
                                       choices: [.definition(different)], history: stamp), in: fixture.kitchenID)
    guard case .unresolved = await host.outcome(for: token) else {
      Issue.record("The retained receipt disagreed with the anchor's accepted intent")
      return
    }
  }

  @Test func anUnreadableOrConflictingReceiptIsNeverPassedToAnotherHistoryFamily() async throws {
    let fixture = try makeFixture()
    defer { fixture.removeFiles() }
    let host = fixture.host()
    let token = fixture.token(1)
    let member = UUID()
    let request = SmartFolderHistoryRequest(group: UUID(), command: .create(fixture.id, fixture.definition))
    guard case .accepted(let accepted) = await host.apply([(member, request)], context: .init(token: token)) else {
      Issue.record("The initial Create was not accepted")
      return
    }
    #expect(!host.ownsPendingOutcome(for: fixture.token(2, scope: UUID())))

    let undo = try #require(accepted.first?.undo)
    let operationID = SmartFolderOperation.ID(rawValue: OrganizationHistoryToken(token).receiptID)
    let context = fixture.container.newSiblingContext()
    context.insert(try SmartFolderEvidenceRecord(
      .init(id: operationID, folderID: fixture.id, parents: [], choice: .deleted), in: fixture.kitchenID
    ))
    try context.save()
    guard case .unresolved = await host.outcome(for: token),
          case .unresolved = await host.undo([(member, undo)], context: .init(token: fixture.token(2))) else {
      Issue.record("A competing durable receipt was treated as conclusive")
      return
    }
    try FileManager.default.removeItem(at: fixture.sidecarURL)
    let reopened = fixture.host()
    _ = try reopened.operation()
    #expect(reopened.ownsPendingOutcome(for: token))
    guard case .unresolved = await reopened.outcome(for: token) else {
      Issue.record("An unreadable receipt was passed to another history family")
      return
    }
  }
}

@MainActor
final class SmartFolderOwnerAdmissionTests: XCTestCase {
  func testRetiringTheSceneCancelsAnUnpreparedSmartFolderCreation() async throws {
    let fixture = try HistoryFixture()
    defer { fixture.removeFiles() }
    let service = SmartFolders(kitchenID: fixture.kitchenID,
      repository: CoreDataSmartFolderRepository(modelContainer: fixture.container))
    let definition = try SmartFolderDefinition(name: "Dinner", query: SmartFolderQuery(locale: .current))
    let waiting = expectation(description: "The Smart Folder creation waits for the owner")
    var admitted = true
    var resume: CheckedContinuation<Bool, Never>?
    let admission = HistoryOwnerAdmission(isAdmitted: { admitted }, waitForAdmission: {
      await withCheckedContinuation {
        resume = $0
        waiting.fulfill()
      }
    })
    let history = RecipeOrganizationHistory(repository: fixture.repository, smartFolders: service,
                                            ownerAdmission: admission)
    try await history.open(scope: fixture.scope, historyURL: fixture.historyURL)
    admitted = false
    let creation = Task { try await history.changeSmartFolder(.create(.init(), definition)) }

    await fulfillment(of: [waiting], timeout: 2)
    XCTAssertTrue(try service.load().isEmpty)
    resume?.resume(returning: false)

    let result = try await creation.value
    XCTAssertEqual(result, .rejected)
    XCTAssertTrue(try service.load().isEmpty)
    XCTAssertFalse(try XCTUnwrap(history.session).status.canUndo)
    await history.close()
  }
}

extension SmartFolderHistoryDeliveryTests {
  private func makeFixture() throws -> Fixture {
    let container = try KitchenMemorySchema.makeContainer(inMemory: true)
    let kitchen = Kitchen(name: "Kitchen")
    try CoreDataRecipeRepository(modelContainer: container).save(kitchen)
    let store = CoreDataSmartFolderRepository(modelContainer: container)
    let service = SmartFolders(kitchenID: kitchen.id, repository: store)
    let scope = RecipeOrganizationHistoryScope(ownerID: KitchenOwner.ID(rawValue: "local:test"), storeID: "memory",
                                               kitchenID: kitchen.id, logicalSceneID: UUID())
    let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    let query = SmartFolderQuery(locale: Locale(identifier: "en_US"))
    return Fixture(container: container, repository: store, service: service, scope: scope, directory: directory,
                   definition: try SmartFolderDefinition(name: "Dinner", query: query))
  }

  private struct Fixture {
    let container: NSPersistentContainer
    let repository: CoreDataSmartFolderRepository
    let service: SmartFolders
    let scope: RecipeOrganizationHistoryScope
    let directory: URL
    let definition: SmartFolderDefinition
    let id = SmartFolder.ID()
    let generation = UUID()

    var kitchenID: Kitchen.ID { scope.kitchenID }
    var historyURL: URL { directory.appending(path: "History.sqlite") }
    var sidecarURL: URL { historyURL.appendingPathExtension("smart-folder-pending.json") }

    func token(_ sequence: Int64, scope replacement: UUID? = nil) -> UndoKit.HistoryToken {
      .init(scope: replacement ?? scope.identity, generation: generation, sequence: sequence, command: UUID())
    }

    @MainActor func host() -> SmartFolderHistoryHost {
      .init(service: service, scope: scope, url: sidecarURL)
    }

    @MainActor func history() -> RecipeOrganizationHistory {
      .init(repository: CoreDataRecipeOrganizationRepository(modelContainer: container), smartFolders: service)
    }

    @MainActor func loadOutcome(_ token: UndoKit.HistoryToken) async -> HistoryTypedOutcome<SmartFolderHistoryEffect> {
      let reopened = host()
      do { _ = try reopened.operation() } catch { return .unresolved }
      return await reopened.outcome(for: token)
    }

    func removeFiles() { try? FileManager.default.removeItem(at: directory) }
  }
}

private extension RecipeOrganizationHistoryScope {
  func replacingKitchen() -> Self {
    .init(ownerID: ownerID, storeID: storeID, kitchenID: .init(), logicalSceneID: logicalSceneID)
  }

  func replacingScene() -> Self {
    .init(ownerID: ownerID, storeID: storeID, kitchenID: kitchenID, logicalSceneID: UUID())
  }
}
