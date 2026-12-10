// Kitchen Memory
// Copyright © 2026 the Kitchen Memory contributors.
// SPDX-License-Identifier: MIT

import CoreData
import Foundation

/// Owns the one local commit boundary for bulk organization and first-Save assignment.
@MainActor
public final class CoreDataRecipeOrganizationRepository: RecipeOrganizationRepository {
  let container: NSPersistentContainer

  /// Binds the shared container used for Folder, Tag, receipt, and optional first-Save acceptance.
  public init(modelContainer: NSPersistentContainer) { container = modelContainer }

  /// Reconstructs the Kitchen's Folder and Tag organization from local evidence.
  public func load(in kitchenID: Kitchen.ID) throws -> RecipeOrganization {
    try RecipeOrganization(folders: CoreDataFolderRepository(modelContainer: container).library(in: kitchenID),
                           tags: CoreDataTagRepository(modelContainer: container).library(in: kitchenID))
  }

  /// Atomically accepts assignments, their batch receipt, and an optional zero-parent Recipe Save.
  /// Scope mismatches, changed receipt digests, invalid replay, or persistence failures throw.
  /// Success establishes local durability while remote delivery may remain partial.
  public func accept(_ command: RecipeOrganizationCommand, firstSave: RecipeSaveCommand? = nil) throws {
    guard command.folders.allSatisfy({ $0.kitchenID == command.kitchenID }),
          command.tags.allSatisfy({ $0.kitchenID == command.kitchenID }) else { throw FolderError.wrongKitchen }
    if let firstSave {
      guard firstSave.recipe.kitchenID == command.kitchenID, firstSave.parentRevisionIDs.isEmpty else {
        throw KitchenMemoryPersistenceError.invalidRecipeSaveCommand
      }
    }
    let context = container.newSiblingContext()
    try context.transaction { try accept(command, firstSave: firstSave, context: context) }
  }

  func accept(_ command: RecipeOrganizationCommand, firstSave: RecipeSaveCommand?, context: NSManagedObjectContext) throws {
    if let firstSave { try CoreDataRecipeRepository(context: context).accept(firstSave) }
    // A retained batch receipt rejects reuse with a changed selection or operation,
    // including an empty batch. Child receipts separately preserve causal retry behavior.
    let receipt = OrganizationAction(id: command.id, authoredAt: command.authoredAt, observed: [],
      payload: BatchReceipt(commandDigest: try OrganizationCoding.digest(command),
                            saveDigest: try firstSave.map(OrganizationCoding.digest)))
    let receipts = OrganizationStore<BatchReceipt>(modelContainer: container,
                                                   namespace: "organization-batches", recipeID: { _ in nil })
    try receipts.append(receipt, in: command.kitchenID, context: context) { snapshot in
      guard snapshot.checkpoints.isEmpty else { throw FolderError.invalidEvidence }
      _ = try OrganizationEvidence(snapshot.actions)
    }
    let folders = CoreDataFolderRepository(modelContainer: container)
    try folders.append(command.folders, in: command.kitchenID, context: context)
    let tags = CoreDataTagRepository(modelContainer: container)
    try tags.append(command.tags, in: command.kitchenID, context: context)
  }
}

private struct BatchReceipt: OrganizationPayload {
  let commandDigest: Data
  let saveDigest: Data?
  var compactableRegister: String? { nil }
}
