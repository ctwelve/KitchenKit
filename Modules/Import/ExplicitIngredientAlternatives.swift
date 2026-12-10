// Kitchen Memory
// Copyright © 2026 the Kitchen Memory contributors.
// SPDX-License-Identifier: MIT

import CoreFoundation
import Foundation

extension SchemaOrgRecipeContentNormalizer {
  /// Publisher extension. A normal string or an untyped array is never split on conjunctions.
  static func explicitAlternatives(_ raw: Any) -> [RecipeIngredient]? {
    guard let object = raw as? [String: Any], object["@type"] as? String == "IngredientAlternatives",
          let lines = object["oneOf"] as? [String], lines.count > 1,
          lines.allSatisfy({ !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }) else { return nil }
    let preferred: Int?
    if let value = object["defaultIndex"] as? NSNumber, CFGetTypeID(value) != CFBooleanGetTypeID(),
       let index = value as? Int, lines.indices.contains(index) {
      preferred = index
    } else {
      preferred = nil
    }
    let group = IngredientAlternative.ID()
    return lines.enumerated().map { index, line in
      var row = IngredientLineParser.parse(line)
      row.alternative = IngredientAlternative(groupID: group, isDefault: index == preferred)
      return row
    }
  }
}
