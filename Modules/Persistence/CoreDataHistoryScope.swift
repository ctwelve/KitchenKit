// Kitchen Memory
// Copyright © 2026 the Kitchen Memory contributors.
// SPDX-License-Identifier: MIT

import CoreData
import Foundation

extension CoreDataRecipeOrganizationRepository {
  func requireHistoryRecipe(
    _ recipeID: Recipe.ID, scope: RecipeOrganizationHistoryScope, context: NSManagedObjectContext, allowHidden: Bool = false
  ) throws {
    let authority = try CoreDataRecipeRepository(context: context).recipeAuthority(id: recipeID)
    if case let .available(value) = authority, value.recipe.kitchenID == scope.kitchenID { return }
    if allowHidden, case let .deleted(value) = authority, value.recipe.kitchenID == scope.kitchenID { return }
    throw RecipeOrganizationHistoryError.ineligible
  }

  func validateHistoryScope(_ scope: RecipeOrganizationHistoryScope, context: NSManagedObjectContext) throws {
    guard !scope.storeID.isEmpty, !scope.ownerID.rawValue.isEmpty,
          let kitchen = try KitchenRecordStore(context: context).kitchen(id: scope.kitchenID),
          kitchen.ownerID == nil || kitchen.ownerID == scope.ownerID else {
      throw RecipeOrganizationHistoryError.invalidScope
    }
  }
}
