// Kitchen Memory
// Copyright © 2026 the Kitchen Memory contributors.
// SPDX-License-Identifier: MIT

import CoreData
import Foundation

/// A private-store adapter for additive Plan and purchase evidence.
@MainActor
public final class CoreDataPlannedCookRepository: PlannedCookRepository {
  private let modelContainer: NSPersistentContainer

  public init(modelContainer: NSPersistentContainer) {
    self.modelContainer = modelContainer
  }

  public func append(_ operation: PlannedCookOperation, in kitchenID: Kitchen.ID) throws {
    let context = modelContainer.newSiblingContext()
    if try insert(operation, in: kitchenID, context: context) { try context.save() }
  }

  public func appendStart(
    _ operation: PlannedCookOperation, root: CookingSessionRootEvidence, in kitchenID: Kitchen.ID
  ) throws {
    guard case let .link(link) = operation.value,
          link.id == root.id, link.startedAt == root.startedAt,
          root.kitchenID == kitchenID, root.recipeID == operation.recipeID else {
      throw PlannedCookError.invalidChange
    }
    let context = modelContainer.newSiblingContext()
    let snapshot = try ExecutionSnapshotCodec.decode(formatVersion: root.snapshotFormatVersion, data: root.snapshotData)
    guard snapshot.componentWorkingRatios == link.componentWorkingRatios else { throw PlannedCookError.invalidChange }
    if let expected = link.startSelection {
      guard expected.selection.recipeID == root.recipeID, expected.selection.revisionID == root.recipeRevisionID,
            expected.alternatives == (snapshot.initialWorkingScale?.alternativeSelections ?? [])
      else { throw PlannedCookError.invalidChange }
    }
    let transaction = try CookingSessionTransaction.start(root).records()
    try transaction.validateForPersistence()
    let writer = CoreDataCookingSessionRepository(context: context)
    if let existing = try writer.evidence(id: root.id) {
      guard !existing.roots.isEmpty, existing.roots.allSatisfy({ $0 == root })
      else { throw PlannedCookError.operationIdentityCollision }
    } else {
      writer.insert(transaction)
    }
    _ = try insert(operation, in: kitchenID, context: context)
    try context.save()
  }

  private func insert(
    _ operation: PlannedCookOperation, in kitchenID: Kitchen.ID, context: NSManagedObjectContext
  ) throws -> Bool {
    let identifier = operation.id.rawValue
    let matches = try context.fetch(PlannedCookEvidenceRecord.request(
      predicate: NSPredicate(format: "id == %@", identifier as NSUUID)
    ))
    if !matches.isEmpty {
      guard try matches.allSatisfy({ try $0.kitchenID == kitchenID.rawValue && $0.operation() == operation }) else {
        throw PlannedCookError.operationIdentityCollision
      }
      return false
    }
    context.insert(try PlannedCookEvidenceRecord(operation, in: kitchenID))
    return true
  }

  public func operations(for planID: PlannedCook.ID, in kitchenID: Kitchen.ID) throws -> [PlannedCookOperation] {
    let identifier = kitchenID.rawValue
    let planIdentifier = planID.rawValue
    return try modelContainer.newSiblingContext().fetch(PlannedCookEvidenceRecord.request(
      predicate: NSPredicate(format: "kitchenID == %@ AND planID == %@", identifier as NSUUID, planIdentifier as NSUUID)
    )).map { try $0.operation() }
  }

  public func operations(in kitchenID: Kitchen.ID) throws -> [PlannedCook.ID: [PlannedCookOperation]] {
    let identifier = kitchenID.rawValue
    let rows = try modelContainer.newSiblingContext().fetch(PlannedCookEvidenceRecord.request(
      predicate: NSPredicate(format: "kitchenID == %@", identifier as NSUUID)
    ))
    return try Dictionary(grouping: rows) { PlannedCook.ID(rawValue: $0.planID) }
      .mapValues { try $0.map { try $0.operation() } }
  }
}
