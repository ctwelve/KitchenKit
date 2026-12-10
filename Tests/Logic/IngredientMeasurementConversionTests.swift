// Kitchen Memory
// Copyright © 2026 the Kitchen Memory contributors.
// SPDX-License-Identifier: MIT

import Foundation
import KitchenKit
import XCTest

final class IngredientMeasurementConversionTests: XCTestCase {
  private let locale = Locale(identifier: "en_US")

  func testConversionStartsFromExactWorkingScaleAndRetainsAuthoredAmount() throws {
    let quantity = QuantityExpression(
      kind: .exact, lowerBound: .init(numerator: 2, denominator: 4), text: "half"
    )
    let ingredient = RecipeIngredient(
      originalText: "½ lb. potatoes", quantity: quantity, unitText: "lb.",
      ingredientText: "potatoes", parseState: .reviewed
    )
    let scale = try XCTUnwrap(RecipeScale(
      baseYield: .init(numerator: 2), workingYield: .init(numerator: 3)
    ))
    let working = ingredient.scaled(using: scale).ingredient.quantity

    guard case .converted(let display) = IngredientMeasurementConversion.convert(
      ingredient, workingQuantity: working, to: .ounce, locale: locale
    ) else {
      XCTFail("Expected the scaled amount in ounces")
      return
    }

    XCTAssertEqual(display.lower, "12")
    XCTAssertFalse(display.isApproximate)
    XCTAssertEqual(display.authoredQuantity, quantity)
    XCTAssertEqual(display.workingQuantity.lowerBound, .init(numerator: 3, denominator: 4))
    XCTAssertEqual(display.workingQuantity.text, "half")
    XCTAssertEqual(display.source.unitText, "lb.")
    XCTAssertEqual(ingredient.originalText, "½ lb. potatoes")
    XCTAssertEqual(ingredient.parseState, .reviewed)
  }

  func testFixedAmountConvertsAsAuthoredAndReviewAmountDoesNotConvert() throws {
    var ingredient = row("g", amount: 500)
    ingredient.scalingBehavior = .fixed
    let proposed = QuantityExpression(kind: .exact, lowerBound: .init(numerator: 1_500))

    let result = try display(ingredient, working: proposed, target: .kilogram)
    XCTAssertEqual(result.lower, "0.5")
    XCTAssertEqual(result.workingQuantity, ingredient.quantity)

    ingredient.scalingBehavior = .manualReview
    XCTAssertNil(IngredientMeasurementConversion.source(for: ingredient))
    XCTAssertEqual(
      IngredientMeasurementConversion.convert(ingredient, workingQuantity: proposed, to: .kilogram, locale: locale),
      .unchanged
    )
  }

  func testPackageConversionKeepsCountUnitSourceAndProvenance() throws {
    var ingredient = row("cans", amount: 2)
    ingredient.originalText = "2 (6-oz.) cans tomatoes"
    ingredient.package = PackageDescription(
      quantity: .init(kind: .exact, lowerBound: .init(numerator: 6)), unitText: "oz."
    )
    ingredient.ingredientText = "tomatoes"
    ingredient.parseState = .edited
    let authored = ingredient
    let scale = try XCTUnwrap(RecipeScale(
      baseYield: .init(numerator: 2), workingYield: .init(numerator: 3)
    ))
    let working = ingredient.scaled(using: scale).ingredient.quantity

    let result = try display(ingredient, working: working, target: .gram)

    XCTAssertEqual(working?.lowerBound, .init(numerator: 3))
    XCTAssertEqual(result.source.position, .packageContents)
    XCTAssertEqual(result.source.unitText, "oz.")
    XCTAssertEqual(result.authoredQuantity, ingredient.package?.quantity)
    XCTAssertEqual(result.workingQuantity, result.authoredQuantity)
    XCTAssertEqual(result.lower, "170")
    XCTAssertTrue(result.wasRounded)
    XCTAssertEqual(ingredient, authored)
  }

  func testApproximationRetainsAuthoredQualificationAndUsesRegionalDecimals() throws {
    var ingredient = row("kg", amount: 1)
    ingredient.quantity = QuantityExpression(
      kind: .approximate, lowerBound: .init(numerator: 1), text: "roughly a kilo"
    )
    ingredient.presentationMode = .custom
    ingredient.customDisplayText = "A generous kilo of potatoes"

    let exactConversion = try display(ingredient, target: .gram)
    XCTAssertEqual(exactConversion.lower, "1000")
    XCTAssertTrue(exactConversion.isApproximate)
    XCTAssertFalse(exactConversion.wasRounded)
    XCTAssertEqual(exactConversion.authoredQuantity.text, "roughly a kilo")
    XCTAssertEqual(ingredient.customDisplayText, "A generous kilo of potatoes")

    let roundedConversion = try display(ingredient, target: .pound, locale: Locale(identifier: "fr_FR"))
    XCTAssertEqual(roundedConversion.lower, "2,2")
    XCTAssertTrue(roundedConversion.isApproximate)
    XCTAssertTrue(roundedConversion.wasRounded)
  }

  func testKeepsASelectedUnitAndStartsFromExactDataOnEveryDisplayChange() throws {
    let ingredient = row("kg", amount: 123_456)
    let first = try display(ingredient, target: .gram)
    XCTAssertEqual(first.target, .gram)
    XCTAssertEqual(first.lower, "123000000")
    XCTAssertTrue(first.isApproximate)

    let second = try display(ingredient, target: .pound)
    XCTAssertEqual(second.lower, "272000")
    XCTAssertEqual(try display(ingredient, target: .gram), first)
    XCTAssertEqual(ingredient.quantity?.lowerBound, .init(numerator: 123_456))
    XCTAssertEqual(ingredient.unitText, "kg")
  }

  func testThreeSignificantDigitsExpandOnlyWhenAConversionWouldHideARange() throws {
    var ingredient = row("mL", amount: 1_000)
    ingredient.quantity = .init(
      kind: .range, lowerBound: .init(numerator: 1_000), upperBound: .init(numerator: 2_000)
    )
    let ordinary = try display(ingredient, target: .liter)
    XCTAssertEqual(ordinary.lower, "1")
    XCTAssertEqual(ordinary.upper, "2")
    XCTAssertFalse(ordinary.wasRounded)

    ingredient.quantity = .init(
      kind: .range, lowerBound: .init(numerator: 1_001), upperBound: .init(numerator: 1_002)
    )
    let narrow = try display(ingredient, target: .liter, locale: Locale(identifier: "de_DE"))
    XCTAssertEqual(narrow.lower, "1,001")
    XCTAssertEqual(narrow.upper, "1,002")
    XCTAssertFalse(narrow.wasRounded)

    ingredient.quantity?.upperBound = .init(numerator: 2_002, denominator: 2)
    let equal = try display(ingredient, target: .liter)
    XCTAssertEqual(equal.lower, "1")
    XCTAssertEqual(equal.upper, "1")
    XCTAssertTrue(equal.wasRounded)
  }

  func testTinyPositiveAmountsDoNotRoundToZero() throws {
    var ingredient = row("mL", amount: 1)
    ingredient.quantity?.lowerBound = .init(numerator: 1, denominator: Int.max)

    let tiny = try display(ingredient, target: .liter)

    XCTAssertEqual(tiny.lower, "0.000000000000000000000108")
    XCTAssertTrue(tiny.wasRounded)
    XCTAssertEqual(try display(row("mL", amount: 0), target: .liter).lower, "0")
  }

  func testBareLocalizedSpoonsStillNeedConfirmationAndExplicitSourceWins() throws {
    let ingredient = row("  Cucharadas. ", amount: 1)
    let australia = Locale(identifier: "fr_AU")
    XCTAssertEqual(IngredientCupSpoonDefinition.suggested(for: australia), .australian)
    XCTAssertEqual(IngredientCupSpoonDefinition.suggested(for: Locale(identifier: "es_US")), .usCustomary)
    XCTAssertEqual(IngredientCupSpoonDefinition.suggested(for: Locale(identifier: "en_CA")), .metric)
    XCTAssertEqual(IngredientMeasurementConversion.source(for: ingredient)?.unit, .tablespoon)
    XCTAssertEqual(
      IngredientMeasurementConversion.convert(ingredient, workingQuantity: nil, to: .milliliter, locale: australia),
      .needsSourceDefinition
    )

    let confirmed = try display(ingredient, target: .milliliter, sourceDefinition: .australian)
    XCTAssertEqual(confirmed.lower, "20")
    XCTAssertEqual(confirmed.sourceDefinition, .australian)
    XCTAssertEqual(confirmed.source.unitText, "  Cucharadas. ")

    let explicit = try display(row("cuillère  à soupe (metric)", amount: 1),
                               target: .milliliter, sourceDefinition: .australian)
    XCTAssertEqual(explicit.lower, "15")
    XCTAssertEqual(explicit.sourceDefinition, .metric)

    let qualifiedAbbreviation = try display(row("c. à s. (Australian)", amount: 1), target: .milliliter)
    XCTAssertEqual(qualifiedAbbreviation.lower, "20")
    XCTAssertEqual(IngredientMeasurementConversion.source(for: row("c. à t.", amount: 1))?.unit, .teaspoon)
    XCTAssertEqual(IngredientMeasurementConversion.source(for: row("cdas.", amount: 1))?.unit, .tablespoon)
  }

  func testCustomaryAndLabelingCupsAreDifferentFromMetricCups() throws {
    let customary = row("US customary cup", amount: 1)
    let labeling = row("U.S. nutrition labeling cup", amount: 1)
    let metric = row("metric cup", amount: 1)

    XCTAssertEqual(try display(customary, target: .milliliter).lower, "237")
    XCTAssertEqual(try display(labeling, target: .milliliter).lower, "240")
    XCTAssertEqual(try display(metric, target: .milliliter).lower, "250")
    let alternateCup = try display(customary, target: .cup, targetDefinition: .metric)
    XCTAssertEqual(alternateCup.lower, "0.946")
    XCTAssertEqual(alternateCup.targetDefinition, .metric)
    XCTAssertEqual(
      IngredientMeasurementConversion.convert(metric, workingQuantity: nil, to: .cup, locale: locale),
      .unchanged
    )
    XCTAssertEqual(
      IngredientMeasurementConversion.convert(
        metric, workingQuantity: nil, to: .cup, targetDefinition: .metric, locale: locale
      ), .unchanged
    )
    let spoons = try display(customary, target: .tablespoon, targetDefinition: .usCustomary)
    XCTAssertEqual(spoons.lower, "16")
    XCTAssertFalse(spoons.isApproximate)
    XCTAssertEqual(
      try display(row("us customary teaspoon", amount: 1), target: .milliliter).lower, "4.93"
    )
  }

  func testUnknownInformalAndIncompatibleUnitsStayAuthored() {
    for wording in ["splash", "pinch", "dash", "fl oz", "T", "t", "gr", "cuillère", "libra", "cupful", "oz.."] {
      let ingredient = row(wording, amount: 1)
      XCTAssertNil(IngredientMeasurementConversion.source(for: ingredient), wording)
      XCTAssertEqual(
        IngredientMeasurementConversion.convert(ingredient, workingQuantity: nil, to: .milliliter, locale: locale),
        .unchanged, wording
      )
    }

    XCTAssertEqual(
      IngredientMeasurementConversion.convert(row("cup", amount: 1), workingQuantity: nil, to: .gram, locale: locale),
      .unchanged
    )
    var textAmount = row("g", amount: 1)
    textAmount.quantity = .init(kind: .text, lowerBound: .init(numerator: 1), text: "to taste")
    XCTAssertNil(IngredientMeasurementConversion.source(for: textAmount))
  }

  func testInvalidAndUnrepresentablyNarrowRangesDoNotInventPrecision() {
    var ingredient = row("mL", amount: 1)
    let ranges: [(RationalQuantity, RationalQuantity?)] = [
      (.init(numerator: 2), .init(numerator: 1)),
      (.init(numerator: Int.max - 1), .init(numerator: Int.max)),
      (.init(numerator: -1), .init(numerator: 1)),
      (.init(numerator: 1, denominator: 0), .init(numerator: 1)),
      (.init(numerator: 1), nil),
      (.init(numerator: 9_007_199_254_740_892), .init(numerator: 9_007_199_254_740_893)),
      (
        .init(numerator: 9_007_199_254_740_973, denominator: 9_007_199_254_741_011),
        .init(numerator: 4_503_599_627_370_486, denominator: 4_503_599_627_370_505)
      ),
    ]
    for (lower, upper) in ranges {
      ingredient.quantity = .init(kind: .range, lowerBound: lower, upperBound: upper)
      XCTAssertEqual(
        IngredientMeasurementConversion.convert(ingredient, workingQuantity: nil, to: .liter, locale: locale),
        .unchanged
      )
    }
  }

  private func row(_ unit: String, amount: Int) -> RecipeIngredient {
    RecipeIngredient(
      originalText: "\(amount) \(unit) oil", quantity: .init(kind: .exact, lowerBound: .init(numerator: amount)),
      unitText: unit, ingredientText: "oil", parseState: .reviewed
    )
  }

  private func display(
    _ ingredient: RecipeIngredient,
    working: QuantityExpression? = nil,
    target: IngredientMeasurementUnit,
    sourceDefinition: IngredientCupSpoonDefinition? = nil,
    targetDefinition: IngredientCupSpoonDefinition? = nil,
    locale: Locale? = nil
  ) throws -> IngredientMeasurementConversion.Display {
    let result = IngredientMeasurementConversion.convert(
      ingredient, workingQuantity: working, to: target, sourceDefinition: sourceDefinition,
      targetDefinition: targetDefinition, locale: locale ?? self.locale
    )
    let converted: IngredientMeasurementConversion.Display? = if case .converted(let display) = result {
      display
    } else {
      nil
    }
    return try XCTUnwrap(converted, "Expected display conversion for \(ingredient.originalText) to \(target)")
  }
}
