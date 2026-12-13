// Kitchen Memory
// Copyright © 2026 the Kitchen Memory contributors.
// SPDX-License-Identifier: MIT

import CloudKit
import CoreData
import Foundation

/// Personal synchronization is selected once, when opening the local library.
public enum KitchenMemoryStoreSynchronization: Equatable, Sendable {
  /// Keeps changes on this device.
  case localOnly
  /// Mirrors the standard durable store to the owner's private database.
  case personalCloud(containerIdentifier: String)
}

/// Errors opening the KitchenKit model or selecting a synchronization policy.
public enum KitchenMemorySchemaError: Error, Equatable {
  /// Explicitly located and disposable stores cannot opt into personal sync.
  case cloudRequiresDefaultStore
  /// The framework is missing its compiled model or the model could not be decoded.
  case modelUnavailable
  /// An independent store must contain only its designated Kitchen and owner.
  case independentKitchenMismatch
}

/// The app, repositories and schema administrator share this versioned model.
public enum KitchenMemorySchema {
  /// Loads the current compiled version from KitchenKit, independent of the host executable.
  public static func loadModel() throws -> NSManagedObjectModel {
    try currentModel.get()
  }

  // Detached records and their destination coordinators need the same entity descriptions.
  nonisolated(unsafe) private static let currentModel = Result {
    try loadModel(from: Bundle.module.url(forResource: "KitchenMemory", withExtension: "momd"))
  }

  static func loadModel(from url: URL?) throws -> NSManagedObjectModel {
    guard let url,
          let model = NSManagedObjectModel(contentsOf: url)?.copy() as? NSManagedObjectModel else {
      throw KitchenMemorySchemaError.modelUnavailable
    }
    // momc cannot encode UUID or binary defaults. Only attributes marked in the model
    // get placeholders. Repository validation still owns admission of authored evidence.
    for entity in model.entities {
      for attribute in entity.attributesByName.values {
        switch attribute.userInfo?["placeholder"] as? String {
        case "zeroUUID": attribute.defaultValue = UUID(uuid: (0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0))
        case "emptyData": attribute.defaultValue = Data()
        default: break
        }
      }
    }
    return model
  }

  /// Opens a disposable test store or a durable library, optionally with private CloudKit mirroring.
  public static func makeContainer(
    inMemory: Bool = false,
    storeURL: URL? = nil,
    synchronization: KitchenMemoryStoreSynchronization = .localOnly
  ) throws -> NSPersistentCloudKitContainer {
    let container = try loadContainer(description: makeConfiguration(
      inMemory: inMemory, storeURL: storeURL, synchronization: synchronization
    ))
    guard !container.persistentStoreCoordinator.hasIndependentKitchen else {
      throw KitchenMemorySchemaError.independentKitchenMismatch
    }
    return container
  }

  static var defaultStoreURL: URL {
    NSPersistentContainer.defaultDirectoryURL().appendingPathComponent("KitchenMemory.sqlite")
  }

  static func makeConfiguration(
    inMemory: Bool,
    storeURL: URL?,
    synchronization: KitchenMemoryStoreSynchronization
  ) throws -> NSPersistentStoreDescription {
    let description = NSPersistentStoreDescription()
    description.shouldAddStoreAsynchronously = false
    if inMemory {
      description.type = NSInMemoryStoreType
    } else {
      description.url = storeURL ?? defaultStoreURL
      description.setOption(true as NSNumber, forKey: NSPersistentHistoryTrackingKey)
      description.setOption(true as NSNumber, forKey: NSPersistentStoreRemoteChangeNotificationPostOptionKey)
    }
    if case let .personalCloud(containerIdentifier) = synchronization {
      guard !inMemory, storeURL == nil else { throw KitchenMemorySchemaError.cloudRequiresDefaultStore }
      let options = NSPersistentCloudKitContainerOptions(containerIdentifier: containerIdentifier)
      options.databaseScope = .private
      description.cloudKitContainerOptions = options
    }
    return description
  }

  static func loadContainer(description: NSPersistentStoreDescription) throws -> NSPersistentCloudKitContainer {
    let container = NSPersistentCloudKitContainer(name: "KitchenMemory", managedObjectModel: try loadModel())
    container.persistentStoreDescriptions = [description]
    var failure: (any Error)?
    container.loadPersistentStores { _, error in failure = error }
    if let failure { throw failure }
    container.viewContext.automaticallyMergesChangesFromParent = true
    container.viewContext.undoManager = nil
    return container
  }
}
