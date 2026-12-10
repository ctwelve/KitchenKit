// Kitchen Memory
// Copyright © 2026 the Kitchen Memory contributors.
// SPDX-License-Identifier: MIT

import Foundation

/// A quantity that can be converted without losing a meaningful authored endpoint.
struct IngredientMeasurementBounds {
  private let lower: Double
  private let upper: Double?
  private let hasDistinctEndpoints: Bool

  init?(_ quantity: QuantityExpression) {
    guard let first = quantity.lowerBound?.normalized else { return nil }
    lower = Double(first.numerator) / Double(first.denominator)
    switch quantity.kind {
    case .exact, .approximate:
      upper = nil
      hasDistinctEndpoints = false
    case .range:
      guard let last = quantity.upperBound?.normalized else { return nil }
      let lastValue = Double(last.numerator) / Double(last.denominator)
      let exactLower = first.numerator.multipliedFullWidth(by: last.denominator)
      let exactUpper = last.numerator.multipliedFullWidth(by: first.denominator)
      // Check the exact ordering as well as the deliberately approximate Double
      // representation. Coalesced or misordered readings stay authored.
      guard first == last || (exactLower < exactUpper && lower < lastValue) else { return nil }
      upper = lastValue
      hasDistinctEndpoints = first != last
    case .none, .text:
      return nil
    }
  }

  func converted(
    from source: IngredientMeasurementUnit,
    definition sourceDefinition: IngredientCupSpoonDefinition?,
    to target: IngredientMeasurementUnit,
    definition targetDefinition: IngredientCupSpoonDefinition?,
    locale: Locale
  ) -> FormattedIngredientMeasurement? {
    let convert: (Double) -> Double
    switch source.dimension {
    case .mass:
      guard let from = source.massUnit, let destination = target.massUnit else { return nil }
      convert = { Measurement(value: $0, unit: from).converted(to: destination).value }
    case .volume:
      guard let from = source.volumeUnit(for: sourceDefinition),
            let destination = target.volumeUnit(for: targetDefinition) else { return nil }
      convert = { Measurement(value: $0, unit: from).converted(to: destination).value }
    }
    return FormattedIngredientMeasurement(
      lower: convert(lower), upper: upper.map(convert),
      hasDistinctEndpoints: hasDistinctEndpoints, locale: locale
    )
  }
}

struct FormattedIngredientMeasurement {
  let lower: String
  let upper: String?
  let wasRounded: Bool

  init?(lower: Double, upper: Double?, hasDistinctEndpoints: Bool, locale: Locale) {
    let neutral = FloatingPointFormatStyle<Double>.number
      .locale(Locale(identifier: "en_US_POSIX")).grouping(.never)

    // Seventeen significant digits are sufficient to distinguish different
    // Double values. Most readings use three; add digits only if necessary.
    for digits in 3...17 {
      let style = neutral.precision(.significantDigits(1...digits))
      let first = lower.formatted(style)
      let last = upper.map { $0.formatted(style) }
      guard !hasDistinctEndpoints || first != last else { continue }
      guard let roundedLower = Double(first), lower == 0 || roundedLower > 0 else { continue }
      let upperWasRounded: Bool
      if let upper, let last {
        guard let roundedUpper = Double(last), upper == 0 || roundedUpper > 0 else { continue }
        upperWasRounded = Self.differs(upper, from: roundedUpper)
      } else {
        upperWasRounded = false
      }

      let localized = style.locale(locale)
      self.lower = lower.formatted(localized)
      self.upper = upper.map { $0.formatted(localized) }
      self.wasRounded = Self.differs(lower, from: roundedLower) || upperWasRounded
      return
    }
    return nil
  }

  private static func differs(_ value: Double, from rounded: Double) -> Bool {
    // Do not flag binary noise from a unit calculation that is otherwise exact
    // at the display precision (for example, a small terminating decimal).
    abs(value - rounded) > 2 * max(value.ulp, rounded.ulp)
  }
}

private extension IngredientMeasurementUnit {
  var massUnit: UnitMass? {
    switch self {
    case .gram: .grams
    case .kilogram: .kilograms
    case .ounce: UnitMass(symbol: "oz", converter: UnitConverterLinear(coefficient: 0.028349523125))
    case .pound: UnitMass(symbol: "lb", converter: UnitConverterLinear(coefficient: 0.45359237))
    default: nil
    }
  }

  func volumeUnit(for definition: IngredientCupSpoonDefinition?) -> UnitVolume? {
    switch self {
    case .milliliter: return .milliliters
    case .liter: return .liters
    case .cup, .tablespoon, .teaspoon:
      guard let capacity = definition?.milliliters(for: self) else { return nil }
      return UnitVolume(symbol: rawValue, converter: UnitConverterLinear(coefficient: capacity / 1_000))
    default: return nil
    }
  }
}
