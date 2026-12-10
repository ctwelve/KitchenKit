// Kitchen Memory
// Copyright © 2026 the Kitchen Memory contributors.
// SPDX-License-Identifier: MIT

extension RecipeDraftHistoryChange {
  struct IngredientFields: Codable, Sendable {
    let id: RecipeIngredient.ID
    let value: RecipeDraftIngredientHistoryValue
    let priorConflict: IngredientTextReconciliation.Conflict?

    static func interpretation(
      _ observed: IngredientTextReconciliation.Conflict, prior: RecipeIngredient, accepting: Bool,
      in session: RecipeEditSession
    ) -> Self? {
      let id = observed.id
      guard prior.id == id, let line = session.ingredientText?.ingredientLine(id), line.isInterpreted,
            line.conflict == observed, line.source.utf8.elementsEqual(observed.proposed.originalText.utf8),
            let before = line.ingredient, matchesPriorInterpretation(before, prior) else { return nil }
      return Self(id: id, value: .interpretation(wording: line.source, before: before,
        after: accepting ? observed.proposed : before), priorConflict: observed)
    }

    private static func matchesPriorInterpretation(_ current: RecipeIngredient, _ prior: RecipeIngredient) -> Bool {
      current.originalText.utf8.elementsEqual(prior.originalText.utf8) && current.quantity == prior.quantity
        && current.unitText == prior.unitText && current.package == prior.package
        && current.ingredientText == prior.ingredientText && current.preparation == prior.preparation
        && current.parseState == prior.parseState
    }

    static func precision(_ id: RecipeIngredient.ID, choice: RecipeDraftIngredientChoice,
                          in session: RecipeEditSession) -> Self? {
      guard let row = session.ingredientSections.lazy.flatMap(\.ingredients).first(where: { $0.id == id }),
            let mutation = choice.prepare(from: row) else { return nil }
      return Self(id: id, value: mutation, priorConflict: session.ingredientText?.ingredientLine(id)?.conflict)
    }

    func apply(to session: inout RecipeEditSession, forward: Bool) -> Bool {
      let line = session.ingredientText?.ingredientLine(id)
      guard line?.conflict == (forward ? priorConflict : nil) else { return false }
      if case .interpretation(let wording, _, _) = value {
        guard line?.source == wording, line?.isInterpreted == true else { return false }
      }
      for section in session.ingredientSections.indices {
        guard let index = session.ingredientSections[section].ingredients.firstIndex(where: { $0.id == id })
        else { continue }
        var row = line?.ingredient ?? session.ingredientSections[section].ingredients[index]
        guard value.apply(to: &row, forward: forward) else { return false }
        if var document = session.ingredientText, var line {
          line.ingredient = row
          line.conflict = forward ? nil : priorConflict
          document.restoreHistoryLines([line])
          session.updateIngredientText(document)
        } else {
          session.ingredientSections[section].ingredients[index] = row
        }
        return true
      }
      return false
    }
  }
}

enum RecipeDraftIngredientHistoryValue: Codable, Sendable {
  case interpretation(wording: String, before: RecipeIngredient, after: RecipeIngredient)
  case presentation(before: RecipeIngredient.PresentationMode, after: RecipeIngredient.PresentationMode)
  case optional(before: Bool, after: Bool)
  case scaling(before: RecipeIngredient.ScalingBehavior, after: RecipeIngredient.ScalingBehavior)
  case quantity(RecipeDraftHistoryChange.QuantityEdit)
  case packageQuantity(RecipeDraftHistoryChange.QuantityEdit)
  case package(before: PackageDescription?, after: PackageDescription?)
}

extension RecipeDraftIngredientHistoryValue {
  fileprivate func apply(to row: inout RecipeIngredient, forward: Bool) -> Bool {
    switch self {
    case .interpretation(_, let before, let after):
      let from = forward ? before : after, target = forward ? after : before
      return Self.patch(&row.originalText, from.originalText, target.originalText)
        && Self.patch(&row.quantity, from.quantity, target.quantity)
        && Self.patch(&row.unitText, from.unitText, target.unitText)
        && Self.patch(&row.package, from.package, target.package)
        && Self.patch(&row.ingredientText, from.ingredientText, target.ingredientText)
        && Self.patch(&row.preparation, from.preparation, target.preparation)
        && Self.patch(&row.parseState, from.parseState, target.parseState)
    case .presentation(let before, let after):
      return Self.patch(&row.presentationMode, forward ? before : after, forward ? after : before)
    case .optional(let before, let after):
      return Self.patch(&row.isOptional, forward ? before : after, forward ? after : before)
    case .scaling(let before, let after):
      return Self.patch(&row.scalingBehavior, forward ? before : after, forward ? after : before)
    case .quantity(let edit):
      return edit.apply(to: &row.quantity, forward: forward)
    case .packageQuantity(let edit):
      var amount = row.package?.quantity
      guard row.package != nil, edit.apply(to: &amount, forward: forward), let amount else { return false }
      row.package?.quantity = amount
      return true
    case .package(let before, let after):
      return Self.patch(&row.package, forward ? before : after, forward ? after : before)
    }
  }

  private static func patch<T: Equatable>(_ value: inout T, _ before: T, _ after: T) -> Bool {
    if before == after { return true }
    guard value == before else { return false }
    value = after
    return true
  }
}

extension RecipeDraftIngredientChoice {
  fileprivate func prepare(from row: RecipeIngredient) -> RecipeDraftIngredientHistoryValue? {
    switch self {
    case .presentation(let value):
      return value == row.presentationMode ? nil : .presentation(before: row.presentationMode, after: value)
    case .optional(let value):
      return value == row.isOptional ? nil : .optional(before: row.isOptional, after: value)
    case .scaling(let value):
      return value == row.scalingBehavior ? nil : .scaling(before: row.scalingBehavior, after: value)
    case .quantity(let choice):
      return choice.prepare(from: row.quantity).map { .quantity($0) }
    case .packageQuantity(let choice):
      guard let quantity = row.package?.quantity else { return nil }
      return choice.prepare(from: quantity, allowsNone: false).map { .packageQuantity($0) }
    case .addPackage:
      guard row.package == nil else { return nil }
      return .package(before: nil, after: PackageDescription(
        quantity: QuantityExpression(kind: .exact, lowerBound: RationalQuantity(numerator: 1)), unitText: ""))
    case .removePackage:
      guard let package = row.package else { return nil }
      return .package(before: package, after: nil)
    }
  }
}
