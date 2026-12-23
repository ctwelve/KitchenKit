// Kitchen Memory
// Copyright © 2026 the Kitchen Memory contributors.
// SPDX-License-Identifier: MIT

import CoreData
import Foundation

// Local store metadata keeps the distinction across process launches without
// adding a field to the synchronized model. The Kitchen record owns identity.
private let independentKitchenKey = "KitchenKit.IndependentKitchen"

extension NSPersistentStoreCoordinator {
  var hasIndependentKitchen: Bool {
    persistentStores.contains { metadata(for: $0)[independentKitchenKey] != nil }
  }

  func markIndependentKitchen() throws {
    guard let store = persistentStores.first else {
      throw KitchenMemorySchemaError.independentKitchenMismatch
    }
    var values = metadata(for: store)
    values[independentKitchenKey] = true
    setMetadata(values, for: store)
  }
}

extension CoreDataRecipeRepository: PersonalKitchenBootstrapChecking {
  func checkPersonalKitchenScope() throws {
    guard context.persistentStoreCoordinator?.hasIndependentKitchen != true else {
      throw KitchenMemorySchemaError.independentKitchenMismatch
    }
  }
}

extension KitchenMemorySchema {
  /// Creates an empty, independently owned Kitchen in a new local-only database.
  /// The host must establish account eligibility and supply a new file URL
  /// in an existing directory, separate from the default personal store.
  @MainActor public static func createIndependentKitchen(
    _ kitchen: Kitchen, at storeURL: URL
  ) throws -> NSPersistentCloudKitContainer {
    guard kitchen.ownerID != nil, storeURL.isFileURL,
          storeURL.resolvingSymlinksInPath() != defaultStoreURL.resolvingSymlinksInPath() else {
      throw KitchenMemorySchemaError.independentKitchenMismatch
    }
    // Reserve a new SQLite file exclusively. A competing creator must never
    // mark a store another host has already opened as its own.
    try Data().write(to: storeURL, options: .withoutOverwriting)
    let container = try makeContainer(storeURL: storeURL)
    try container.persistentStoreCoordinator.markIndependentKitchen()
    try CoreDataRecipeRepository(modelContainer: container).create(kitchen, with: [])
    return container
  }

  /// Reopens a local Kitchen after the host has verified eligibility. Neither a
  /// matching ID alone nor a matching owner alone can select a database.
  /// A missing file never creates a replacement Kitchen.
  @MainActor public static func openIndependentKitchen(
    at storeURL: URL, id: Kitchen.ID, ownerID: KitchenOwner.ID
  ) throws -> NSPersistentCloudKitContainer {
    guard storeURL.isFileURL, FileManager.default.fileExists(atPath: storeURL.path) else {
      throw KitchenMemorySchemaError.independentKitchenMismatch
    }
    let container = try loadContainer(description: makeConfiguration(
      inMemory: false, storeURL: storeURL, synchronization: .localOnly
    ))
    guard container.persistentStoreCoordinator.hasIndependentKitchen else {
      throw KitchenMemorySchemaError.independentKitchenMismatch
    }
    let kitchens = try CoreDataRecipeRepository(modelContainer: container).kitchens()
    guard kitchens.count == 1, kitchens.first?.id == id, kitchens.first?.ownerID == ownerID else {
      throw KitchenMemorySchemaError.independentKitchenMismatch
    }
    return container
  }
}
