// Kitchen Memory
// Copyright © 2026 the Kitchen Memory contributors.
// SPDX-License-Identifier: MIT

import Foundation
import KitchenKit
import Testing

struct RecipeTemperatureLocaleTests {
  @Test func localeWithRomanNumeralsStillAcceptsAnExactSignedDecimalTemperature() {
    let locale = Locale(identifier: "en-u-nu-roman")
    let temperature = RecipeTemperature(authoredAmount: "-1.25", unit: .celsius, locale: locale)
    #expect(temperature?.value == .init(numerator: -5, denominator: 4))
    #expect(temperature?.unit == .celsius)
  }
}
