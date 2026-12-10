// Kitchen Memory
// Copyright © 2026 the Kitchen Memory contributors.
// SPDX-License-Identifier: MIT

import CoreData
import Foundation

// Recipe authority rows are immutable operation envelopes joined to the
// existing Recipe payload graph only by stable application-owned identifiers.
// Model defaults satisfy managed CloudKit; repository mapping must reject
// them rather than treating placeholders as accepted domain evidence.

@objc(RecipeSaveRecord)
final class RecipeSaveRecord: NSManagedObject, KitchenManagedRecord {
  @NSManaged var id: UUID
  @NSManaged var kitchenID: UUID
  @NSManaged var recipeID: UUID
  @NSManaged var revisionID: UUID
  @NSManaged var savedAt: Date
  @NSManaged var ancestryFormatVersion: Int
  @NSManaged var parentRevisionIDsData: Data
  @NSManaged var payloadManifestFormatVersion: Int
  @NSManaged var payloadManifestData: Data
  @NSManaged var revisionFormatVersion: Int
  @NSManaged var revisionDigest: Data

  convenience init(
    id: UUID, kitchenID: UUID, recipeID: UUID, revisionID: UUID,
    savedAt: Date, ancestryFormatVersion: Int, parentRevisionIDsData: Data,
    payloadManifestFormatVersion: Int, payloadManifestData: Data,
    revisionFormatVersion: Int, revisionDigest: Data
  ) {
    self.init(entity: Self.recordEntity, insertInto: nil)
    self.id = id
    self.kitchenID = kitchenID
    self.recipeID = recipeID
    self.revisionID = revisionID
    self.savedAt = savedAt
    self.ancestryFormatVersion = ancestryFormatVersion
    self.parentRevisionIDsData = parentRevisionIDsData
    self.payloadManifestFormatVersion = payloadManifestFormatVersion
    self.payloadManifestData = payloadManifestData
    self.revisionFormatVersion = revisionFormatVersion
    self.revisionDigest = revisionDigest
  }
}

@objc(RecipeSelectionRecord)
final class RecipeSelectionRecord: NSManagedObject, KitchenManagedRecord {
  @NSManaged var id: UUID
  @NSManaged var kitchenID: UUID
  @NSManaged var recipeID: UUID
  @NSManaged var selectedRevisionID: UUID
  @NSManaged var selectedAt: Date
  @NSManaged var frontierFormatVersion: Int
  @NSManaged var observedSelectionIDsData: Data

  convenience init(
    id: UUID, kitchenID: UUID, recipeID: UUID, selectedRevisionID: UUID,
    selectedAt: Date, frontierFormatVersion: Int,
    observedSelectionIDsData: Data
  ) {
    self.init(entity: Self.recordEntity, insertInto: nil)
    self.id = id
    self.kitchenID = kitchenID
    self.recipeID = recipeID
    self.selectedRevisionID = selectedRevisionID
    self.selectedAt = selectedAt
    self.frontierFormatVersion = frontierFormatVersion
    self.observedSelectionIDsData = observedSelectionIDsData
  }
}

@objc(RecipePruneRecord)
final class RecipePruneRecord: NSManagedObject, KitchenManagedRecord {
  @NSManaged var id: UUID
  @NSManaged var kitchenID: UUID
  @NSManaged var recipeID: UUID
  @NSManaged var prunedAt: Date
  @NSManaged var antiResurrectionUntil: Date
  @NSManaged var frontierFormatVersion: Int
  @NSManaged var frontierData: Data
  @NSManaged var frontierDigest: Data

  convenience init(
    id: UUID, kitchenID: UUID, recipeID: UUID, prunedAt: Date,
    antiResurrectionUntil: Date, frontierFormatVersion: Int,
    frontierData: Data, frontierDigest: Data
  ) {
    self.init(entity: Self.recordEntity, insertInto: nil)
    self.id = id
    self.kitchenID = kitchenID
    self.recipeID = recipeID
    self.prunedAt = prunedAt
    self.antiResurrectionUntil = antiResurrectionUntil
    self.frontierFormatVersion = frontierFormatVersion
    self.frontierData = frontierData
    self.frontierDigest = frontierDigest
  }
}
