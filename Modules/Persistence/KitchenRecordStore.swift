// Kitchen Memory
// Copyright © 2026 the Kitchen Memory contributors.
// SPDX-License-Identifier: MIT

import Algorithms
import CoreData
import Foundation

/// Owns Kitchen identity, ownership decoding, and owner-scope convergence.
@MainActor
final class KitchenRecordStore {
  private let context: NSManagedObjectContext

  init(context: NSManagedObjectContext) {
    self.context = context
  }

  func kitchen(id: Kitchen.ID) throws -> Kitchen? {
    let identifier = id.rawValue
    let descriptor = KitchenRecord.request(predicate: NSPredicate(format: "id == %@", identifier as NSUUID))
    return try context.fetch(descriptor).first.map {
      Kitchen(
        id: .init(rawValue: $0.id),
        ownerID: try ownerID(for: .init(rawValue: $0.id)),
        name: $0.name
      )
    }
  }

  func kitchens() throws -> [Kitchen] {
    let descriptor = KitchenRecord.request(sortBy: [NSSortDescriptor(key: "name", ascending: true)])
    return try context.fetch(descriptor).uniqued(on: \.id).map {
      Kitchen(
        id: .init(rawValue: $0.id),
        ownerID: try ownerID(for: .init(rawValue: $0.id)),
        name: $0.name
      )
    }
  }

  func upsert(_ kitchen: Kitchen) throws {
    if context.persistentStoreCoordinator?.hasIndependentKitchen == true {
      guard let owner = kitchen.ownerID,
            try kitchens().allSatisfy({ $0.id == kitchen.id && $0.ownerID == owner }) else {
        throw KitchenMemorySchemaError.independentKitchenMismatch
      }
    }
    let identifier = kitchen.id.rawValue
    let descriptor = KitchenRecord.request(predicate: NSPredicate(format: "id == %@", identifier as NSUUID))
    if let record = try context.fetch(descriptor).first {
      record.name = kitchen.name
    } else {
      context.insert(KitchenRecord(id: identifier, name: kitchen.name))
    }
    if let ownerID = kitchen.ownerID {
      try replaceOwnership(of: kitchen.id, with: ownerID)
    }
  }

  private func ownerID(for kitchenID: Kitchen.ID) throws -> KitchenOwner.ID? {
    let identifier = kitchenID.rawValue
    let records = try context.fetch(
      KitchenOwnershipRecord.request(
        predicate: NSPredicate(format: "kitchenID == %@", identifier as NSUUID)
      )
    )
    let owners = Set(records.map(\.ownerID))
    guard owners.count <= 1 else {
      throw KitchenMemoryPersistenceError.kitchenOwnedByAnotherOwner(kitchenID: kitchenID)
    }
    return owners.first.map(KitchenOwner.ID.init(rawValue:))
  }

  private func replaceOwnership(
    of kitchenID: Kitchen.ID,
    with ownerID: KitchenOwner.ID
  ) throws {
    let identifier = kitchenID.rawValue
    var keptCanonicalRecord = false
    for record in try context.fetch(
      KitchenOwnershipRecord.request(
        predicate: NSPredicate(format: "kitchenID == %@", identifier as NSUUID)
      )
    ) {
      if !keptCanonicalRecord,
        record.id == identifier,
        record.ownerID == ownerID.rawValue {
        keptCanonicalRecord = true
      } else {
        context.delete(record)
      }
    }
    if !keptCanonicalRecord {
      context.insert(KitchenOwnershipRecord(
        id: identifier,
        kitchenID: identifier,
        ownerID: ownerID.rawValue
      ))
    }
  }

  func convergeKitchenRecords(
    into kitchen: Kitchen,
    ownedBy ownerID: KitchenOwner.ID
  ) throws {
    let kitchenRecords = try context.fetch(KitchenRecord.request())
    let ownershipRecords = try context.fetch(KitchenOwnershipRecord.request())
    for ownership in ownershipRecords where ownership.ownerID != ownerID.rawValue {
      throw KitchenMemoryPersistenceError.kitchenOwnedByAnotherOwner(
        kitchenID: Kitchen.ID(rawValue: ownership.kitchenID)
      )
    }
    try rehomeRecipeRecords(to: kitchen.id.rawValue)
    try rehomeSessionRecords(to: kitchen.id.rawValue)
    try rehomeOrganizationRecords(to: kitchen.id.rawValue)
    try rehomePlanRecords(to: kitchen.id.rawValue)
    try replaceKitchenRecords(with: kitchen, ownedBy: ownerID, existing: kitchenRecords)
  }

  private func rehomeRecipeRecords(to destinationID: UUID) throws {
    for record in try context.fetch(RecipeRecord.request())
    where record.kitchenID != destinationID {
      record.kitchenID = destinationID
    }
    for record in try context.fetch(RecipeDeletionRecord.request())
    where record.kitchenID != destinationID {
      record.kitchenID = destinationID
    }
    for record in try context.fetch(RecipeSaveRecord.request())
    where record.kitchenID != destinationID {
      record.kitchenID = destinationID
    }
    for record in try context.fetch(RecipeSelectionRecord.request())
    where record.kitchenID != destinationID {
      record.kitchenID = destinationID
    }
    for record in try context.fetch(RecipePruneRecord.request())
    where record.kitchenID != destinationID {
      record.kitchenID = destinationID
    }
    for record in try context.fetch(RecipeDeletionResolutionRecord.request())
    where record.kitchenID != destinationID {
      record.kitchenID = destinationID
    }
  }

  private func rehomeOrganizationRecords(to destinationID: UUID) throws {
    for record in try context.fetch(OrganizationActionRecord.request())
    where record.kitchenID != destinationID { record.kitchenID = destinationID }
    for record in try context.fetch(OrganizationCheckpointRecord.request())
    where record.kitchenID != destinationID { record.kitchenID = destinationID }
  }

  private func rehomePlanRecords(to destinationID: UUID) throws {
    for record in try context.fetch(SmartFolderEvidenceRecord.request())
    where record.kitchenID != destinationID { record.kitchenID = destinationID }
    for record in try context.fetch(PlannedCookEvidenceRecord.request())
    where record.kitchenID != destinationID { record.kitchenID = destinationID }
  }

  private func rehomeSessionRecords(to destinationID: UUID) throws {
    for record in try context.fetch(SessionPhotoPayloadRecord.request())
    where record.kitchenID != destinationID {
      record.kitchenID = destinationID
    }
    for record in try context.fetch(CookingSessionRecord.request())
    where record.kitchenID != destinationID {
      record.kitchenID = destinationID
    }
    for record in try context.fetch(SessionFactRecord.request())
    where record.kitchenID != destinationID {
      record.kitchenID = destinationID
    }
    for record in try context.fetch(SessionClosureRecord.request())
    where record.kitchenID != destinationID {
      record.kitchenID = destinationID
    }
    for record in try context.fetch(SessionDeletionRecord.request())
    where record.kitchenID != destinationID {
      record.kitchenID = destinationID
    }
    for record in try context.fetch(SessionDeletionResolutionRecord.request())
    where record.kitchenID != destinationID {
      record.kitchenID = destinationID
    }
  }

  private func replaceKitchenRecords(
    with kitchen: Kitchen,
    ownedBy ownerID: KitchenOwner.ID,
    existing kitchenRecords: [KitchenRecord]
  ) throws {
    let destinationID = kitchen.id.rawValue
    var keptDestination = false
    for record in kitchenRecords {
      if record.id == destinationID, !keptDestination {
        if record.name != kitchen.name {
          record.name = kitchen.name
        }
        keptDestination = true
      } else {
        context.delete(record)
      }
    }
    if !keptDestination {
      context.insert(KitchenRecord(id: destinationID, name: kitchen.name))
    }
    for record in try context.fetch(KitchenOwnershipRecord.request())
    where record.kitchenID != destinationID {
      context.delete(record)
    }
    try replaceOwnership(of: kitchen.id, with: ownerID)
  }
}
