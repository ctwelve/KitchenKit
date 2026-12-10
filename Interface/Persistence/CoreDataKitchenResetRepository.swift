// Kitchen Memory
// Copyright © 2026 the Kitchen Memory contributors.
// SPDX-License-Identifier: MIT

import CoreData
import Foundation

/// The production reset adapter owns every durable record family being erased.
@MainActor
public final class CoreDataKitchenResetRepository: KitchenResetRepository {
  private let modelContainer: NSPersistentContainer

  /// Binds the container whose Recipe, Session, organization, and planning records the reset owns.
  public init(modelContainer: NSPersistentContainer) {
    self.modelContainer = modelContainer
  }

  /// Replaces Recipe authority and payload and erases Session, organization, and planning evidence atomically.
  /// Validates supplied Recipes before replacement; failure rolls back the transaction.
  /// Kitchen identity remains retained, and local editing/delivery documents are caller-owned.
  public func reset(kitchenID: Kitchen.ID, to recipes: [StoredRecipe]) throws {
    let context = modelContainer.newSiblingContext()
    let recipeRepository = CoreDataRecipeRepository(context: context)
    try context.transaction {
      try recipeRepository.resetRecipesInCurrentTransaction(in: kitchenID, with: recipes)
      try deleteSessions(in: kitchenID, context: context)
      try deleteOrganization(in: kitchenID, context: context)
      try deletePlans(in: kitchenID, context: context)
    }
  }

  private func deletePlans(in kitchenID: Kitchen.ID, context: NSManagedObjectContext) throws {
    let identifier = kitchenID.rawValue
    for record in try context.fetch(PlannedCookEvidenceRecord.request(
      predicate: NSPredicate(format: "kitchenID == %@", identifier as NSUUID)
    )) { context.delete(record) }
  }

  private func deleteOrganization(in kitchenID: Kitchen.ID, context: NSManagedObjectContext) throws {
    let identifier = kitchenID.rawValue
    for record in try context.fetch(SmartFolderEvidenceRecord.request(
      predicate: NSPredicate(format: "kitchenID == %@", identifier as NSUUID)
    )) { context.delete(record) }
    for record in try context.fetch(OrganizationActionRecord.request(
      predicate: NSPredicate(format: "kitchenID == %@", identifier as NSUUID)
    )) { context.delete(record) }
    for record in try context.fetch(OrganizationCheckpointRecord.request(
      predicate: NSPredicate(format: "kitchenID == %@", identifier as NSUUID)
    )) { context.delete(record) }
  }

  private func deleteSessions(in kitchenID: Kitchen.ID, context: NSManagedObjectContext) throws {
    let identifier = kitchenID.rawValue
    for record in try context.fetch(
      SessionPhotoPayloadRecord.request(predicate: NSPredicate(format: "kitchenID == %@", identifier as NSUUID))
    ) { context.delete(record) }
    for record in try context.fetch(
      CookingSessionRecord.request(predicate: NSPredicate(format: "kitchenID == %@", identifier as NSUUID))
    ) { context.delete(record) }
    for record in try context.fetch(
      SessionFactRecord.request(predicate: NSPredicate(format: "kitchenID == %@", identifier as NSUUID))
    ) { context.delete(record) }
    for record in try context.fetch(
      SessionClosureRecord.request(predicate: NSPredicate(format: "kitchenID == %@", identifier as NSUUID))
    ) { context.delete(record) }
    for record in try context.fetch(
      SessionDeletionRecord.request(predicate: NSPredicate(format: "kitchenID == %@", identifier as NSUUID))
    ) { context.delete(record) }
    for record in try context.fetch(
      SessionDeletionResolutionRecord.request(
        predicate: NSPredicate(format: "kitchenID == %@", identifier as NSUUID)
      )
    ) { context.delete(record) }
  }
}
