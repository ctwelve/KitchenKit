// Kitchen Memory
// Copyright © 2026 the Kitchen Memory contributors.
// SPDX-License-Identifier: MIT

import CoreData
import Foundation
@testable import KitchenKit
import UndoKit
import XCTest

@MainActor
final class SceneHistoryMigrationTests: XCTestCase {
  // A synthetic HistoryFixture from a7e84f4 with UndoKit 0.2.2. Move Soup to
  // Meals, close both writers, then compress the two checkpointed files with LZFSE.
  private let scope = RecipeOrganizationHistoryScope(ownerID: .init(rawValue: "test-owner"), storeID: "local-test",
    kitchenID: .init(rawValue: UUID(uuidString: "3B5815DE-D6C1-4AB9-B125-D4686094DD37")!),
    logicalSceneID: UUID(uuidString: "2E8F7E30-C221-438A-A7BB-F9B6448071CC")!)
  private let recipe = Recipe.ID(rawValue: UUID(uuidString: "53BAC761-3700-45E6-968B-653090EE9BF0")!)
  private let folder = Folder.ID(rawValue: UUID(uuidString: "60192744-AACF-4125-A529-73A6F9646DD3")!)
  private let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  private var source: URL { directory.appendingPathComponent("History.sqlite") }
  private var destination: URL { source.appendingPathExtension("v2.sqlite") }
  private var marker: URL { source.appendingPathExtension("v2-active") }

  private func restore() throws -> CoreDataRecipeOrganizationRepository {
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    addTeardownBlock { [directory] in try FileManager.default.removeItem(at: directory) }
    for name in ["History.sqlite", "Kitchen.store"] {
      let fixture = try XCTUnwrap(Bundle.module.url(forResource: name, withExtension: "lzfse", subdirectory: "HistoryV1"))
      let bytes = try NSData(contentsOf: fixture).decompressed(using: .lzfse)
      try bytes.write(to: directory.appendingPathComponent(name), options: .atomic)
    }
    let container = try KitchenMemorySchema.makeContainer(storeURL: directory.appendingPathComponent("Kitchen.store"))
    // XCTest runs teardown blocks in reverse order. Detach SQLite before removing its files.
    addTeardownBlock { [coordinator = container.persistentStoreCoordinator] in
      for store in coordinator.persistentStores { try coordinator.remove(store) }
    }
    return CoreDataRecipeOrganizationRepository(modelContainer: container)
  }

  func testV1MigrationPreservesTheAcceptedMoveAndReopensTheSameTimeline() async throws {
    let repository = try restore()
    let history = RecipeOrganizationHistory(repository: repository)
    let original = try Data(contentsOf: source)
    try await history.open(scope: scope, historyURL: source)
    XCTAssertEqual(history.session?.snapshot.generation, UUID(uuidString: "6DA2EA52-8329-4B75-BC94-87D711A0D06F"))
    XCTAssertEqual(try repository.load(in: scope.kitchenID).folders.primaryFolder(for: recipe), folder)
    let archive = source.appendingPathExtension("retired").appendingPathComponent("History.sqlite")
    XCTAssertEqual(try Data(contentsOf: archive), original)
    XCTAssertTrue(FileManager.default.fileExists(atPath: marker.path))
    assertOrganizationHistoryAccepted(await history.undo())
    XCTAssertNil(try repository.load(in: scope.kitchenID).folders.primaryFolder(for: recipe))
    await history.close()
    try await history.open(scope: scope, historyURL: source)
    assertOrganizationHistoryAccepted(await history.redo())
    XCTAssertEqual(try repository.load(in: scope.kitchenID).folders.primaryFolder(for: recipe), folder)
    await history.close()
    XCTAssertFalse(FileManager.default.fileExists(atPath: source.path))
  }

  func testMigratedTimelineKeepsTheOriginalPendingDeliveryLocation() async throws {
    let repository = ControlledHistoryRepository(try restore())
    let history = RecipeOrganizationHistory(repository: repository)
    try await history.open(scope: scope, historyURL: source)
    repository.failNextAcceptance = true
    guard case .unresolved = try await history.move([recipe], to: nil) else {
      return XCTFail("Expected an unresolved move")
    }
    let frozen = try XCTUnwrap(repository.deliveries.first)
    let pending = source.appendingPathExtension("organization-pending.json")
    XCTAssertTrue(FileManager.default.fileExists(atPath: pending.path))
    await history.close()
    try await history.open(scope: scope, historyURL: source)
    let result = try await history.retryPending()
    assertOrganizationHistoryAccepted(try XCTUnwrap(result))
    XCTAssertEqual(repository.deliveries, [frozen, frozen])
    XCTAssertFalse(FileManager.default.fileExists(atPath: pending.path))
    await history.close()
  }

  func testRetryAfterRetirementAndMissingActiveStoreNeverCreateAnEmptyTimeline() async throws {
    let history = RecipeOrganizationHistory(repository: try restore())
    try await HistoryStore.migrate(from: source, to: destination, workingIdentity: scope.workingIdentity)
    try await history.open(scope: scope, historyURL: source)
    XCTAssertTrue(try XCTUnwrap(history.session).status.canUndo)
    await history.close()
    try FileManager.default.moveItem(at: destination, to: directory.appendingPathComponent("Missing.sqlite"))
    try await history.open(scope: scope, historyURL: source)
    XCTAssertEqual(history.session?.status.issue?.cause, .missingHistory)
    await history.close()
    XCTAssertFalse(FileManager.default.fileExists(atPath: source.path))
    XCTAssertFalse(FileManager.default.fileExists(atPath: destination.path))
  }

  func testRefusedAdmissionAndUnrelatedDestinationPreserveSource() async throws {
    let repository = try restore()
    let original = try Data(contentsOf: source)
    let refused = RecipeOrganizationHistory(repository: repository,
      ownerAdmission: HistoryOwnerAdmission(isAdmitted: { false }, waitForAdmission: { false }))
    do {
      try await refused.open(scope: scope, historyURL: source)
      XCTFail("Retired owners cannot upgrade history")
    } catch RecipeOrganizationHistoryError.invalidScope {}
    XCTAssertFalse(FileManager.default.fileExists(atPath: destination.path))
    let history = RecipeOrganizationHistory(repository: repository)
    let other = Data("unrelated".utf8)
    try other.write(to: destination)
    do {
      try await history.open(scope: scope, historyURL: source)
      XCTFail("A filename does not prove that migration succeeded")
    } catch let error as HistoryFailure { XCTAssertEqual(error.cause, .identityConflict) }
    XCTAssertEqual(try Data(contentsOf: source), original)
    XCTAssertEqual(try Data(contentsOf: destination), other)
    XCTAssertFalse(FileManager.default.fileExists(atPath: marker.path))
  }

  func testMismatchedActivationMarkerBlocksOpening() async throws {
    let history = RecipeOrganizationHistory(repository: try restore())
    try Data("another scene".utf8).write(to: marker)
    do {
      try await history.open(scope: scope, historyURL: source)
      XCTFail("Refuse conflicting migration evidence")
    } catch RecipeOrganizationHistoryError.invalidEvidence {}
    XCTAssertNil(history.session)
  }
}
