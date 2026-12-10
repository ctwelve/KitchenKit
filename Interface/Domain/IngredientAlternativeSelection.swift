// Kitchen Memory
// Copyright © 2026 the Kitchen Memory contributors.
// SPDX-License-Identifier: MIT

import Foundation

/// One explicit choice for a choose-one group. Nil means deliberately undecided.
public struct IngredientAlternativeSelection: Codable, Equatable, Sendable {
  public let groupID: IngredientAlternative.ID
  public let optionID: RecipeIngredient.ID?

  public init(groupID: IngredientAlternative.ID, optionID: RecipeIngredient.ID?) {
    self.groupID = groupID
    self.optionID = optionID
  }
}

/// Authored options and the operation-selected choice, independent of quantities and progress.
public struct IngredientAlternativeOptions: Equatable, Identifiable, Sendable {
  public let id: IngredientAlternative.ID
  public let options: [RecipeIngredient]
  public let selectedOptionID: RecipeIngredient.ID?
  public let hasCompetingChoices: Bool

  static func groups(in ingredients: [RecipeIngredient]) -> [Self] {
    let rows = ingredients.compactMap { row -> (IngredientAlternative.ID, RecipeIngredient)? in
      row.alternative.map { ($0.groupID, row) }
    }
    let grouped = Dictionary(grouping: rows, by: \.0)
    return grouped.compactMap { id, values in
      let options = values.map(\.1)
      guard options.count > 1 else { return nil }
      let defaults = options.filter { $0.alternative?.isDefault == true }
      return Self(id: id, options: options, selectedOptionID: defaults.count == 1 ? defaults.first?.id : nil,
                  hasCompetingChoices: false)
    }.sorted { $0.id.rawValue.uuidString < $1.id.rawValue.uuidString }
  }

  func choosing(_ option: RecipeIngredient.ID?, conflicted: Bool = false) -> Self {
    let validOption = option.flatMap { id in options.contains(where: { $0.id == id }) ? id : nil }
    return Self(id: id, options: options, selectedOptionID: validOption, hasCompetingChoices: conflicted)
  }
}
