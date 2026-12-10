// Kitchen Memory
// Copyright © 2026 the Kitchen Memory contributors.
// SPDX-License-Identifier: MIT

import Foundation

/// A group edit compares only the affected memberships. A later spelling or amount survives.
struct IngredientAlternativeEdit: Codable, Sendable {
  typealias Row = RecipeIngredient.ID
  let group: IngredientAlternative.ID
  let before: [String: IngredientAlternative]
  let after: [String: IngredientAlternative]

  init?(_ id: IngredientAlternative.ID, options: Set<Row>, preferred: Row?, in session: RecipeEditSession) {
    guard options.count != 1, preferred.map(options.contains) != false else { return nil }
    group = id
    let rows = session.ingredientSections.flatMap(\.ingredients)
    before = Self.memberships(id, rows: rows)
    after = Dictionary(uniqueKeysWithValues: options.map {
      ($0.rawValue.uuidString, IngredientAlternative(groupID: id, isDefault: $0 == preferred))
    })
    guard before != after else { return nil }
  }

  private static func memberships(_ id: IngredientAlternative.ID, rows: [RecipeIngredient])
    -> [String: IngredientAlternative] {
    var result: [String: IngredientAlternative] = [:]
    for row in rows where row.alternative?.groupID == id { result[row.id.rawValue.uuidString] = row.alternative }
    return result
  }

  func apply(to session: inout RecipeEditSession, forward: Bool) -> Bool {
    let expected = forward ? before : after
    let desired = forward ? after : before
    let ids = Set(before.keys).union(after.keys)
    let rows = session.ingredientSections.flatMap(\.ingredients)
    let proposals = session.ingredientText?.conflicts ?? []
    guard !proposals.contains(where: { ids.contains($0.id.rawValue.uuidString) }),
          Self.memberships(group, rows: rows) == expected,
          Set(rows.map(\.id.rawValue.uuidString)).isSuperset(of: ids),
          rows.allSatisfy({
            !ids.contains($0.id.rawValue.uuidString) || $0.alternative == expected[$0.id.rawValue.uuidString]
          }) else { return false }
    for section in session.ingredientSections.indices {
      for index in session.ingredientSections[section].ingredients.indices {
        let id = session.ingredientSections[section].ingredients[index].id.rawValue.uuidString
        if ids.contains(id) { session.ingredientSections[section].ingredients[index].alternative = desired[id] }
      }
    }
    if session.ingredientText != nil { session.prepareIngredientText() }
    return true
  }
}
