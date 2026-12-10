// Kitchen Memory
// Copyright © 2026 the Kitchen Memory contributors.
// SPDX-License-Identifier: MIT

extension RecipeDraftQuantityChoice {
  func prepare(from amount: QuantityExpression?, allowsNone: Bool = true,
               allowsText: Bool = true) -> RecipeDraftHistoryChange.QuantityEdit? {
    switch self {
    case .kind(let kind):
      guard kind != (amount?.kind ?? .none) else { return nil }
      let result: QuantityExpression?
      switch kind {
      case .none:
        guard allowsNone else { return nil }
        result = nil
      case .exact, .range, .approximate:
        result = QuantityExpression(kind: kind, lowerBound: amount?.lowerBound ?? RationalQuantity(numerator: 1),
          upperBound: kind == .range ? (amount?.upperBound ?? RationalQuantity(numerator: 2)) : nil, text: amount?.text)
      case .text:
        guard allowsText else { return nil }
        result = QuantityExpression(kind: .text, text: amount?.text ?? "")
      }
      return .kind(before: amount, after: result)
    case .adjust(let bound, let offset):
      guard let amount, offset == -1 || offset == 1,
            amount.kind == .exact || amount.kind == .range || amount.kind == .approximate,
            bound == .lower || amount.kind == .range else { return nil }
      let before = amount[keyPath: bound.path]
      var value = before ?? RationalQuantity(numerator: 1)
      let (numerator, overflow) = value.numerator.addingReportingOverflow(offset)
      guard !overflow, numerator >= 0 else { return nil }
      value.numerator = numerator
      return .bound(kind: amount.kind, bound: bound, before: before, after: value)
    }
  }
}

extension RecipeDraftQuantityChoice.Bound {
  fileprivate var path: WritableKeyPath<QuantityExpression, RationalQuantity?> {
    switch self {
    case .lower: \.lowerBound
    case .upper: \.upperBound
    }
  }
}

extension RecipeDraftHistoryChange {
  enum QuantityEdit: Codable, Sendable {
    case kind(before: QuantityExpression?, after: QuantityExpression?)
    case bound(kind: QuantityExpression.Kind, bound: RecipeDraftQuantityChoice.Bound,
               before: RationalQuantity?, after: RationalQuantity)

    func apply(to value: inout QuantityExpression?, forward: Bool) -> Bool {
      switch self {
      case .kind(let before, let after):
        guard value == (forward ? before : after) else { return false }
        value = forward ? after : before
      case .bound(let kind, let bound, let before, let after):
        guard value?.kind == kind, value?[keyPath: bound.path] == (forward ? before : after) else { return false }
        value?[keyPath: bound.path] = forward ? after : before
      }
      return true
    }
  }

  struct YieldScaling: Codable, Sendable {
    let before: RecipeYield?
    let after: RecipeYield

    static func preparing(_ enabling: Bool, from yield: RecipeYield?) -> Self? {
      guard enabling != (yield?.quantity != nil) else { return nil }
      var result = yield ?? RecipeYield(originalText: "")
      if enabling {
        result.quantity = QuantityExpression(kind: .exact, lowerBound: RationalQuantity(numerator: 1))
      } else {
        result.quantity = nil
        result.unitText = nil
      }
      return Self(before: yield, after: result)
    }

    func apply(to yield: inout RecipeYield?, forward: Bool) -> Bool {
      let expected = forward ? before : after
      let target = forward ? after : before
      guard yield?.quantity == expected?.quantity, yield?.unitText == expected?.unitText else { return false }
      let wording = yield?.originalText ?? ""
      guard target != nil || !wording.isEmpty else { yield = nil; return true }
      yield = RecipeYield(quantity: target?.quantity, unitText: target?.unitText, originalText: wording)
      return true
    }
  }
}
