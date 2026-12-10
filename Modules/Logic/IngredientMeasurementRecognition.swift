// Kitchen Memory
// Copyright © 2026 the Kitchen Memory contributors.
// SPDX-License-Identifier: MIT

import Foundation

extension IngredientMeasurementConversion {
  static func measurement(in ingredient: RecipeIngredient) -> (source: Source, quantity: QuantityExpression)? {
    guard ingredient.scalingBehavior != .manualReview else { return nil }
    let position: Position
    let quantity: QuantityExpression
    let unitText: String
    if let package = ingredient.package {
      (position, quantity, unitText) = (.packageContents, package.quantity, package.unitText)
    } else {
      guard let amount = ingredient.quantity, let unit = ingredient.unitText else { return nil }
      (position, quantity, unitText) = (.amount, amount, unit)
    }
    guard let unit = IngredientMeasurementAlias(unitText), IngredientMeasurementBounds(quantity) != nil else {
      return nil
    }
    return (Source(unit: unit.unit, unitText: unitText, definition: unit.definition, position: position), quantity)
  }
}

private struct IngredientMeasurementAlias {
  private static let aliases: [String: IngredientMeasurementUnit] = Dictionary(uniqueKeysWithValues: [
    (.gram, ["g", "gram", "grams", "gramme", "grammes", "gramo", "gramos", "gramm", "grammi"]),
    (.kilogram, [
      "kg", "kilogram", "kilograms", "kilogramme", "kilogrammes", "kilogramo", "kilogramos",
      "kilogramm", "chilogrammo", "chilogrammi",
    ]),
    (.ounce, ["oz", "ounce", "ounces", "avoirdupois ounce", "avoirdupois ounces"]),
    (.pound, ["lb", "lbs", "pound", "pounds", "avoirdupois pound", "avoirdupois pounds"]),
    (.milliliter, [
      "ml", "milliliter", "milliliters", "millilitre", "millilitres", "mililitro", "mililitros",
      "millilitro", "millilitri",
    ]),
    (.liter, ["l", "liter", "liters", "litre", "litres", "litro", "litros", "litri"]),
    (.cup, ["cup", "cups", "tasse", "tasses", "tassen", "taza", "tazas", "tza", "tazza", "tazze"]),
    (.tablespoon, [
      "tbsp", "tbs", "tablespoon", "tablespoons", "cuillère à soupe", "cuillères à soupe", "c. à s",
      "cucharada", "cucharadas", "cda", "cdas", "el", "esslöffel", "cucchiaio", "cucchiai",
      "cucchiaio da tavola", "cucchiai da tavola",
    ]),
    (.teaspoon, [
      "tsp", "teaspoon", "teaspoons", "cuillère à café", "cuillères à café", "c. à c",
      "cuillère à thé", "cuillères à thé", "c. à t", "cucharadita", "cucharaditas", "cdta", "cdtas",
      "tl", "teelöffel", "cucchiaino", "cucchiaini", "cucchiaino da tè", "cucchiaini da tè",
    ]),
  ].flatMap { (unit, names) in names.map { ($0, unit) } })

  private static let qualifiers: [(String, IngredientCupSpoonDefinition)] = [
    ("us customary", .usCustomary),
    ("u.s. customary", .usCustomary),
    ("us labeling", .usLabeling),
    ("u.s. labeling", .usLabeling),
    ("us nutrition labeling", .usLabeling),
    ("u.s. nutrition labeling", .usLabeling),
    ("metric", .metric),
    ("australian", .australian),
  ]

  let unit: IngredientMeasurementUnit
  let definition: IngredientCupSpoonDefinition?

  init?(_ authored: String) {
    guard authored.utf8.count <= 64 else { return nil }
    var key = authored.split(whereSeparator: \.isWhitespace).joined(separator: " ").lowercased()
    if key.last == "." { key.removeLast() }
    if let match = Self.aliases[key] {
      (unit, definition) = (match, nil)
      return
    }
    guard let (match, specified) = Self.explicitDefinition(in: key) else { return nil }
    (unit, definition) = (match, specified)
  }

  private static func explicitDefinition(in key: String) -> (IngredientMeasurementUnit, IngredientCupSpoonDefinition)? {
    for (qualifier, definition) in qualifiers {
      let prefix = qualifier + " "
      let suffix = " (" + qualifier + ")"
      var alias: String
      if key.hasPrefix(prefix) {
        alias = String(key.dropFirst(prefix.count))
      } else if key.hasSuffix(suffix) {
        alias = String(key.dropLast(suffix.count))
      } else {
        continue
      }
      if alias.last == "." { alias.removeLast() }
      if let unit = aliases[alias], unit.requiresDefinition { return (unit, definition) }
    }
    return nil
  }
}
