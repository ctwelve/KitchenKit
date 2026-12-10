// Kitchen Memory
// Copyright © 2026 the Kitchen Memory contributors.
// SPDX-License-Identifier: MIT

import CoreData
import Foundation

extension CoreDataRecipeRepository {
  /// Reads unavailable or invalid authority and independently decodable recovery payloads.
  /// Competing Selections use reconciliation; malformed payloads are not offered as recovered content.
  public func recoveryRecipes(in kitchenID: Kitchen.ID) throws -> [RecipeRecovery] {
    try recoveryRecipes(in: kitchenID, identifiers: recipeIdentifiers(in: kitchenID.rawValue),
                        authorityFor: recipeAuthority(id:))
  }

  func recoveryRecipes(
    in kitchenID: Kitchen.ID, identifiers: [UUID], authorityFor: (Recipe.ID) throws -> RecipeAuthorityProjection?
  ) throws -> [RecipeRecovery] {
    try identifiers.compactMap { identifier in
      let id = Recipe.ID(rawValue: identifier)
      guard let authority = try authorityFor(id) else { return nil }
      switch authority {
      case .available, .deleted, .pruned, .recovery(.competingSelections): return nil
      case .unavailable, .recovery:
        return RecipeRecovery(id: id, authority: authority,
                              revisions: try recoveryPayloads(id: id, kitchenID: kitchenID))
      }
    }
  }

  func hasLatePayload(behind prunes: [RecipePruneRecord]) throws -> Bool {
    let revisions = try Set(prunes.flatMap {
      try RecipeAuthorityFrontierCodec.decode(formatVersion: $0.frontierFormatVersion, data: $0.frontierData)
        .revisionHeads.map(\.rawValue)
    })
    var referenced = Set(try context.fetch(RecipeMediaRecord.request()).map(\.revisionID))
    referenced.formUnion(try context.fetch(RecipeImagePayloadRecord.request()).map(\.revisionID))
    referenced.formUnion(try context.fetch(EquipmentRecord.request()).map(\.revisionID))
    referenced.formUnion(try context.fetch(IngredientSectionRecord.request()).map(\.revisionID))
    referenced.formUnion(try context.fetch(InstructionSectionRecord.request()).map(\.revisionID))
    return !revisions.isDisjoint(with: referenced)
  }

  private func recoveryPayloads(id: Recipe.ID, kitchenID: Kitchen.ID) throws -> [RecipeRevision] {
    let identifier = id.rawValue
    let owners = try context.fetch(RecipeRecord.request(
      predicate: NSPredicate(format: "id == %@", identifier as NSUUID)
    ))
    let saves = try context.fetch(RecipeSaveRecord.request(
      predicate: NSPredicate(format: "recipeID == %@", identifier as NSUUID)
    ))
    guard owners.allSatisfy({ $0.kitchenID == kitchenID.rawValue }),
          saves.allSatisfy({ $0.kitchenID == kitchenID.rawValue }) else { return [] }
    let records = try context.fetch(RecipeRevisionRecord.request(
      predicate: NSPredicate(format: "recipeID == %@", identifier as NSUUID)
    ))
    return Dictionary(grouping: records, by: \.id).values.compactMap { records in
      let values = records.compactMap { try? domainRevision(from: $0) }
      guard values.count == records.count, let first = values.first,
            values.allSatisfy({ $0 == first }),
            !first.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
      return first
    }.sorted { $0.id.rawValue.uuidString < $1.id.rawValue.uuidString }
  }
}
