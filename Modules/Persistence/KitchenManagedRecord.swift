// Kitchen Memory
// Copyright © 2026 the Kitchen Memory contributors.
// SPDX-License-Identifier: MIT

import CoreData
import Foundation

/// Typed requests use the same names as the manually maintained entities in the model.
protocol KitchenManagedRecord: NSManagedObject {}

extension KitchenManagedRecord {
  static var recordEntity: NSEntityDescription {
    // The container has already admitted the compiled model. A missing class mapping
    // here would be a programming error, never a reason to invent a substitute entity.
    let entity = try? KitchenMemorySchema.loadModel().entitiesByName[String(describing: Self.self)]
    return entity!
  }

  static func request(predicate: NSPredicate? = nil, sortBy: [NSSortDescriptor] = []) -> NSFetchRequest<Self> {
    let request = NSFetchRequest<Self>(entityName: String(describing: Self.self))
    request.predicate = predicate
    request.sortDescriptors = sortBy
    request.shouldRefreshRefetchedObjects = true
    return request
  }
}

extension NSPersistentContainer {
  @MainActor func newSiblingContext() -> NSManagedObjectContext {
    viewContext.newSiblingContext()
  }
}

extension NSManagedObjectContext {
  /// Repository operations run synchronously on the main actor in independent units of work.
  @MainActor func newSiblingContext() -> NSManagedObjectContext {
    let sibling = NSManagedObjectContext(concurrencyType: .mainQueueConcurrencyType)
    sibling.persistentStoreCoordinator = persistentStoreCoordinator
    sibling.automaticallyMergesChangesFromParent = true
    sibling.undoManager = nil
    return sibling
  }

  @MainActor func transaction(_ changes: () throws -> Void) throws {
    do {
      try changes()
      if hasChanges { try save() }
    } catch {
      rollback()
      throw error
    }
  }
}
