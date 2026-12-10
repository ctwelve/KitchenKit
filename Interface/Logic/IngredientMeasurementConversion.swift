// Kitchen Memory
// Copyright © 2026 the Kitchen Memory contributors.
// SPDX-License-Identifier: MIT

import Foundation

/// An explicitly chosen display unit. Cup and spoon units also need a definition.
public enum IngredientMeasurementUnit: String, Codable, CaseIterable, Sendable {
  public enum Dimension: Sendable {
    case mass, volume
  }

  case gram, kilogram, ounce, pound
  case milliliter, liter, cup, tablespoon, teaspoon

  /// Ounces here are avoirdupois mass, not fluid ounces.
  public var dimension: Dimension {
    switch self {
    case .gram, .kilogram, .ounce, .pound: .mass
    case .milliliter, .liter, .cup, .tablespoon, .teaspoon: .volume
    }
  }

  public var requiresDefinition: Bool {
    switch self {
    case .cup, .tablespoon, .teaspoon: true
    default: false
    }
  }
}

/// A named cup-and-spoon convention, distinct from a locale or Recipe language.
public enum IngredientCupSpoonDefinition: String, Codable, CaseIterable, Sendable {
  case usCustomary, usLabeling, metric, australian

  /// Suggests a convention for a person to confirm, never a source interpretation.
  public static func suggested(for locale: Locale) -> Self {
    switch locale.region?.identifier {
    case "US": .usCustomary
    case "AU": .australian
    default: .metric
    }
  }

  /// The stated capacity of a cup, tablespoon, or teaspoon under this definition.
  public func milliliters(for unit: IngredientMeasurementUnit) -> Double? {
    switch (self, unit) {
    case (.usCustomary, .cup): 236.5882365
    case (.usCustomary, .tablespoon): 14.78676478125
    case (.usCustomary, .teaspoon): 4.92892159375
    case (.usLabeling, .cup): 240
    case (.metric, .cup), (.australian, .cup): 250
    case (.usLabeling, .tablespoon), (.metric, .tablespoon): 15
    case (.australian, .tablespoon): 20
    case (.usLabeling, .teaspoon), (.metric, .teaspoon), (.australian, .teaspoon): 5
    default: nil
    }
  }
}

/// Pure reading-time conversion. It never replaces an authored quantity or Session Fact.
public enum IngredientMeasurementConversion {
  public enum Position: Sendable {
    case amount, packageContents
  }

  public struct Source: Equatable, Sendable {
    public let unit: IngredientMeasurementUnit
    /// The exact spelling retained in the structured Recipe row.
    public let unitText: String
    /// Only a definition specified by the authored unit, never a regional guess.
    public let definition: IngredientCupSpoonDefinition?
    public let position: Position

    public var requiresDefinition: Bool { unit.requiresDefinition && definition == nil }
  }

  public struct Display: Equatable, Sendable {
    public let source: Source
    /// The source definition actually used, if any.
    public let sourceDefinition: IngredientCupSpoonDefinition?
    public let target: IngredientMeasurementUnit
    public let targetDefinition: IngredientCupSpoonDefinition?
    /// Original and working quantities remain exact and retain their qualifications.
    public let authoredQuantity: QuantityExpression
    public let workingQuantity: QuantityExpression
    /// Localized numeric text, without unit labels or an approximation marker.
    public let lower: String
    public let upper: String?
    public let wasRounded: Bool
    /// Present one approximation indicator even if the source and rounding both qualify it.
    public var isApproximate: Bool {
      authoredQuantity.kind == .approximate || workingQuantity.kind == .approximate || wasRounded
    }
  }

  public enum Result: Equatable, Sendable {
    /// Preserve the existing display. No eligible, meaningfully different conversion exists.
    case unchanged
    /// A supported source cup or spoon is ambiguous and needs the cook's confirmation.
    case needsSourceDefinition
    case converted(Display)
  }

  /// Identifies a convertible amount without inferring structure from authored free text.
  public static func source(for ingredient: RecipeIngredient) -> Source? {
    measurement(in: ingredient)?.source
  }

  /// Renders a selected unit from the exact working quantity for this reading.
  ///
  /// Pass the accepted working quantity from existing scaling, or nil for the authored
  /// quantity. Fixed rows always use their authored quantity, manual-review rows remain
  /// unchanged, and package contents never use the working package count. Explicit
  /// source definitions override confirmed defaults. The locale only formats numbers.
  public static func convert(
    _ ingredient: RecipeIngredient,
    workingQuantity: QuantityExpression?,
    to target: IngredientMeasurementUnit,
    sourceDefinition: IngredientCupSpoonDefinition? = nil,
    targetDefinition: IngredientCupSpoonDefinition? = nil,
    locale: Locale
  ) -> Result {
    guard let measurement = measurement(in: ingredient),
          measurement.source.unit.dimension == target.dimension,
          !target.requiresDefinition || targetDefinition != nil else { return .unchanged }

    let source = measurement.source
    let usesWorkingAmount = source.position == .amount && ingredient.scalingBehavior == .linear
    let working = (usesWorkingAmount ? workingQuantity : nil) ?? measurement.quantity
    guard let bounds = IngredientMeasurementBounds(working) else { return .unchanged }

    let fromDefinition = source.unit.requiresDefinition ? source.definition ?? sourceDefinition : nil
    let toDefinition = target.requiresDefinition ? targetDefinition : nil
    if source.requiresDefinition, fromDefinition == nil { return .needsSourceDefinition }
    if source.unit == target,
       fromDefinition?.milliliters(for: source.unit) == toDefinition?.milliliters(for: target) {
      return .unchanged
    }

    guard let formatted = bounds.converted(
      from: source.unit, definition: fromDefinition, to: target, definition: toDefinition, locale: locale
    ) else { return .unchanged }
    return .converted(Display(
      source: source, sourceDefinition: fromDefinition, target: target, targetDefinition: toDefinition,
      authoredQuantity: measurement.quantity, workingQuantity: working,
      lower: formatted.lower, upper: formatted.upper, wasRounded: formatted.wasRounded
    ))
  }
}
