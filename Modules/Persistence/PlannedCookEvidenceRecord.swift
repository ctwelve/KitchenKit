// Kitchen Memory
// Copyright © 2026 the Kitchen Memory contributors.
// SPDX-License-Identifier: MIT

import CryptoKit
import CoreData
import Foundation

/// Scalar routing and a versioned immutable document. Ownership can be rehomed by the existing Kitchen convergence.
@objc(PlannedCookEvidenceRecord)
final class PlannedCookEvidenceRecord: NSManagedObject, KitchenManagedRecord {
  @NSManaged var id: UUID
  @NSManaged var planID: UUID
  @NSManaged var recipeID: UUID
  @NSManaged var kitchenID: UUID
  @NSManaged var formatVersion: Int
  @NSManaged var payloadData: Data
  @NSManaged var payloadDigest: Data

  convenience init(_ operation: PlannedCookOperation, in kitchenID: Kitchen.ID) throws {
    self.init(entity: Self.recordEntity, insertInto: nil)
    id = operation.id.rawValue
    planID = operation.planID.rawValue
    recipeID = operation.recipeID.rawValue
    self.kitchenID = kitchenID.rawValue
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.sortedKeys]
    payloadData = try encoder.encode(operation)
    payloadDigest = Data(SHA256.hash(data: payloadData))
  }

  func operation() throws -> PlannedCookOperation {
    guard formatVersion == 1, Data(SHA256.hash(data: payloadData)) == payloadDigest else {
      throw PlannedCookError.invalidRetainedEvidence
    }
    let value = try JSONDecoder().decode(PlannedCookOperation.self, from: payloadData)
    guard value.id.rawValue == id, value.planID.rawValue == planID, value.recipeID.rawValue == recipeID else {
      throw PlannedCookError.invalidRetainedEvidence
    }
    return value
  }
}
