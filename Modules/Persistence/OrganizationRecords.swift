// Kitchen Memory
// Copyright © 2026 the Kitchen Memory contributors.
// SPDX-License-Identifier: MIT

import CoreData
import Foundation

/// Scalar-only immutable envelope shared by organization policies.
@objc(OrganizationActionRecord)
final class OrganizationActionRecord: NSManagedObject, KitchenManagedRecord {
  @NSManaged var id: UUID
  @NSManaged var kitchenID: UUID
  @NSManaged var namespace: String
  @NSManaged var authoredAt: Date
  @NSManaged var formatVersion: Int
  @NSManaged var payloadData: Data
  @NSManaged var payloadDigest: Data

  convenience init<Payload>(action: OrganizationAction<Payload>, kitchenID: Kitchen.ID, namespace: String) throws {
    self.init(entity: Self.recordEntity, insertInto: nil)
    id = action.id
    self.kitchenID = kitchenID.rawValue
    self.namespace = namespace
    authoredAt = action.authoredAt
    payloadData = try OrganizationCoding.encode(action)
    payloadDigest = try OrganizationCoding.digest(action)
  }

}

/// Reconstructive evidence and its minimum anti-resurrection retention promise.
@objc(OrganizationCheckpointRecord)
final class OrganizationCheckpointRecord: NSManagedObject, KitchenManagedRecord {
  @NSManaged var id: UUID
  @NSManaged var kitchenID: UUID
  @NSManaged var namespace: String
  @NSManaged var createdAt: Date
  @NSManaged var antiResurrectionUntil: Date
  @NSManaged var formatVersion: Int
  @NSManaged var checkpointData: Data
  @NSManaged var checkpointDigest: Data

  convenience init<Payload>(id: UUID, kitchenID: Kitchen.ID, namespace: String, createdAt: Date,
                antiResurrectionUntil: Date, evidence: OrganizationCheckpoint<Payload>) throws {
    self.init(entity: Self.recordEntity, insertInto: nil)
    self.id = id
    self.kitchenID = kitchenID.rawValue
    self.namespace = namespace
    self.createdAt = createdAt
    self.antiResurrectionUntil = antiResurrectionUntil
    checkpointData = try OrganizationCoding.encode(evidence)
    checkpointDigest = try OrganizationCoding.digest(evidence)
  }
}
