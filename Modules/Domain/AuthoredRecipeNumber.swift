// Kitchen Memory
// Copyright © 2026 the Kitchen Memory contributors.
// SPDX-License-Identifier: MIT

import Foundation

/// Parses bounded exact authored integers, decimals and simple ratios without rounding or conversion.
enum AuthoredRecipeNumber {
  static let maximumQuantityComponent = 1_000_000

  static func ratio(_ source: String, decimalSeparator: String) -> RationalQuantity? {
    var body = source.trimmingCharacters(in: .whitespacesAndNewlines)
    var sign = 1
    if body.first == "-" || body.first == "−" {
      sign = -1
      body.removeFirst()
    } else if body.first == "+" {
      body.removeFirst()
    }
    let fraction = body.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
    if fraction.count == 2, let numerator = digits(fraction[0]), let denominator = digits(fraction[1]),
       denominator > 0 {
      return reduced(numerator, denominator, sign: sign)
    }
    let parts = body.components(separatedBy: decimalSeparator)
    if parts.count == 1, let value = digits(body) {
      return reduced(value, 1, sign: sign)
    }
    guard parts.count == 2, let whole = digits(parts[0]), let decimal = digits(parts[1]),
          parts[1].count <= 6 else { return nil }
    let denominator = (0..<parts[1].count).reduce(1) { value, _ in value * 10 }
    return reduced(whole * denominator + decimal, denominator, sign: sign)
  }

  private static func digits(_ text: String) -> Int? {
    guard !text.isEmpty, text.count <= 7, text.allSatisfy({ $0.isASCII && $0.isNumber }),
          let value = Int(text), value <= maximumQuantityComponent else { return nil }
    return value
  }

  private static func reduced(_ numerator: Int, _ denominator: Int, sign: Int) -> RationalQuantity? {
    guard let magnitude = RationalQuantity(numerator: numerator, denominator: denominator).normalized,
          magnitude.numerator <= maximumQuantityComponent else { return nil }
    return RationalQuantity(numerator: magnitude.numerator * sign, denominator: magnitude.denominator)
  }
}
