// Kitchen Memory
// Copyright © 2026 the Kitchen Memory contributors.
// SPDX-License-Identifier: MIT

import CoreData
import Foundation

@MainActor
public final class CoreDataSmartFolderRepository: SmartFolderRepository {
  private let container: NSPersistentContainer

  public init(modelContainer: NSPersistentContainer) { container = modelContainer }

  public func append(_ operation: SmartFolderOperation, in kitchenID: Kitchen.ID) throws {
    let context = container.newSiblingContext()
    let id = operation.id.rawValue
    let matches = try context.fetch(SmartFolderEvidenceRecord.request(
      predicate: NSPredicate(format: "id == %@", id as NSUUID)
    ))
    if !matches.isEmpty {
      guard try matches.allSatisfy({ try $0.kitchenID == kitchenID.rawValue && $0.operation() == operation })
      else { throw SmartFolderError.operationCollision }
      return
    }
    context.insert(try SmartFolderEvidenceRecord(operation, in: kitchenID))
    try context.save()
  }

  public func operation(id: SmartFolderOperation.ID, in kitchenID: Kitchen.ID) throws -> SmartFolderOperation? {
    let key = id.rawValue
    let kitchen = kitchenID.rawValue
    let rows = try container.newSiblingContext().fetch(SmartFolderEvidenceRecord.request(
      predicate: NSPredicate(format: "id == %@ AND kitchenID == %@", key as NSUUID, kitchen as NSUUID)
    ))
    guard let first = try rows.first?.operation() else { return nil }
    guard try rows.dropFirst().allSatisfy({ try $0.operation() == first }) else {
      throw SmartFolderError.operationCollision
    }
    return first
  }

  public func operations(in kitchenID: Kitchen.ID) throws -> [SmartFolder.ID: [SmartFolderOperation]] {
    let key = kitchenID.rawValue
    let records = try container.newSiblingContext().fetch(SmartFolderEvidenceRecord.request(
      predicate: NSPredicate(format: "kitchenID == %@", key as NSUUID)
    ))
    return try Dictionary(grouping: records) { SmartFolder.ID(rawValue: $0.folderID) }
      .mapValues { try $0.map { try $0.operation() } }
  }

  public func operations(for id: SmartFolder.ID, in kitchenID: Kitchen.ID) throws -> [SmartFolderOperation] {
    let kitchen = kitchenID.rawValue
    let folder = id.rawValue
    return try container.newSiblingContext().fetch(SmartFolderEvidenceRecord.request(
      predicate: NSPredicate(format: "kitchenID == %@ AND folderID == %@", kitchen as NSUUID, folder as NSUUID)
    )).map { try $0.operation() }
  }
}
