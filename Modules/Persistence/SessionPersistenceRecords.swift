// Kitchen Memory
// Copyright © 2026 the Kitchen Memory contributors.
// SPDX-License-Identifier: MIT

import CoreData
import Foundation

// Cooking Session rows are immutable document evidence joined only by stable
// scalar identities. Recognizable model defaults satisfy managed
// CloudKit's nonoptional-field requirements; repository mapping rejects them
// rather than treating framework-created placeholders as authored evidence.

@objc(CookingSessionRecord)
final class CookingSessionRecord: NSManagedObject, KitchenManagedRecord {
  @NSManaged var id: UUID
  @NSManaged var kitchenID: UUID
  @NSManaged var recipeID: UUID
  @NSManaged var recipeRevisionID: UUID
  @NSManaged var startedAt: Date
  @NSManaged var snapshotFormatVersion: Int
  @NSManaged var snapshotData: Data
  @NSManaged var snapshotDigest: Data
  @NSManaged var sourceSessionID: UUID?
  @NSManaged var sourceClosureID: UUID?

  convenience init(
    id: UUID, kitchenID: UUID, recipeID: UUID, recipeRevisionID: UUID,
    startedAt: Date, snapshotFormatVersion: Int, snapshotData: Data,
    snapshotDigest: Data, sourceSessionID: UUID?, sourceClosureID: UUID?
  ) {
    self.init(entity: Self.recordEntity, insertInto: nil)
    self.id = id
    self.kitchenID = kitchenID
    self.recipeID = recipeID
    self.recipeRevisionID = recipeRevisionID
    self.startedAt = startedAt
    self.snapshotFormatVersion = snapshotFormatVersion
    self.snapshotData = snapshotData
    self.snapshotDigest = snapshotDigest
    self.sourceSessionID = sourceSessionID
    self.sourceClosureID = sourceClosureID
  }
}

@objc(SessionFactRecord)
final class SessionFactRecord: NSManagedObject, KitchenManagedRecord {
  @NSManaged var id: UUID
  @NSManaged var sessionID: UUID
  @NSManaged var kitchenID: UUID
  @NSManaged var kind: String
  @NSManaged var targetSnapshotElementID: UUID?
  @NSManaged var authoredAt: Date
  @NSManaged var causalHeadsFormatVersion: Int
  @NSManaged var causalHeadsData: Data
  @NSManaged var payloadFormatVersion: Int
  @NSManaged var payloadData: Data
  @NSManaged var payloadDigest: Data

  convenience init(
    id: UUID, sessionID: UUID, kitchenID: UUID, kind: String,
    targetSnapshotElementID: UUID?, authoredAt: Date,
    causalHeadsFormatVersion: Int, causalHeadsData: Data,
    payloadFormatVersion: Int, payloadData: Data, payloadDigest: Data
  ) {
    self.init(entity: Self.recordEntity, insertInto: nil)
    self.id = id
    self.sessionID = sessionID
    self.kitchenID = kitchenID
    self.kind = kind
    self.targetSnapshotElementID = targetSnapshotElementID
    self.authoredAt = authoredAt
    self.causalHeadsFormatVersion = causalHeadsFormatVersion
    self.causalHeadsData = causalHeadsData
    self.payloadFormatVersion = payloadFormatVersion
    self.payloadData = payloadData
    self.payloadDigest = payloadDigest
  }
}

@objc(SessionClosureRecord)
final class SessionClosureRecord: NSManagedObject, KitchenManagedRecord {
  @NSManaged var id: UUID
  @NSManaged var sessionID: UUID
  @NSManaged var kitchenID: UUID
  @NSManaged var finishedAt: Date
  @NSManaged var causalHeadsFormatVersion: Int
  @NSManaged var causalHeadsData: Data
  @NSManaged var snapshotFormatVersion: Int
  @NSManaged var snapshotDigest: Data
  @NSManaged var projectionFormatVersion: Int
  @NSManaged var projectionDigest: Data
  @objc(outcomeFormatVersion) @NSManaged private var outcomeFormatVersionNumber: NSNumber?
  var outcomeFormatVersion: Int? {
    get { outcomeFormatVersionNumber?.intValue }
    set { outcomeFormatVersionNumber = newValue.map(NSNumber.init(value:)) }
  }
  @NSManaged var outcomeData: Data?

  convenience init(
    id: UUID, sessionID: UUID, kitchenID: UUID, finishedAt: Date,
    causalHeadsFormatVersion: Int, causalHeadsData: Data,
    snapshotFormatVersion: Int, snapshotDigest: Data,
    projectionFormatVersion: Int, projectionDigest: Data,
    outcomeFormatVersion: Int?, outcomeData: Data?
  ) {
    self.init(entity: Self.recordEntity, insertInto: nil)
    self.id = id
    self.sessionID = sessionID
    self.kitchenID = kitchenID
    self.finishedAt = finishedAt
    self.causalHeadsFormatVersion = causalHeadsFormatVersion
    self.causalHeadsData = causalHeadsData
    self.snapshotFormatVersion = snapshotFormatVersion
    self.snapshotDigest = snapshotDigest
    self.projectionFormatVersion = projectionFormatVersion
    self.projectionDigest = projectionDigest
    self.outcomeFormatVersion = outcomeFormatVersion
    self.outcomeData = outcomeData
  }
}

@objc(SessionDeletionRecord)
final class SessionDeletionRecord: NSManagedObject, KitchenManagedRecord {
  @NSManaged var id: UUID
  @NSManaged var sessionID: UUID
  @NSManaged var kitchenID: UUID
  @NSManaged var deletedAt: Date
  @NSManaged var sessionHeadsFormatVersion: Int
  @NSManaged var sessionHeadsData: Data
  @NSManaged var dispositionHeadsFormatVersion: Int
  @NSManaged var dispositionHeadsData: Data

  convenience init(
    id: UUID, sessionID: UUID, kitchenID: UUID, deletedAt: Date,
    sessionHeadsFormatVersion: Int, sessionHeadsData: Data,
    dispositionHeadsFormatVersion: Int, dispositionHeadsData: Data
  ) {
    self.init(entity: Self.recordEntity, insertInto: nil)
    self.id = id
    self.sessionID = sessionID
    self.kitchenID = kitchenID
    self.deletedAt = deletedAt
    self.sessionHeadsFormatVersion = sessionHeadsFormatVersion
    self.sessionHeadsData = sessionHeadsData
    self.dispositionHeadsFormatVersion = dispositionHeadsFormatVersion
    self.dispositionHeadsData = dispositionHeadsData
  }
}

@objc(SessionDeletionResolutionRecord)
final class SessionDeletionResolutionRecord: NSManagedObject, KitchenManagedRecord {
  @NSManaged var id: UUID
  @NSManaged var deletionID: UUID
  @NSManaged var sessionID: UUID
  @NSManaged var kitchenID: UUID
  @NSManaged var restoredAt: Date
  @NSManaged var dispositionHeadsFormatVersion: Int
  @NSManaged var dispositionHeadsData: Data

  convenience init(
    id: UUID, deletionID: UUID, sessionID: UUID, kitchenID: UUID,
    restoredAt: Date, dispositionHeadsFormatVersion: Int,
    dispositionHeadsData: Data
  ) {
    self.init(entity: Self.recordEntity, insertInto: nil)
    self.id = id
    self.deletionID = deletionID
    self.sessionID = sessionID
    self.kitchenID = kitchenID
    self.restoredAt = restoredAt
    self.dispositionHeadsFormatVersion = dispositionHeadsFormatVersion
    self.dispositionHeadsData = dispositionHeadsData
  }
}
