// Kitchen Memory
// Copyright © 2026 the Kitchen Memory contributors.
// SPDX-License-Identifier: MIT

import CoreData
import Foundation

extension CoreDataRecipeRepository {
  /// Accepts deletion evidence while retaining Recipe payload and authority.
  /// Exact retry is idempotent; unavailable authority, invalid scope, or identity reuse throws.
  public func delete(_ command: RecipeDeleteCommand) throws {
    try performIsolatedWrite { try $0.acceptDeletion(command) }
  }

  func acceptDeletion(_ command: RecipeDeleteCommand) throws {
    let identifier = command.id
    let existing = try self.context.fetch(RecipeDeletionRecord.request(
      predicate: NSPredicate(format: "id == %@", identifier as NSUUID)
    ))
    guard existing.allSatisfy({
      $0.recipeID == command.recipeID.rawValue && $0.kitchenID == command.kitchenID.rawValue
        && $0.deletedAt == command.deletedAt
    }) else { throw RecipeDispositionError.identityCollision }
    if !existing.isEmpty { return }
    try self.backfillLegacyAuthority(in: command.kitchenID)
    try self.requireDispositionAuthority(recipeID: command.recipeID, kitchenID: command.kitchenID)
    try requireNoCurrentComponentDependents(of: command.recipeID, in: command.kitchenID)
    self.context.insert(RecipeDeletionRecord(
      id: command.id, recipeID: command.recipeID.rawValue,
      kitchenID: command.kitchenID.rawValue, deletedAt: command.deletedAt
    ))
  }

  /// Atomically resolves the deletion markers named by an explicit Restore.
  /// Unobserved deletions remain effective; invalid markers and changed retry identity throw.
  public func restore(_ command: RecipeRestoreCommand) throws {
    try performIsolatedWrite { try $0.acceptRestoration(command) }
  }

  func acceptRestoration(_ command: RecipeRestoreCommand) throws {
    guard !command.observedDeletionIDs.isEmpty,
          Set(command.observedDeletionIDs).count == command.observedDeletionIDs.count,
          Set(command.restorations.map(\.id)).count == command.restorations.count
    else { throw RecipeDispositionError.invalidCommand }
    let rows = command.restorations.map { restoration in
      RecipeDeletionResolutionRecord(
        id: restoration.id,
        deletionID: restoration.deletionID, recipeID: command.recipeID.rawValue,
        kitchenID: command.kitchenID.rawValue, restoredAt: command.restoredAt
      )
    }
    let identifiers = Set(rows.map(\.id))
    let existing = try self.context.fetch(RecipeDeletionResolutionRecord.request())
      .filter { identifiers.contains($0.id) }
    for row in existing {
      guard rows.contains(where: {
        $0.id == row.id && $0.deletionID == row.deletionID && $0.recipeID == row.recipeID
          && $0.kitchenID == row.kitchenID && $0.restoredAt == row.restoredAt
      }) else { throw RecipeDispositionError.identityCollision }
    }
    let existingIDs = Set(existing.map(\.id))
    if existingIDs == identifiers { return }
    try self.backfillLegacyAuthority(in: command.kitchenID)
    try self.requireDispositionAuthority(recipeID: command.recipeID, kitchenID: command.kitchenID)
    let observed = Set(command.observedDeletionIDs)
    let deletions = try self.context.fetch(RecipeDeletionRecord.request())
      .filter { observed.contains($0.id) }
    guard Set(deletions.map(\.id)) == observed,
          deletions.allSatisfy({
      $0.recipeID == command.recipeID.rawValue && $0.kitchenID == command.kitchenID.rawValue
    }) else { throw RecipeDispositionError.invalidCommand }
    for row in rows where !existingIDs.contains(row.id) { self.context.insert(row) }
  }

  /// Reads retained Deleted Items, including incomplete or invalid authority requiring attention.
  /// Pruned Recipes and late-evidence-after-prune Recovery are not restorable Deleted Items.
  public func deletedRecipes(in kitchenID: Kitchen.ID) throws -> [DeletedRecipe] {
    try deletedRecipes(in: kitchenID, authorityFor: recipeAuthority(id:))
  }

  func deletedRecipes(
    in kitchenID: Kitchen.ID, authorityFor: (Recipe.ID) throws -> RecipeAuthorityProjection?
  ) throws -> [DeletedRecipe] {
    let kitchenIdentifier = kitchenID.rawValue
    let deletions = try context.fetch(RecipeDeletionRecord.request(
      predicate: NSPredicate(format: "kitchenID == %@", kitchenIdentifier as NSUUID)
    ))
    let restorations = try context.fetch(RecipeDeletionResolutionRecord.request(
      predicate: NSPredicate(format: "kitchenID == %@ OR kitchenID == nil", kitchenIdentifier as NSUUID)
    ))
    var identifiers = Set(deletions.map(\.recipeID))
    identifiers.formUnion(restorations.filter { $0.kitchenID == kitchenIdentifier }.map(\.recipeID))
    return try identifiers.sorted { $0.uuidString < $1.uuidString }.compactMap { identifier in
      let id = Recipe.ID(rawValue: identifier)
      guard let authority = try authorityFor(id) else { return nil }
      switch authority {
      case .available, .pruned, .recovery(.lateEvidenceAfterPrune): return nil
      case .deleted, .unavailable, .recovery:
        let resolved = Set(restorations.filter { $0.recipeID == identifier }.map(\.deletionID))
        let observed = Set(deletions.filter { $0.recipeID == identifier }.map(\.id))
          .subtracting(resolved).sorted { $0.uuidString < $1.uuidString }
        return DeletedRecipe(id: id, authority: authority, observedDeletionIDs: observed)
      }
    }
  }

  private func requireDispositionAuthority(recipeID: Recipe.ID, kitchenID: Kitchen.ID) throws {
    guard let authority = try recipeAuthority(id: recipeID) else {
      throw RecipeDispositionError.unavailable
    }
    switch authority {
    case let .available(value), let .deleted(value):
      guard value.recipe.kitchenID == kitchenID else { throw RecipeDispositionError.invalidCommand }
    case .unavailable, .recovery, .pruned:
      throw RecipeDispositionError.unavailable
    }
  }
}
