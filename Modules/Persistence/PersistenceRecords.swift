// Kitchen Memory
// Copyright © 2026 the Kitchen Memory contributors.
// SPDX-License-Identifier: MIT

import CoreData
import Foundation

// These records are storage representations, not objects used to create new
// domain entities. Their initializers therefore copy already-validated values
// and preserve UUIDs supplied by the domain, an import, or synchronization; they
// must not generate replacement identities. Construction and validation belong
// to domain/application workflows, while the repository is the only code that
// maps those values into these deliberately boring setters. The model and its loader
// supply defaults for every required attribute. App construction always replaces them through these initializers;
// they are not domain defaults or permission to invent missing synchronized
// data. Core Data still gives every record an internal identity, but that
// implementation detail never crosses into KitchenKit's Domain responsibility.

@objc(KitchenRecord)
final class KitchenRecord: NSManagedObject, KitchenManagedRecord {
  @NSManaged var id: UUID
  @NSManaged var name: String

  convenience init(id: UUID, name: String) {
    self.init(entity: Self.recordEntity, insertInto: nil)
    self.id = id
    self.name = name
  }
}

/// Additive V4 ownership evidence for a published Kitchen record.
@objc(KitchenOwnershipRecord)
final class KitchenOwnershipRecord: NSManagedObject, KitchenManagedRecord {
  @NSManaged var id: UUID
  @NSManaged var kitchenID: UUID
  @NSManaged var ownerID: String

  convenience init(id: UUID, kitchenID: UUID, ownerID: String) {
    self.init(entity: Self.recordEntity, insertInto: nil)
    self.id = id
    self.kitchenID = kitchenID
    self.ownerID = ownerID
  }
}

@objc(RecipeRecord)
final class RecipeRecord: NSManagedObject, KitchenManagedRecord {
  @NSManaged var id: UUID
  @NSManaged var kitchenID: UUID
  @NSManaged var currentRevisionID: UUID

  convenience init(id: UUID, kitchenID: UUID, currentRevisionID: UUID) {
    self.init(entity: Self.recordEntity, insertInto: nil)
    self.id = id
    self.kitchenID = kitchenID
    self.currentRevisionID = currentRevisionID
  }
}

/// Durable deletion intent that survives stale rows returning from another device.
///
/// Records are append-only. A recipe remains deleted while any marker lacks an
/// explicit resolution, so a disconnected edit cannot accidentally masquerade
/// as a deliberate restore.
@objc(RecipeDeletionRecord)
final class RecipeDeletionRecord: NSManagedObject, KitchenManagedRecord {
  @NSManaged var id: UUID
  @NSManaged var recipeID: UUID
  @NSManaged var kitchenID: UUID
  @NSManaged var deletedAt: Date?

  convenience init(id: UUID, recipeID: UUID, kitchenID: UUID, deletedAt: Date? = nil) {
    self.init(entity: Self.recordEntity, insertInto: nil)
    self.id = id
    self.recipeID = recipeID
    self.kitchenID = kitchenID
    self.deletedAt = deletedAt
  }
}

/// An observed restoration of one specific durable deletion marker.
///
/// Keeping the marker and its resolution makes the outcome convergent even if
/// CloudKit delivers them out of order or repeats either row.
@objc(RecipeDeletionResolutionRecord)
final class RecipeDeletionResolutionRecord: NSManagedObject, KitchenManagedRecord {
  @NSManaged var id: UUID
  @NSManaged var deletionID: UUID
  @NSManaged var recipeID: UUID
  @NSManaged var kitchenID: UUID?
  @NSManaged var restoredAt: Date?

  convenience init(
    id: UUID, deletionID: UUID, recipeID: UUID,
    kitchenID: UUID? = nil, restoredAt: Date? = nil
  ) {
    self.init(entity: Self.recordEntity, insertInto: nil)
    self.id = id
    self.deletionID = deletionID
    self.recipeID = recipeID
    self.kitchenID = kitchenID
    self.restoredAt = restoredAt
  }
}

@objc(RecipeRevisionRecord)
final class RecipeRevisionRecord: NSManagedObject, KitchenManagedRecord {
  @NSManaged var id: UUID
  @NSManaged var recipeID: UUID
  @NSManaged var revisionNumber: Int
  @NSManaged var title: String
  @NSManaged var summary: String?
  @NSManaged var authorName: String?
  @NSManaged var contentLanguage: String?
  @NSManaged var sourceData: Data?
  @NSManaged var claimsData: Data?
  @NSManaged var componentsData: Data?
  @NSManaged var componentMergeSourcesData: Data?
  @NSManaged var yieldData: Data?
  @objc(prepSeconds) @NSManaged private var prepSecondsNumber: NSNumber?
  var prepSeconds: Int? {
    get { prepSecondsNumber?.intValue }
    set { prepSecondsNumber = newValue.map(NSNumber.init(value:)) }
  }
  @objc(cookSeconds) @NSManaged private var cookSecondsNumber: NSNumber?
  var cookSeconds: Int? {
    get { cookSecondsNumber?.intValue }
    set { cookSecondsNumber = newValue.map(NSNumber.init(value:)) }
  }
  @objc(totalSeconds) @NSManaged private var totalSecondsNumber: NSNumber?
  var totalSeconds: Int? {
    get { totalSecondsNumber?.intValue }
    set { totalSecondsNumber = newValue.map(NSNumber.init(value:)) }
  }
  @NSManaged var cuisinesData: Data
  @NSManaged var categoriesData: Data
  @NSManaged var keywordsData: Data

  convenience init(
    id: UUID, recipeID: UUID, revisionNumber: Int, title: String, summary: String?,
    authorName: String?, contentLanguage: String?, sourceData: Data?, claimsData: Data? = nil, yieldData: Data?,
    prepSeconds: Int?, cookSeconds: Int?,
    totalSeconds: Int?, cuisinesData: Data, categoriesData: Data, keywordsData: Data
  ) {
    self.init(entity: Self.recordEntity, insertInto: nil)
    self.id = id
    self.recipeID = recipeID
    self.revisionNumber = revisionNumber
    self.title = title
    self.summary = summary
    self.authorName = authorName
    self.contentLanguage = contentLanguage
    self.sourceData = sourceData
    self.claimsData = claimsData
    self.yieldData = yieldData
    self.prepSeconds = prepSeconds
    self.cookSeconds = cookSeconds
    self.totalSeconds = totalSeconds
    self.cuisinesData = cuisinesData
    self.categoriesData = categoriesData
    self.keywordsData = keywordsData
  }
}

@objc(RecipeMediaRecord)
final class RecipeMediaRecord: NSManagedObject, KitchenManagedRecord {
  @NSManaged var id: UUID
  @NSManaged var revisionID: UUID
  @NSManaged var sortIndex: Int
  @NSManaged var role: String
  @NSManaged var assetName: String
  // Avoid colliding with the iOS accessibility runtime.
  @NSManaged var mediaAccessibilityLabel: String?

  convenience init(
    id: UUID, revisionID: UUID, sortIndex: Int, role: String, assetName: String,
    accessibilityLabel: String?
  ) {
    self.init(entity: Self.recordEntity, insertInto: nil)
    self.id = id
    self.revisionID = revisionID
    self.sortIndex = sortIndex
    self.role = role
    self.assetName = assetName
    self.mediaAccessibilityLabel = accessibilityLabel
  }
}

@objc(EquipmentRecord)
final class EquipmentRecord: NSManagedObject, KitchenManagedRecord {
  @NSManaged var id: UUID
  @NSManaged var revisionID: UUID
  @NSManaged var sortIndex: Int
  @NSManaged var originalText: String
  @NSManaged var quantityData: Data?
  @NSManaged var name: String
  @NSManaged var isOptional: Bool

  convenience init(
    id: UUID, revisionID: UUID, sortIndex: Int, originalText: String, quantityData: Data?,
    name: String, isOptional: Bool
  ) {
    self.init(entity: Self.recordEntity, insertInto: nil)
    self.id = id
    self.revisionID = revisionID
    self.sortIndex = sortIndex
    self.originalText = originalText
    self.quantityData = quantityData
    self.name = name
    self.isOptional = isOptional
  }
}

@objc(IngredientSectionRecord)
final class IngredientSectionRecord: NSManagedObject, KitchenManagedRecord {
  @NSManaged var id: UUID
  @NSManaged var revisionID: UUID
  @NSManaged var sortIndex: Int
  @NSManaged var title: String?

  convenience init(id: UUID, revisionID: UUID, sortIndex: Int, title: String?) {
    self.init(entity: Self.recordEntity, insertInto: nil)
    self.id = id
    self.revisionID = revisionID
    self.sortIndex = sortIndex
    self.title = title
  }
}

@objc(RecipeIngredientRecord)
final class RecipeIngredientRecord: NSManagedObject, KitchenManagedRecord {
  @NSManaged var id: UUID
  @NSManaged var sectionID: UUID
  @NSManaged var sortIndex: Int
  @NSManaged var originalText: String
  @NSManaged var presentationMode: String
  @NSManaged var customDisplayText: String?
  @NSManaged var quantityData: Data?
  @NSManaged var unitText: String?
  @NSManaged var packageData: Data?
  @NSManaged var ingredientText: String?
  @NSManaged var preparation: String?
  @NSManaged var note: String?
  @NSManaged var isOptional: Bool
  @NSManaged var scalingBehavior: String
  @NSManaged var parseState: String
  @NSManaged var alternativeData: Data?

  convenience init(
    id: UUID, sectionID: UUID, sortIndex: Int, originalText: String,
    presentationMode: String, customDisplayText: String?,
    quantityData: Data?, unitText: String?, packageData: Data?, ingredientText: String?,
    preparation: String?, note: String?, isOptional: Bool, scalingBehavior: String,
    parseState: String, alternativeData: Data? = nil
  ) {
    self.init(entity: Self.recordEntity, insertInto: nil)
    self.id = id
    self.sectionID = sectionID
    self.sortIndex = sortIndex
    self.originalText = originalText
    self.presentationMode = presentationMode
    self.customDisplayText = customDisplayText
    self.quantityData = quantityData
    self.unitText = unitText
    self.packageData = packageData
    self.ingredientText = ingredientText
    self.preparation = preparation
    self.note = note
    self.isOptional = isOptional
    self.scalingBehavior = scalingBehavior
    self.parseState = parseState
    self.alternativeData = alternativeData
  }
}

@objc(InstructionSectionRecord)
final class InstructionSectionRecord: NSManagedObject, KitchenManagedRecord {
  @NSManaged var id: UUID
  @NSManaged var revisionID: UUID
  @NSManaged var sortIndex: Int
  @NSManaged var title: String?

  convenience init(id: UUID, revisionID: UUID, sortIndex: Int, title: String?) {
    self.init(entity: Self.recordEntity, insertInto: nil)
    self.id = id
    self.revisionID = revisionID
    self.sortIndex = sortIndex
    self.title = title
  }
}

@objc(InstructionStepRecord)
final class InstructionStepRecord: NSManagedObject, KitchenManagedRecord {
  @NSManaged var id: UUID
  @NSManaged var sectionID: UUID
  @NSManaged var sortIndex: Int
  @NSManaged var name: String?
  @NSManaged var text: String
  @objc(durationSeconds) @NSManaged private var durationSecondsNumber: NSNumber?
  var durationSeconds: Int? {
    get { durationSecondsNumber?.intValue }
    set { durationSecondsNumber = newValue.map(NSNumber.init(value:)) }
  }
  @NSManaged var temperatureData: Data?

  convenience init(
    id: UUID, sectionID: UUID, sortIndex: Int, name: String?, text: String, durationSeconds: Int?,
    temperatureData: Data?
  ) {
    self.init(entity: Self.recordEntity, insertInto: nil)
    self.id = id
    self.sectionID = sectionID
    self.sortIndex = sortIndex
    self.name = name
    self.text = text
    self.durationSeconds = durationSeconds
    self.temperatureData = temperatureData
  }
}
