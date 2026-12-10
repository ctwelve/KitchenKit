// Kitchen Memory
// Copyright © 2026 the Kitchen Memory contributors.
// SPDX-License-Identifier: MIT

import Foundation
@testable import KitchenKit
import CoreData
import XCTest

@MainActor
final class KitchenOwnershipConvergenceTests: XCTestCase {
  func testConvergenceRehomesEveryKitchenScopedRecordAndCreatesPersonalKitchen() throws {
    let container = try KitchenMemorySchema.makeContainer(inMemory: true)
    let context = container.newSiblingContext()
    let legacyKitchenID = UUID()
    let ownerID = KitchenOwner.ID(rawValue: "cloudkit:production:current-user")
    context.insert(KitchenRecord(id: legacyKitchenID, name: "Legacy"))
    context.insert(KitchenOwnershipRecord(
      id: legacyKitchenID,
      kitchenID: legacyKitchenID,
      ownerID: ownerID.rawValue
    ))
    insertKitchenScopedEvidence(into: context, kitchenID: legacyKitchenID)
    try context.save()
    let repository = CoreDataRecipeRepository(modelContainer: container)
    let personalKitchen = Kitchen(
      id: KitchenBootstrapService.personalKitchenID,
      ownerID: ownerID,
      name: "Legacy"
    )

    try repository.convergeKitchens(into: personalKitchen, ownedBy: ownerID)
    let renamedKitchen = Kitchen(id: personalKitchen.id, ownerID: ownerID, name: "Renamed")
    try repository.save(renamedKitchen)

    let reader = container.newSiblingContext()
    let destinationID = personalKitchen.id.rawValue
    XCTAssertEqual(try reader.fetch(RecipeDeletionRecord.request()).map(\.kitchenID), [destinationID])
    XCTAssertEqual(try reader.fetch(RecipeSaveRecord.request()).map(\.kitchenID), [destinationID])
    XCTAssertEqual(
      try reader.fetch(RecipeSelectionRecord.request()).map(\.kitchenID),
      [destinationID]
    )
    XCTAssertEqual(try reader.fetch(RecipePruneRecord.request()).map(\.kitchenID), [destinationID])
    XCTAssertEqual(
      try reader.fetch(RecipeDeletionResolutionRecord.request()).map(\.kitchenID),
      [destinationID]
    )
    XCTAssertEqual(try reader.fetch(CookingSessionRecord.request()).map(\.kitchenID), [destinationID])
    XCTAssertEqual(try reader.fetch(SessionFactRecord.request()).map(\.kitchenID), [destinationID])
    XCTAssertEqual(try reader.fetch(SessionClosureRecord.request()).map(\.kitchenID), [destinationID])
    XCTAssertEqual(try reader.fetch(SessionDeletionRecord.request()).map(\.kitchenID), [destinationID])
    XCTAssertEqual(
      try reader.fetch(SessionDeletionResolutionRecord.request()).map(\.kitchenID),
      [destinationID]
    )
    XCTAssertEqual(try repository.kitchens(), [renamedKitchen])
  }

  func testKitchenReadRejectsConflictingOwnerEvidence() throws {
    let container = try KitchenMemorySchema.makeContainer(inMemory: true)
    let context = container.newSiblingContext()
    let kitchenID = Kitchen.ID()
    context.insert(KitchenRecord(id: kitchenID.rawValue, name: "Home"))
    for owner in ["first", "second"] {
      context.insert(KitchenOwnershipRecord(
        id: UUID(),
        kitchenID: kitchenID.rawValue,
        ownerID: owner
      ))
    }
    try context.save()
    let repository = CoreDataRecipeRepository(modelContainer: container)

    XCTAssertThrowsError(try repository.kitchen(id: kitchenID)) { error in
      XCTAssertEqual(
        error as? KitchenMemoryPersistenceError,
        .kitchenOwnedByAnotherOwner(kitchenID: kitchenID)
      )
    }
  }

  func testRepeatedConvergencePreservesSettledOwnershipEvidence() throws {
    let container = try KitchenMemorySchema.makeContainer(inMemory: true)
    let context = container.newSiblingContext()
    let ownerID = KitchenOwner.ID(rawValue: "cloudkit:production:current-user")
    let personalKitchen = Kitchen(
      id: KitchenBootstrapService.personalKitchenID,
      ownerID: ownerID,
      name: "Home"
    )
    context.insert(KitchenRecord(id: personalKitchen.id.rawValue, name: "Old Name"))
    context.insert(KitchenOwnershipRecord(
      id: personalKitchen.id.rawValue,
      kitchenID: personalKitchen.id.rawValue,
      ownerID: ownerID.rawValue
    ))
    context.insert(KitchenOwnershipRecord(
      id: UUID(),
      kitchenID: personalKitchen.id.rawValue,
      ownerID: ownerID.rawValue
    ))
    try context.save()
    let canonicalOwnership = try XCTUnwrap(
      context.fetch(KitchenOwnershipRecord.request())
        .first { $0.id == personalKitchen.id.rawValue }
    )
    let firstPersistentID = canonicalOwnership.objectID
    let repository = CoreDataRecipeRepository(modelContainer: container)

    try repository.convergeKitchens(into: personalKitchen, ownedBy: ownerID)
    try repository.convergeKitchens(into: personalKitchen, ownedBy: ownerID)
    let secondReader = container.newSiblingContext()
    let secondOwnership = try XCTUnwrap(
      secondReader.fetch(KitchenOwnershipRecord.request()).first
    )

    XCTAssertEqual(secondOwnership.objectID, firstPersistentID)
    XCTAssertEqual(
      try secondReader.count(for: KitchenOwnershipRecord.request()),
      1
    )
    XCTAssertEqual(try repository.kitchen(id: personalKitchen.id), personalKitchen)
  }

  // One fixture intentionally enumerates every Kitchen-routed persistence family.
  // swiftlint:disable:next function_body_length
  private func insertKitchenScopedEvidence(into context: NSManagedObjectContext, kitchenID: UUID) {
    let sessionID = UUID()
    context.insert(RecipeDeletionRecord(
      id: UUID(),
      recipeID: UUID(),
      kitchenID: kitchenID
    ))
    let recipeID = UUID()
    context.insert(RecipeSaveRecord(
      id: UUID(), kitchenID: kitchenID, recipeID: recipeID, revisionID: UUID(),
      savedAt: .distantPast, ancestryFormatVersion: 1, parentRevisionIDsData: Data(),
      payloadManifestFormatVersion: 1, payloadManifestData: Data(),
      revisionFormatVersion: 1, revisionDigest: Data()
    ))
    context.insert(RecipeSelectionRecord(
      id: UUID(), kitchenID: kitchenID, recipeID: recipeID,
      selectedRevisionID: UUID(), selectedAt: .distantPast,
      frontierFormatVersion: 1, observedSelectionIDsData: Data()
    ))
    context.insert(RecipePruneRecord(
      id: UUID(), kitchenID: kitchenID, recipeID: recipeID,
      prunedAt: .distantPast, antiResurrectionUntil: .distantFuture,
      frontierFormatVersion: 1, frontierData: Data(), frontierDigest: Data()
    ))
    context.insert(RecipeDeletionResolutionRecord(
      id: UUID(), deletionID: UUID(), recipeID: recipeID, kitchenID: kitchenID
    ))
    context.insert(CookingSessionRecord(
      id: sessionID,
      kitchenID: kitchenID,
      recipeID: UUID(),
      recipeRevisionID: UUID(),
      startedAt: .now,
      snapshotFormatVersion: 1,
      snapshotData: Data(),
      snapshotDigest: Data(),
      sourceSessionID: nil,
      sourceClosureID: nil
    ))
    context.insert(SessionFactRecord(
      id: UUID(), sessionID: sessionID, kitchenID: kitchenID, kind: "note",
      targetSnapshotElementID: nil, authoredAt: .now,
      causalHeadsFormatVersion: 1, causalHeadsData: Data(),
      payloadFormatVersion: 1, payloadData: Data(), payloadDigest: Data()
    ))
    context.insert(SessionClosureRecord(
      id: UUID(), sessionID: sessionID, kitchenID: kitchenID, finishedAt: .now,
      causalHeadsFormatVersion: 1, causalHeadsData: Data(),
      snapshotFormatVersion: 1, snapshotDigest: Data(),
      projectionFormatVersion: 1, projectionDigest: Data(),
      outcomeFormatVersion: nil, outcomeData: nil
    ))
    context.insert(SessionDeletionRecord(
      id: UUID(), sessionID: sessionID, kitchenID: kitchenID, deletedAt: .now,
      sessionHeadsFormatVersion: 1, sessionHeadsData: Data(),
      dispositionHeadsFormatVersion: 1, dispositionHeadsData: Data()
    ))
    context.insert(SessionDeletionResolutionRecord(
      id: UUID(), deletionID: UUID(), sessionID: sessionID,
      kitchenID: kitchenID, restoredAt: .now,
      dispositionHeadsFormatVersion: 1, dispositionHeadsData: Data()
    ))
  }
}
