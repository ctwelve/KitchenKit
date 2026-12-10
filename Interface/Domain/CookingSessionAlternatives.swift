// Kitchen Memory
// Copyright © 2026 the Kitchen Memory contributors.
// SPDX-License-Identifier: MIT

public extension CookingSessionProjection {
  /// Current choices, inheriting an authored default only when nobody has made a choice.
  var alternatives: [IngredientAlternativeOptions] {
    let groups = snapshot.ingredientAlternatives
    if let workingScale { return alternatives(for: workingScale) }
    let candidates = competingWorkingScales
    return groups.map { group in
      let choices = Set(candidates.map { group.applying($0.alternativeSelections).selectedOptionID })
      return choices.count > 1
        ? group.choosing(nil, conflicted: true)
        : candidates.first.map { group.applying($0.alternativeSelections) } ?? group
    }
  }

  /// The ingredient choices shown together in one retained working-scale version.
  func alternatives(for scale: SessionWorkingScale) -> [IngredientAlternativeOptions] {
    snapshot.ingredientAlternatives.map { $0.applying(scale.alternativeSelections) }
  }

  /// Confirmed ingredient progress for options not currently chosen remains evidence.
  var alternativeMismatches: [SessionIngredient] {
    let mismatched = Set(alternatives.flatMap { group in
      group.options.map(\.id).filter { $0 != group.selectedOptionID }
    })
    let accounted = Set(progress.compactMap { value -> SessionIngredient.ID? in
      guard case let .ingredient(id) = value.target, value.state == .ingredient(.accounted) else { return nil }
      return id
    })
    return snapshot.ingredientSections.flatMap(\.ingredients).filter {
      mismatched.contains($0.value.id) && accounted.contains($0.id)
    }
  }

  /// A standalone choice cannot settle other groups or select different working amounts.
  func canChooseAlternative(in groupID: IngredientAlternative.ID) -> Bool {
    uncontestedAmounts != nil && alternatives.allSatisfy { !$0.hasCompetingChoices || $0.id == groupID }
  }

  /// An ordinary amount adjustment cannot choose between competing ingredient options.
  var canReplaceWorkingAmounts: Bool { !alternatives.contains(where: \.hasCompetingChoices) }

  /// The observed conflicting facts to bind to an explicit replacement intention.
  var workingScaleConflictIDs: [SessionFact.ID] {
    guard case let .workingScale(factIDs, _)? = workingScaleConflict else { return [] }
    return factIDs
  }

  /// A disagreement across multiple groups or also in the amounts needs a complete version choice.
  var alternativeResolutionFrontier: SessionConflict? {
    let count = alternatives.filter(\.hasCompetingChoices).count
    guard count > 1 || (count == 1 && uncontestedAmounts == nil) else { return nil }
    return workingScaleConflict
  }

  /// Keeps one explicitly inspected version of all working amounts and choices, without rewriting progress.
  func workingScale(keeping candidate: SessionWorkingScale, from observed: SessionConflict) -> SessionWorkingScale? {
    guard alternativeResolutionFrontier == observed,
          case let .workingScale(_, versions) = observed, versions.contains(candidate) else { return nil }
    return candidate
  }

  /// Prepares complete working amounts from the immutable Execution Snapshot using an absolute scale.
  ///
  /// The scale needs an authored numeric basis. For a missing or nonnumeric yield, use a base
  /// of one to express the factor and the replacement will have no working yield.
  /// Returns nil outside an Active Session, for an invalid basis or failed arithmetic,
  /// or when competing ingredient choices require explicit resolution.
  func workingScale(replacingAmountsWith scale: RecipeScale) -> SessionWorkingScale? {
    guard lifecycle == .active else { return nil }
    let bases = snapshot.baseYield?.scalingBases ?? []
    var workingYield: RecipeYield?
    if bases.isEmpty {
      guard scale.baseYield == RationalQuantity(numerator: 1) else { return nil }
    } else {
      guard bases.contains(where: { $0.quantity == scale.baseYield }) else { return nil }
      workingYield = snapshot.baseYield
      workingYield?.quantity = QuantityExpression(kind: .exact, lowerBound: scale.workingYield)
    }

    var quantities: [SessionIngredientQuantity] = []
    let ingredients = snapshot.ingredientSections.flatMap(\.ingredients)
    for ingredient in ingredients where ingredient.value.quantity != nil {
      let scaled = snapshot.scaledIngredient(ingredient, using: scale)
      guard scaled.status != .unchangedArithmeticFailure, let quantity = scaled.ingredient.quantity else { return nil }
      quantities.append(.init(ingredientID: ingredient.id, quantity: quantity))
    }
    return workingScale(retainingChoicesWith: .init(
      workingYield: workingYield, exactScale: scale.multiplier, quantities: quantities
    ))
  }

  /// Retains agreed choices, including when only the competing amounts need resolution.
  func workingScale(retainingChoicesWith proposed: SessionWorkingScale) -> SessionWorkingScale? {
    guard canReplaceWorkingAmounts else { return nil }
    if let workingScale { return proposed.replacingAlternativeSelections(with: workingScale.alternativeSelections) }
    let selections = alternatives.map { IngredientAlternativeSelection(groupID: $0.id, optionID: $0.selectedOptionID) }
    return proposed.replacingAlternativeSelections(with: selections.isEmpty ? nil : selections)
  }

  /// Freezes an alternative change as a working-scale replacement, without changing
  /// any quantity, yield or progress. The ordinary Session command/history accepts it.
  func workingScale(
    choosing option: RecipeIngredient.ID?, in groupID: IngredientAlternative.ID
  ) -> SessionWorkingScale? {
    guard canChooseAlternative(in: groupID), let scale = uncontestedAmounts,
          let group = alternatives.first(where: { $0.id == groupID }),
          option == nil || group.options.contains(where: { $0.id == option }) else { return nil }
    if workingScale != nil && !group.hasCompetingChoices && group.selectedOptionID == option { return scale }
    var selections = scale.alternativeSelections ?? []
    if workingScale == nil {
      selections = alternatives.map { IngredientAlternativeSelection(groupID: $0.id, optionID: $0.selectedOptionID) }
    }
    selections.removeAll { $0.groupID == groupID }
    selections.append(.init(groupID: groupID, optionID: option))
    return scale.replacingAlternativeSelections(with: selections)
  }

  private var workingScaleConflict: SessionConflict? {
    conflicts.first { if case .workingScale = $0 { return true }; return false }
  }

  private var competingWorkingScales: [SessionWorkingScale] {
    guard case let .workingScale(_, values)? = workingScaleConflict else { return [] }
    return values
  }

  private var uncontestedAmounts: SessionWorkingScale? {
    if let workingScale { return workingScale }
    let candidates = competingWorkingScales.map { $0.replacingAlternativeSelections(with: nil) }
    guard let first = candidates.first, candidates.allSatisfy({ $0 == first }) else { return nil }
    return first
  }
}

extension CookingSessionProjection {
  func admitsWorkingScaleReplacement(_ scale: SessionWorkingScale, observedConflict: Bool) -> Bool {
    guard let group = alternatives.first(where: \.hasCompetingChoices) else { return true }
    guard observedConflict else { return false }
    if let frontier = alternativeResolutionFrontier { return workingScale(keeping: scale, from: frontier) != nil }
    guard let selection = scale.alternativeSelections?.first(where: { $0.groupID == group.id }) else {
      return false
    }
    return scale == workingScale(choosing: selection.optionID, in: group.id)
  }
}

public extension SessionWorkingScale {
  /// Reuses exact accepted amounts when only the choice changes, or retains choices
  /// when an explicitly prepared yield/quantity change supplies replacement amounts.
  func replacingAlternativeSelections(with selections: [IngredientAlternativeSelection]?) -> Self {
    Self(workingYield: workingYield, exactScale: exactScale, quantities: quantities, alternativeSelections: selections)
  }
}

extension ExecutionSnapshot {
  var ingredientAlternatives: [IngredientAlternativeOptions] {
    IngredientAlternativeOptions.groups(in: ingredientSections.flatMap(\.ingredients).map(\.value))
  }
}

extension IngredientAlternativeOptions {
  func applying(_ selections: [IngredientAlternativeSelection]?) -> Self {
    guard let explicit = selections?.first(where: { $0.groupID == id }) else { return self }
    return choosing(explicit.optionID)
  }

  static func accepts(_ selections: [IngredientAlternativeSelection]?, for groups: [Self]) -> Bool {
    guard let selections else { return true }
    guard Set(selections.map(\.groupID)).count == selections.count else { return false }
    return selections.allSatisfy { selection in
      guard let group = groups.first(where: { $0.id == selection.groupID }) else { return false }
      guard let id = selection.optionID else { return true }
      return group.options.contains { $0.id == id }
    }
  }
}
