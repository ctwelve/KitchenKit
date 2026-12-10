// Kitchen Memory
// Copyright © 2026 the Kitchen Memory contributors.
// SPDX-License-Identifier: MIT

@testable import KitchenKit
import CloudKit
import CoreData
import Foundation
import XCTest

// Explicit schema manifests make every intentional alpha change reviewable.
// swiftlint:disable file_length

@MainActor
// swiftlint:disable:next type_body_length
final class KitchenMemorySchemaSynchronizationTests: XCTestCase {
  func testCompiledModelContainsAllPersonalLibraryEntities() throws {
    let model = try KitchenMemorySchema.loadModel()
    XCTAssertEqual(model.versionIdentifiers, ["KitchenMemoryV1"])
    XCTAssertEqual(Set(model.entitiesByName.keys), [
      "KitchenRecord", "KitchenOwnershipRecord", "RecipeRecord", "RecipeRevisionRecord",
      "RecipeDeletionRecord", "RecipeDeletionResolutionRecord", "RecipeMediaRecord",
      "EquipmentRecord", "IngredientSectionRecord", "RecipeIngredientRecord",
      "InstructionSectionRecord", "InstructionStepRecord", "RecipeImagePayloadRecord",
      "RecipeSaveRecord", "RecipeSelectionRecord", "RecipePruneRecord",
      "CookingSessionRecord", "SessionFactRecord", "SessionClosureRecord",
      "SessionDeletionRecord", "SessionDeletionResolutionRecord", "OrganizationActionRecord",
      "OrganizationCheckpointRecord", "PlannedCookEvidenceRecord", "SmartFolderEvidenceRecord",
      "SessionPhotoPayloadRecord",
    ])
    for entity in model.entities {
      XCTAssertTrue(entity.relationshipsByName.isEmpty)
      XCTAssertTrue(entity.uniquenessConstraints.isEmpty)
      for attribute in entity.attributesByName.values {
        XCTAssertTrue(attribute.isOptional || attribute.defaultValue != nil,
          "\(entity.name ?? "").\(attribute.name) needs a CloudKit default")
      }
    }
  }

  func testCompiledModelPreservesEvidenceAndExternalPayloadFields() throws {
    let current = try KitchenMemorySchema.loadModel()
    let fields: [String: Set<String>] = [
      "SmartFolderEvidenceRecord": ["id", "folderID", "kitchenID", "formatVersion", "payload", "digest"],
      "SessionPhotoPayloadRecord": ["kitchenID", "sessionID", "photoID", "digest", "jpeg"],
      "PlannedCookEvidenceRecord": [
        "id", "planID", "recipeID", "kitchenID", "formatVersion", "payloadData", "payloadDigest",
      ],
      "KitchenOwnershipRecord": ["id", "kitchenID", "ownerID"],
      "RecipeImagePayloadRecord": ["revisionID", "mediaID", "imageData"],
      "OrganizationActionRecord": [
        "id", "kitchenID", "namespace", "authoredAt", "formatVersion", "payloadData", "payloadDigest",
      ],
      "OrganizationCheckpointRecord": [
        "id", "kitchenID", "namespace", "createdAt", "antiResurrectionUntil",
        "formatVersion", "checkpointData", "checkpointDigest",
      ],
    ]
    for (name, expected) in fields {
      let entity = try XCTUnwrap(current.entitiesByName[name])
      XCTAssertEqual(Set(entity.attributesByName.keys), expected)
      XCTAssertTrue(entity.relationshipsByName.isEmpty)
      XCTAssertTrue(entity.uniquenessConstraints.isEmpty)
    }
    for (record, field) in [("RecipeImagePayloadRecord", "imageData"), ("SessionPhotoPayloadRecord", "jpeg")] {
      let attribute = try XCTUnwrap(current.entitiesByName[record]?.attributesByName[field])
      XCTAssertTrue(attribute.isOptional)
      XCTAssertTrue(attribute.allowsExternalBinaryDataStorage)
    }
  }

  func testRecipeAuthorityShape() throws {
    let model = try KitchenMemorySchema.loadModel()
    let expectedFields: [String: Set<String>] = [
      "RecipeSaveRecord": [
        "id", "kitchenID", "recipeID", "revisionID", "savedAt",
        "ancestryFormatVersion", "parentRevisionIDsData",
        "payloadManifestFormatVersion", "payloadManifestData",
        "revisionFormatVersion", "revisionDigest",
      ],
      "RecipeSelectionRecord": [
        "id", "kitchenID", "recipeID", "selectedRevisionID", "selectedAt",
        "frontierFormatVersion", "observedSelectionIDsData",
      ],
      "RecipePruneRecord": [
        "id", "kitchenID", "recipeID", "prunedAt", "antiResurrectionUntil",
        "frontierFormatVersion", "frontierData", "frontierDigest",
      ],
      "RecipeDeletionRecord": ["id", "kitchenID", "recipeID", "deletedAt"],
      "RecipeDeletionResolutionRecord": [
        "id", "kitchenID", "recipeID", "deletionID", "restoredAt",
      ],
    ]
    for (name, fields) in expectedFields {
      let entity = try XCTUnwrap(model.entitiesByName[name])
      XCTAssertEqual(Set(entity.attributesByName.keys), fields, name)
      XCTAssertTrue(entity.relationshipsByName.isEmpty, name)
      XCTAssertTrue(entity.uniquenessConstraints.isEmpty, name)
    }
  }

  // Every assignment is part of the frozen persistence contract.
  // swiftlint:disable:next function_body_length
  func testRecipeAuthorityInitializersPreserveEveryFrozenField() throws {
    let kitchenID = try XCTUnwrap(
      UUID(uuidString: "00000000-0000-0000-0000-000000000001")
    )
    let recipeID = try XCTUnwrap(
      UUID(uuidString: "00000000-0000-0000-0000-000000000002")
    )
    let revisionID = try XCTUnwrap(
      UUID(uuidString: "00000000-0000-0000-0000-000000000003")
    )
    let operationID = try XCTUnwrap(
      UUID(uuidString: "00000000-0000-0000-0000-000000000004")
    )
    let timestamp = Date(timeIntervalSince1970: 123)
    let laterTimestamp = Date(timeIntervalSince1970: 456)
    let firstData = Data([1, 2, 3])
    let secondData = Data([4, 5, 6])
    let thirdData = Data([7, 8, 9])

    let save = RecipeSaveRecord(
      id: operationID,
      kitchenID: kitchenID,
      recipeID: recipeID,
      revisionID: revisionID,
      savedAt: timestamp,
      ancestryFormatVersion: 1,
      parentRevisionIDsData: firstData,
      payloadManifestFormatVersion: 2,
      payloadManifestData: secondData,
      revisionFormatVersion: 3,
      revisionDigest: thirdData
    )
    XCTAssertEqual(save.id, operationID)
    XCTAssertEqual(save.kitchenID, kitchenID)
    XCTAssertEqual(save.recipeID, recipeID)
    XCTAssertEqual(save.revisionID, revisionID)
    XCTAssertEqual(save.savedAt, timestamp)
    XCTAssertEqual(save.ancestryFormatVersion, 1)
    XCTAssertEqual(save.parentRevisionIDsData, firstData)
    XCTAssertEqual(save.payloadManifestFormatVersion, 2)
    XCTAssertEqual(save.payloadManifestData, secondData)
    XCTAssertEqual(save.revisionFormatVersion, 3)
    XCTAssertEqual(save.revisionDigest, thirdData)

    let selection = RecipeSelectionRecord(
      id: operationID,
      kitchenID: kitchenID,
      recipeID: recipeID,
      selectedRevisionID: revisionID,
      selectedAt: timestamp,
      frontierFormatVersion: 4,
      observedSelectionIDsData: firstData
    )
    XCTAssertEqual(selection.id, operationID)
    XCTAssertEqual(selection.kitchenID, kitchenID)
    XCTAssertEqual(selection.recipeID, recipeID)
    XCTAssertEqual(selection.selectedRevisionID, revisionID)
    XCTAssertEqual(selection.selectedAt, timestamp)
    XCTAssertEqual(selection.frontierFormatVersion, 4)
    XCTAssertEqual(selection.observedSelectionIDsData, firstData)

    let prune = RecipePruneRecord(
      id: operationID,
      kitchenID: kitchenID,
      recipeID: recipeID,
      prunedAt: timestamp,
      antiResurrectionUntil: laterTimestamp,
      frontierFormatVersion: 5,
      frontierData: secondData,
      frontierDigest: thirdData
    )
    XCTAssertEqual(prune.id, operationID)
    XCTAssertEqual(prune.kitchenID, kitchenID)
    XCTAssertEqual(prune.recipeID, recipeID)
    XCTAssertEqual(prune.prunedAt, timestamp)
    XCTAssertEqual(prune.antiResurrectionUntil, laterTimestamp)
    XCTAssertEqual(prune.frontierFormatVersion, 5)
    XCTAssertEqual(prune.frontierData, secondData)
    XCTAssertEqual(prune.frontierDigest, thirdData)
  }

  func testSessionSchemaMatchesThePhysicalContract() throws {
    let model = try KitchenMemorySchema.loadModel()
    let expectedFields: [String: Set<String>] = [
      "CookingSessionRecord": [
        "id", "kitchenID", "recipeID", "recipeRevisionID", "startedAt",
        "snapshotFormatVersion", "snapshotData", "snapshotDigest",
        "sourceSessionID", "sourceClosureID",
      ],
      "SessionFactRecord": [
        "id", "sessionID", "kitchenID", "kind", "targetSnapshotElementID",
        "authoredAt", "causalHeadsFormatVersion", "causalHeadsData",
        "payloadFormatVersion", "payloadData", "payloadDigest",
      ],
      "SessionClosureRecord": [
        "id", "sessionID", "kitchenID", "finishedAt", "causalHeadsFormatVersion",
        "causalHeadsData", "snapshotFormatVersion", "snapshotDigest",
        "projectionFormatVersion", "projectionDigest", "outcomeFormatVersion",
        "outcomeData",
      ],
      "SessionDeletionRecord": [
        "id", "sessionID", "kitchenID", "deletedAt", "sessionHeadsFormatVersion",
        "sessionHeadsData", "dispositionHeadsFormatVersion", "dispositionHeadsData",
      ],
      "SessionDeletionResolutionRecord": [
        "id", "deletionID", "sessionID", "kitchenID", "restoredAt",
        "dispositionHeadsFormatVersion", "dispositionHeadsData",
      ],
    ]

    for (name, fields) in expectedFields {
      let entity = try XCTUnwrap(model.entitiesByName[name])
      XCTAssertEqual(Set(entity.attributesByName.keys), fields, name)
      XCTAssertTrue(entity.relationshipsByName.isEmpty, name)
      XCTAssertTrue(entity.uniquenessConstraints.isEmpty, name)
      XCTAssertTrue(entity.indexes.isEmpty, name)
      XCTAssertTrue(
        entity.attributesByName.values.allSatisfy {
          !$0.allowsExternalBinaryDataStorage
        },
        name
      )
    }
  }

  // Keeping the complete released manifest together makes field drift visible.
  // swiftlint:disable:next function_body_length
  func testRecipeModelIncludesDeclaredPayloadFields() throws {
    let model = try KitchenMemorySchema.loadModel()
    let expectedTypes: [String: [String: NSAttributeType]] = [
      "KitchenRecord": ["id": .UUIDAttributeType, "name": .stringAttributeType],
      "RecipeRecord": [
        "id": .UUIDAttributeType, "kitchenID": .UUIDAttributeType,
        "currentRevisionID": .UUIDAttributeType,
      ],
      "RecipeRevisionRecord": [
        "id": .UUIDAttributeType, "recipeID": .UUIDAttributeType,
        "revisionNumber": .integer64AttributeType, "title": .stringAttributeType,
        "summary": .stringAttributeType, "authorName": .stringAttributeType,
        "contentLanguage": .stringAttributeType, "sourceData": .binaryDataAttributeType,
        "componentsData": .binaryDataAttributeType,
        "claimsData": .binaryDataAttributeType, "yieldData": .binaryDataAttributeType,
        "prepSeconds": .integer64AttributeType,
        "cookSeconds": .integer64AttributeType, "totalSeconds": .integer64AttributeType,
        "cuisinesData": .binaryDataAttributeType, "categoriesData": .binaryDataAttributeType,
        "keywordsData": .binaryDataAttributeType,
        "componentMergeSourcesData": .binaryDataAttributeType,
      ],
      "RecipeMediaRecord": [
        "id": .UUIDAttributeType, "revisionID": .UUIDAttributeType,
        "sortIndex": .integer64AttributeType, "role": .stringAttributeType,
        "assetName": .stringAttributeType, "mediaAccessibilityLabel": .stringAttributeType,
      ],
      "EquipmentRecord": [
        "id": .UUIDAttributeType, "revisionID": .UUIDAttributeType,
        "sortIndex": .integer64AttributeType, "originalText": .stringAttributeType,
        "quantityData": .binaryDataAttributeType, "name": .stringAttributeType,
        "isOptional": .booleanAttributeType,
      ],
      "IngredientSectionRecord": [
        "id": .UUIDAttributeType, "revisionID": .UUIDAttributeType,
        "sortIndex": .integer64AttributeType, "title": .stringAttributeType,
      ],
      "RecipeIngredientRecord": [
        "id": .UUIDAttributeType, "sectionID": .UUIDAttributeType,
        "sortIndex": .integer64AttributeType, "originalText": .stringAttributeType,
        "presentationMode": .stringAttributeType, "customDisplayText": .stringAttributeType,
        "quantityData": .binaryDataAttributeType, "unitText": .stringAttributeType,
        "packageData": .binaryDataAttributeType, "ingredientText": .stringAttributeType,
        "preparation": .stringAttributeType, "note": .stringAttributeType,
        "isOptional": .booleanAttributeType, "scalingBehavior": .stringAttributeType,
        "parseState": .stringAttributeType, "alternativeData": .binaryDataAttributeType,
      ],
      "InstructionSectionRecord": [
        "id": .UUIDAttributeType, "revisionID": .UUIDAttributeType,
        "sortIndex": .integer64AttributeType, "title": .stringAttributeType,
      ],
      "InstructionStepRecord": [
        "id": .UUIDAttributeType, "sectionID": .UUIDAttributeType,
        "sortIndex": .integer64AttributeType, "name": .stringAttributeType,
        "text": .stringAttributeType, "durationSeconds": .integer64AttributeType,
        "temperatureData": .binaryDataAttributeType,
      ],
      "RecipeDeletionRecord": [
        "id": .UUIDAttributeType, "recipeID": .UUIDAttributeType,
        "kitchenID": .UUIDAttributeType, "deletedAt": .dateAttributeType,
      ],
      "RecipeDeletionResolutionRecord": [
        "id": .UUIDAttributeType, "deletionID": .UUIDAttributeType,
        "recipeID": .UUIDAttributeType, "kitchenID": .UUIDAttributeType,
        "restoredAt": .dateAttributeType,
      ],
    ]
    let optionalFields: [String: Set<String>] = [
      "RecipeRevisionRecord": [
        "summary", "authorName", "contentLanguage", "sourceData", "claimsData", "yieldData", "componentsData",
        "prepSeconds", "cookSeconds", "totalSeconds", "componentMergeSourcesData",
      ],
      "RecipeMediaRecord": ["mediaAccessibilityLabel"],
      "EquipmentRecord": ["quantityData"],
      "IngredientSectionRecord": ["title"],
      "RecipeIngredientRecord": [
        "customDisplayText", "quantityData", "unitText", "packageData",
        "ingredientText", "preparation", "note", "alternativeData",
      ],
      "InstructionSectionRecord": ["title"],
      "InstructionStepRecord": ["name", "durationSeconds", "temperatureData"],
      "RecipeDeletionRecord": ["deletedAt"],
      "RecipeDeletionResolutionRecord": ["kitchenID", "restoredAt"],
    ]

    for (entityName, fields) in expectedTypes {
      let entity = try XCTUnwrap(model.entitiesByName[entityName])
      XCTAssertEqual(Set(entity.attributesByName.keys), Set(fields.keys), entityName)
      XCTAssertTrue(entity.relationshipsByName.isEmpty, entityName)
      for (fieldName, type) in fields {
        let attribute = try XCTUnwrap(entity.attributesByName[fieldName])
        XCTAssertEqual(attribute.attributeType, type, "\(entityName).\(fieldName)")
        XCTAssertEqual(
          attribute.isOptional,
          optionalFields[entityName, default: []].contains(fieldName),
          "\(entityName).\(fieldName)"
        )
      }
    }
    XCTAssertEqual(
      model.entitiesByName["RecipeMediaRecord"]?
        .attributesByName["mediaAccessibilityLabel"]?.renamingIdentifier,
      "accessibilityLabel"
    )
  }

  func testLocalConfigurationDisablesCloudKit() throws {
    let configuration = try KitchenMemorySchema.makeConfiguration(
      inMemory: true,
      storeURL: nil,
      synchronization: .localOnly
    )

    XCTAssertEqual(configuration.type, NSInMemoryStoreType)
    XCTAssertNil(configuration.cloudKitContainerOptions?.containerIdentifier)
  }

  func testPersonalCloudConfigurationUsesTheNamedPrivateContainer() throws {
    let configuration = try KitchenMemorySchema.makeConfiguration(
      inMemory: false,
      storeURL: nil,
      synchronization: .personalCloud(containerIdentifier: "iCloud.example.Kitchen")
    )

    XCTAssertEqual(configuration.type, NSSQLiteStoreType)
    XCTAssertEqual(configuration.cloudKitContainerOptions?.containerIdentifier, "iCloud.example.Kitchen")
  }

  func testLocalAndPersonalCloudConfigurationsUseTheSameDurableStore() throws {
    let localConfiguration = try KitchenMemorySchema.makeConfiguration(
      inMemory: false,
      storeURL: nil,
      synchronization: .localOnly
    )
    let cloudConfiguration = try KitchenMemorySchema.makeConfiguration(
      inMemory: false,
      storeURL: nil,
      synchronization: .personalCloud(containerIdentifier: "iCloud.example.Kitchen")
    )

    XCTAssertEqual(try XCTUnwrap(localConfiguration.url), cloudConfiguration.url)
    XCTAssertEqual(cloudConfiguration.cloudKitContainerOptions?.databaseScope, .private)
    XCTAssertEqual(localConfiguration.options[NSPersistentHistoryTrackingKey] as? Bool, true)
    XCTAssertEqual(cloudConfiguration.options[NSPersistentStoreRemoteChangeNotificationPostOptionKey] as? Bool, true)
  }

  func testLocalOnlyChangesRemainInHistoryForFutureCloudReconnection() throws {
    let directory = FileManager.default.temporaryDirectory
      .appending(path: "KitchenMemoryCloudReconnectionHistoryTests")
      .appending(path: UUID().uuidString)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    let storeURL = directory.appending(path: "KitchenMemory.store")

    do {
      let container = try KitchenMemorySchema.makeContainer(storeURL: storeURL)
      let repository = CoreDataRecipeRepository(modelContainer: container)
      try repository.save(Kitchen(name: "Offline kitchen"))
    }

    let reopenedContainer = try KitchenMemorySchema.makeContainer(storeURL: storeURL)
    let request = NSPersistentHistoryChangeRequest.fetchHistory(after: nil as NSPersistentHistoryToken?)
    let result = try reopenedContainer.viewContext.execute(request) as? NSPersistentHistoryResult
    let history = try XCTUnwrap(result?.result as? [NSPersistentHistoryTransaction])
    XCTAssertFalse(history.isEmpty)
  }

  func testPersonalCloudRejectsDisposableAndExplicitlyLocatedStores() throws {
    let temporaryURL = FileManager.default.temporaryDirectory.appending(path: "Kitchen.store")

    XCTAssertThrowsError(try KitchenMemorySchema.makeConfiguration(
      inMemory: true,
      storeURL: nil,
      synchronization: .personalCloud(containerIdentifier: "iCloud.example.Kitchen")
    )) { error in
      XCTAssertEqual(
        error as? KitchenMemorySchemaError,
        .cloudRequiresDefaultStore
      )
    }
    XCTAssertThrowsError(try KitchenMemorySchema.makeConfiguration(
      inMemory: false,
      storeURL: temporaryURL,
      synchronization: .personalCloud(containerIdentifier: "iCloud.example.Kitchen")
    )) { error in
      XCTAssertEqual(
        error as? KitchenMemorySchemaError,
        .cloudRequiresDefaultStore
      )
    }
  }

  func testExplicitLocalStoreRetainsItsRequestedURL() throws {
    let storeURL = FileManager.default.temporaryDirectory.appending(path: "Explicit.store")
    let configuration = try KitchenMemorySchema.makeConfiguration(
      inMemory: false,
      storeURL: storeURL,
      synchronization: .localOnly
    )

    XCTAssertEqual(configuration.url, storeURL)
    XCTAssertNil(configuration.cloudKitContainerOptions?.containerIdentifier)
  }

  func testReopeningStorePreservesRecipeContent() throws {
    let fixture = try DurableFixtureStore.make(restored: false, title: "Soup")
    defer { fixture.remove() }
    let reopenedContainer = try KitchenMemorySchema.makeContainer(storeURL: fixture.storeURL)
    let repository = CoreDataRecipeRepository(modelContainer: reopenedContainer)
    let stored = try XCTUnwrap(
      repository.recipe(id: Recipe.ID(rawValue: fixture.recipeID))
    )

    XCTAssertEqual(reopenedContainer.managedObjectModel.versionIdentifiers, ["KitchenMemoryV1"])
    XCTAssertEqual(stored.revision.title, "Soup")
    try assertFixtureGraph(repository, fixture: fixture, title: "Soup")
    XCTAssertTrue(
      try reopenedContainer.newSiblingContext()
        .fetch(RecipeDeletionRecord.request())
        .isEmpty
    )
  }

  func testReopeningStorePreservesDeletionAndRestorationEvidence() throws {
    let fixture = try DurableFixtureStore.make(restored: true, title: "Restored Soup")
    defer { fixture.remove() }
    let reopenedContainer = try KitchenMemorySchema.makeContainer(storeURL: fixture.storeURL)
    let repository = CoreDataRecipeRepository(modelContainer: reopenedContainer)

    XCTAssertEqual(reopenedContainer.managedObjectModel.versionIdentifiers, ["KitchenMemoryV1"])
    XCTAssertEqual(
      try repository.recipe(id: Recipe.ID(rawValue: fixture.recipeID))?.revision.title,
      "Restored Soup"
    )
    try assertFixtureGraph(repository, fixture: fixture, title: "Restored Soup")
    let context = reopenedContainer.newSiblingContext()
    XCTAssertEqual(try context.fetch(RecipeDeletionRecord.request()).map(\.id), [
      try XCTUnwrap(fixture.deletionID),
    ])
    XCTAssertEqual(
      try context.fetch(RecipeDeletionResolutionRecord.request()).map(\.id),
      [try XCTUnwrap(fixture.resolutionID)]
    )
    XCTAssertTrue(try context.fetch(CookingSessionRecord.request()).isEmpty)
  }

  func testReopeningStoreDoesNotInventAnOwner() throws {
    let directory = FileManager.default.temporaryDirectory
      .appending(path: "KitchenMemoryUnownedStoreTests")
      .appending(path: UUID().uuidString)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    let storeURL = directory.appending(path: "KitchenMemory.store")
    let kitchenID = UUID()
    do {
      let container = try KitchenMemorySchema.makeContainer(storeURL: storeURL)
      let context = container.newSiblingContext()
      context.insert(KitchenRecord(id: kitchenID, name: "Unowned Kitchen"))
      try context.save()
    }

    let reopened = try KitchenMemorySchema.makeContainer(storeURL: storeURL)
    let repository = CoreDataRecipeRepository(modelContainer: reopened)

    XCTAssertEqual(reopened.managedObjectModel.versionIdentifiers, ["KitchenMemoryV1"])
    XCTAssertEqual(
      try repository.kitchen(id: Kitchen.ID(rawValue: kitchenID)),
      Kitchen(id: Kitchen.ID(rawValue: kitchenID), name: "Unowned Kitchen")
    )
    XCTAssertTrue(
      try reopened.newSiblingContext().fetch(KitchenOwnershipRecord.request()).isEmpty
    )
  }

  func testFailedWriteLeavesTheDurableGraphRecoverable() throws {
    let fixture = try DurableFixtureStore.make(restored: true, title: "Interrupted Soup")
    defer { fixture.remove() }
    do {
      let container = try DurableFixtureStore.readOnlyContainer(at: fixture.storeURL)
      let context = container.newSiblingContext()
      let revisions = try context.fetch(RecipeRevisionRecord.request())
      XCTAssertEqual(Set(revisions.map(\.title)), ["Interrupted Soup", "Original Interrupted Soup"])
      for revision in revisions { context.delete(revision) }
      XCTAssertThrowsError(try context.save())
      context.rollback()
    }
    let reopened = try KitchenMemorySchema.makeContainer(storeURL: fixture.storeURL)
    try assertFixtureGraph(CoreDataRecipeRepository(modelContainer: reopened),
      fixture: fixture, title: "Interrupted Soup")
  }

  private func assertFixtureGraph(
    _ repository: CoreDataRecipeRepository,
    fixture: DurableFixtureStore,
    title: String
  ) throws {
    let stored = try XCTUnwrap(repository.recipe(id: Recipe.ID(rawValue: fixture.recipeID)))
    XCTAssertEqual(stored.revision.title, title)
    XCTAssertEqual(stored.revision.source?.canonicalURL?.absoluteString, "https://example.com/fixture-soup")
    XCTAssertEqual(stored.revision.sourceCapture?.payload, Data("{\"name\":\"Fixture Soup\"}".utf8))
    XCTAssertEqual(stored.revision.media.map(\.assetName), ["fixture-soup"])
    XCTAssertEqual(stored.revision.equipment.map(\.originalText), ["1 soup pot"])
    XCTAssertEqual(
      stored.revision.ingredientSections.flatMap(\.ingredients).map(\.originalText),
      ["1 onion, diced"]
    )
    XCTAssertEqual(
      stored.revision.instructionSections.flatMap(\.steps).map(\.text),
      ["Simmer gently."]
    )
    XCTAssertEqual(
      try repository.revisions(for: Recipe.ID(rawValue: fixture.recipeID)).map(\.id.rawValue),
      [fixture.revisionID, fixture.olderRevisionID]
    )
  }
}

// swiftlint:enable file_length
