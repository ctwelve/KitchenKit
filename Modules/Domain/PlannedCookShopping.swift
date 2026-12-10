// Kitchen Memory
// Copyright © 2026 the Kitchen Memory contributors.
// SPDX-License-Identifier: MIT

import Foundation
import KitchenEvidence

extension PlannedCookProjection {
  struct PurchaseContext {
    let purchase: PlannedCookPurchase
    let request: PlannedCookRequest
  }

  private struct PurchaseCorrection {
    let target: Operation.ID
    let operation: Operation.ID
    let replacement: PlannedCookPurchaseKind?
  }

  func projectedPurchases() -> [PurchaseContext] {
    let corrected = operations.compactMap { operation -> PurchaseCorrection? in
      if case let .correctPurchase(id, replacement) = operation.value {
        return PurchaseCorrection(target: id, operation: operation.id, replacement: replacement)
      }
      return nil
    }
    let corrections = Dictionary(grouping: corrected, by: \.target).mapValues { entries in
      let current = Set(graph.maximalNodes(among: entries.map(\.operation)))
      return entries.filter { current.contains($0.operation) }.map(\.replacement)
    }
    let purchases = operations.compactMap { operation -> PurchaseContext? in
      guard case let .purchase(row, request, kind) = operation.value else { return nil }
      let replacements = corrections[operation.id, default: []]
      return PurchaseContext(
        purchase: .init(
          id: operation.id, ingredient: row, original: kind, corrections: replacements, hasOverlap: false
        ),
        request: request
      )
    }
    let overlaps = purchaseOverlaps(purchases.map(\.purchase))
    return purchases.map { context in
      let purchase = context.purchase
      guard overlaps.contains(purchase.id) else { return context }
      return PurchaseContext(
        purchase: .init(id: purchase.id, ingredient: purchase.ingredient, original: purchase.original,
                        corrections: purchase.corrections, hasOverlap: true),
        request: context.request
      )
    }
  }

  func overlapGroups(_ contexts: [PurchaseContext]) -> [PlannedCookPurchaseOverlap] {
    let grouped = Dictionary(grouping: contexts.map(\.purchase).filter(\.hasOverlap), by: \.ingredient.id)
    return grouped.values.compactMap { entries in
      entries.first.map {
        PlannedCookPurchaseOverlap(ingredient: $0.ingredient, purchaseIDs: Set(entries.map(\.id)))
      }
    }.sorted { $0.id.rawValue.uuidString < $1.id.rawValue.uuidString }
  }

  private func purchaseOverlaps(_ purchases: [PlannedCookPurchase]) -> Set<Operation.ID> {
    let acknowledged = operations.compactMap { operation -> Set<Operation.ID>? in
      if case let .acceptOverlappingPurchases(_, ids) = operation.value { return Set(ids) }
      return nil
    }
    let live = purchases.filter { $0.current != nil || $0.hasCompetingCorrections }
    let byIngredient = Dictionary(grouping: live, by: \.ingredient.id)
    var overlaps = Set<Operation.ID>()
    for group in byIngredient.values {
      for (index, left) in group.enumerated() {
        for right in group.dropFirst(index + 1) {
          if graph.isAncestor(left.id, of: right.id) || graph.isAncestor(right.id, of: left.id) { continue }
          if acknowledged.contains(where: { $0.contains(left.id) && $0.contains(right.id) }) { continue }
          overlaps.insert(left.id)
          overlaps.insert(right.id)
        }
      }
    }
    return overlaps
  }

  func projectedShopping(
    _ ingredients: [PlannedCookIngredient], purchases: [PurchaseContext]
  ) -> [PlannedCookShoppingRequest] {
    let byIngredient = Dictionary(grouping: purchases, by: \.purchase.ingredient.id)
    return ingredients.compactMap { row in
      guard row.participatesInRequirements, case let .needToBuy(request)? = row.decision else { return nil }
      let entries = byIngredient[row.id, default: []]
      guard let outstanding = Self.outstanding(request, ingredient: row.ingredient, purchases: entries) else {
        return nil
      }
      return PlannedCookShoppingRequest(
        ingredient: row.ingredient, requested: request, outstanding: outstanding,
        purchasesNeedReview: entries.contains { $0.purchase.hasOverlap || $0.purchase.hasCompetingCorrections }
      )
    }
  }

  private static func outstanding(
    _ request: PlannedCookRequest, ingredient: RecipeIngredient, purchases: [PurchaseContext]
  ) -> PlannedCookShoppingRequest.Amount? {
    // Subtract only compatible amounts; never invent a quantity for wording.
    let requested = request.measure(for: ingredient)
    var remainder = requested?.quantity.normalized
    let live = purchases.filter { !$0.purchase.hasOverlap && !$0.purchase.hasCompetingCorrections }
    for entry in live {
      guard let purchase = entry.purchase.current else { continue }
      let old = entry.purchase.ingredient
      guard old.samePlanningIngredient(as: ingredient) else { continue }
      if purchase == .bought, entry.request == request, old.samePlanningRequirement(as: ingredient) { return nil }
      guard case let .partial(amount) = purchase,
            amount.unit == requested?.unit, let remaining = remainder else { continue }
      guard let comparison = remaining.planningComparison(to: amount.quantity) else {
        return request.amount(ingredient)
      }
      if comparison != .orderedDescending { return nil }
      guard let difference = remaining.planningSubtract(amount.quantity) else { return request.amount(ingredient) }
      remainder = difference
    }
    if let remainder, let requested { return .exact(.init(quantity: remainder, unit: requested.unit)) }
    return request.amount(ingredient)
  }
}

extension PlannedCookRequest {
  var isValid: Bool {
    switch self {
    case .requirement: true
    case let .exact(amount): amount.isPositive
    case let .wording(text): !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }
  }

  func measure(for ingredient: RecipeIngredient) -> PlannedCookMeasure? {
    switch self {
    case .requirement: ingredient.exactPlanningMeasure
    case let .exact(amount): amount
    case .wording: nil
    }
  }

  func amount(_ ingredient: RecipeIngredient) -> PlannedCookShoppingRequest.Amount {
    if let measure = measure(for: ingredient) { return .exact(measure) }
    if case let .wording(text) = self { return .wording(text) }
    return .ingredientRequirement
  }
}

extension PlannedCookPurchaseKind {
  var isValid: Bool {
    if case let .partial(amount) = self { return amount.isPositive }
    return true
  }
}

extension PlannedCookMeasure {
  var isPositive: Bool { (quantity.normalized?.numerator ?? 0) > 0 }
}

extension RecipeIngredient {
  var exactPlanningMeasure: PlannedCookMeasure? {
    guard presentationMode != .custom, let quantity, quantity.kind == .exact,
          let amount = quantity.lowerBound?.normalized, amount.numerator > 0 else { return nil }
    return .init(quantity: amount, unit: unitText)
  }

  func samePlanningIngredient(as other: RecipeIngredient) -> Bool {
    guard id == other.id, package == other.package else { return false }
    if let name = ingredientText, !name.isEmpty { return name == other.ingredientText }
    return originalText == other.originalText && customDisplayText == other.customDisplayText
  }

  func samePlanningRequirement(as other: RecipeIngredient) -> Bool {
    samePlanningIngredient(as: other) &&
      unitText == other.unitText &&
      scalingBehavior == other.scalingBehavior &&
      (presentationMode == .custom || other.presentationMode == .custom
        ? customDisplayText == other.customDisplayText && presentationMode == other.presentationMode
        : true) &&
      (normalizedPlanningQuantity == other.normalizedPlanningQuantity) &&
      (normalizedPlanningQuantity?.kind == .exact || originalText == other.originalText)
  }

  private var normalizedPlanningQuantity: QuantityExpression? {
    guard var quantity else { return nil }
    if let lower = quantity.lowerBound?.normalized { quantity.lowerBound = lower }
    if let upper = quantity.upperBound?.normalized { quantity.upperBound = upper }
    return quantity
  }

  func planningDifference(from previous: RecipeIngredient) -> PlannedCookQuantityDifference? {
    guard samePlanningIngredient(as: previous), let old = previous.exactPlanningMeasure,
          let new = exactPlanningMeasure, old.unit == new.unit,
          let comparison = new.quantity.planningComparison(to: old.quantity) else { return nil }
    switch comparison {
    case .orderedAscending:
      guard let change = old.quantity.planningSubtract(new.quantity) else { return nil }
      return .decreased(.init(quantity: change, unit: new.unit))
    case .orderedDescending:
      guard let change = new.quantity.planningSubtract(old.quantity) else { return nil }
      return .increased(.init(quantity: change, unit: new.unit))
    case .orderedSame: return nil
    }
  }
}

private extension RationalQuantity {
  struct CommonMeasure {
    let left: Int
    let right: Int
    let denominator: Int
  }

  func planningComparison(to other: Self) -> ComparisonResult? {
    guard let pair = planningCommonDenominator(with: other) else { return nil }
    return pair.left < pair.right ? .orderedAscending : pair.left == pair.right ? .orderedSame : .orderedDescending
  }

  func planningSubtract(_ other: Self) -> Self? {
    guard let pair = planningCommonDenominator(with: other), pair.left >= pair.right else { return nil }
    return Self(numerator: pair.left - pair.right, denominator: pair.denominator).normalized
  }

  func planningCommonDenominator(with other: Self) -> CommonMeasure? {
    guard let lhs = normalized, let rhs = other.normalized else { return nil }
    let ratio = RationalQuantity(numerator: lhs.denominator, denominator: rhs.denominator)
    guard let reduced = ratio.normalized else { return nil }
    let (left, overflowLeft) = lhs.numerator.multipliedReportingOverflow(by: reduced.denominator)
    let (right, overflowRight) = rhs.numerator.multipliedReportingOverflow(by: reduced.numerator)
    let (denominator, overflowDenominator) = lhs.denominator.multipliedReportingOverflow(by: reduced.denominator)
    guard !overflowLeft, !overflowRight, !overflowDenominator else { return nil }
    return CommonMeasure(left: left, right: right, denominator: denominator)
  }
}
