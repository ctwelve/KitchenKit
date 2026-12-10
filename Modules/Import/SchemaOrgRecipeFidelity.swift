// Kitchen Memory
// Copyright © 2026 the Kitchen Memory contributors.
// SPDX-License-Identifier: MIT

import CoreFoundation
import Foundation

enum SchemaOrgRecipeFidelity {
  static func equipment(_ raw: Any?) -> [EquipmentItem] {
    let values = raw as? [Any] ?? raw.map { [$0] } ?? []
    return values.compactMap { item in
      if let text = item as? String, let wording = SchemaOrgValue.cleanedNonemptyText(text) {
        return EquipmentItem(originalText: wording, name: "")
      }
      guard let tool = item as? [String: Any], hasAllowedType(tool, name: "HowToTool") else { return nil }
      let name = SchemaOrgValue.cleanedNonemptyText(tool["name"])
      let description = SchemaOrgValue.cleanedNonemptyText(tool["description"])
      guard let wording = description ?? name else { return nil }
      return EquipmentItem(originalText: wording, quantity: equipmentQuantity(tool["requiredQuantity"]),
                           name: name ?? "")
    }
  }

  /// Recognizes an explicit per-step publisher extension, not arbitrary instruction prose.
  static func temperature(_ raw: Any?) -> RecipeTemperature? {
    if let value = raw as? String {
      let text = value.trimmingCharacters(in: .whitespacesAndNewlines)
      for (suffix, unit) in [("°C", RecipeTemperature.Unit.celsius), ("°F", .fahrenheit)]
      where text.uppercased().hasSuffix(suffix) {
        return AuthoredRecipeNumber.ratio(String(text.dropLast(suffix.count)), decimalSeparator: ".")
          .map { RecipeTemperature(value: $0, unit: unit) }
      }
      return nil
    }
    guard let value = raw as? [String: Any], hasAllowedType(value, name: "QuantitativeValue"),
          value["minValue"] == nil, value["maxValue"] == nil,
          let unit = temperatureUnit(code: value["unitCode"], text: value["unitText"]),
          let amount = numericText(value["value"]),
          let ratio = AuthoredRecipeNumber.ratio(amount, decimalSeparator: ".") else { return nil }
    return RecipeTemperature(value: ratio, unit: unit)
  }

  private static func equipmentQuantity(_ raw: Any?) -> QuantityExpression? {
    if let amount = numericText(raw),
       let ratio = AuthoredRecipeNumber.ratio(amount, decimalSeparator: "."), ratio.numerator > 0 {
      return QuantityExpression(kind: .exact, lowerBound: ratio)
    }
    guard let wording = raw as? String,
          let text = SchemaOrgValue.cleanedNonemptyText(wording) else { return nil }
    return QuantityExpression(kind: .text, text: text)
  }

  private static func numericText(_ raw: Any?) -> String? {
    if let text = raw as? String { return text }
    guard let number = raw as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID() else { return nil }
    return number.stringValue
  }

  private static func temperatureUnit(code: Any?, text: Any?) -> RecipeTemperature.Unit? {
    let codes: [String: RecipeTemperature.Unit] = ["CEL": .celsius, "FAH": .fahrenheit]
    let names: [String: RecipeTemperature.Unit] = [
      "°C": .celsius, "CELSIUS": .celsius, "°F": .fahrenheit, "FAHRENHEIT": .fahrenheit,
    ]
    let codeUnit = (code as? String).flatMap { codes[$0.uppercased()] }
    let textUnit = (text as? String).flatMap { names[$0.trimmingCharacters(in: .whitespaces).uppercased()] }
    guard code == nil || codeUnit != nil, text == nil || textUnit != nil,
          codeUnit == nil || textUnit == nil || codeUnit == textUnit else { return nil }
    return codeUnit ?? textUnit
  }

  private static func hasAllowedType(_ object: [String: Any], name: String) -> Bool {
    guard let declared = object["@type"] else { return true }
    let types = (declared as? [String]) ?? (declared as? String).map { [$0] } ?? []
    return types.contains(name) || types.contains("https://schema.org/" + name)
      || types.contains("http://schema.org/" + name)
  }
}
