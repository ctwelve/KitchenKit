// Kitchen Memory
// Copyright © 2026 the Kitchen Memory contributors.
// SPDX-License-Identifier: MIT

import CoreFoundation
import Foundation
import KitchenEvidence

enum SchemaOrgRecipeClaims {
  private static let nutrients = [
    "calories", "carbohydrateContent", "cholesterolContent", "fatContent", "fiberContent", "proteinContent",
    "saturatedFatContent", "sodiumContent", "sugarContent", "transFatContent", "unsaturatedFatContent",
  ]

  static func read(from object: [String: Any], into draft: RecipeImportDraft) -> [RecipeClaim]? {
    let nutrition = values(object["nutrition"]).flatMap { value -> [Statement] in
      if let text = literal(value) { return [Statement(kind: .nutrition, wording: text)] }
      guard let block = value as? [String: Any] else { return [] }
      let basis = literal(block["servingSize"])
      return nutrients.compactMap { key in
        literal(block[key]).map { Statement(kind: .nutrition, wording: $0, field: key, basis: basis) }
      }
    }
    let dietary = values(object["suitableForDiet"]).compactMap {
      let reference = $0 as? [String: Any]
      return (wording($0) ?? wording(reference?["@id"]) ?? wording(reference?["name"]))
        .map { Statement(kind: .dietary, wording: $0) }
    }
    let statements = nutrition + dietary
    guard !statements.isEmpty else { return nil }
    let applicability = RecipeClaimApplicability.fingerprint(ingredients: draft.ingredientSections,
      yield: draft.recipeYield, components: [])
    let namespace = UUID(uuid: (33, 45, 11, 243, 213, 113, 77, 98, 140, 134, 160, 250, 173, 188, 215, 93))
    return statements.enumerated().map { index, statement in
      let id = derivedID(namespace: namespace, kind: "import-claim-\(index)", source: namespace)
      return RecipeClaim(id: id, kind: statement.kind, sourceField: statement.field, wording: statement.wording,
        basis: statement.basis, attribution: .supplied(draft.source), applicability: applicability)
    }
  }

  private static func values(_ value: Any?) -> [Any] { value as? [Any] ?? value.map { [$0] } ?? [] }

  private static func wording(_ value: Any?) -> String? {
    guard let text = value as? String, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
      return nil
    }
    return text
  }

  private static func literal(_ value: Any?) -> String? {
    if let text = wording(value) { return text }
    guard let number = value as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID() else { return nil }
    return number.stringValue
  }

  private struct Statement {
    let kind: RecipeClaim.Kind
    let wording: String
    var field: String?
    var basis: String?
  }
}
