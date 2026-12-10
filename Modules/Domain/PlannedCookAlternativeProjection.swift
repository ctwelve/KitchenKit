// Kitchen Memory
// Copyright © 2026 the Kitchen Memory contributors.
// SPDX-License-Identifier: MIT

import KitchenEvidence

extension PlannedCookProjection {
  struct Alternatives {
    let groups: [IngredientAlternativeOptions]
    let byRow: [RecipeIngredient.ID: IngredientAlternativeOptions]
    let choiceIDs: [IngredientAlternative.ID: [PlannedCookOperation.ID]]
  }

  private struct AlternativeChoice {
    let groupID: IngredientAlternative.ID
    let id: PlannedCookOperation.ID
    let optionID: RecipeIngredient.ID?
  }

  func projectedAlternatives(for ingredients: [RecipeIngredient]) -> Alternatives {
    let authored = IngredientAlternativeOptions.groups(in: ingredients)
    let choices = choiceEvidence.compactMap { operation -> AlternativeChoice? in
      if case let .chooseAlternative(group, option) = operation.value {
        return AlternativeChoice(groupID: group, id: operation.id, optionID: option)
      }
      return nil
    }
    let grouped = Dictionary(grouping: choices, by: \.groupID).mapValues { choices in
      let heads = Set(graph.maximalNodes(among: choices.map(\.id)))
      return choices.filter { heads.contains($0.id) }
    }
    let current = authored.map { group in
      guard let chosen = grouped[group.id], !chosen.isEmpty else { return group }
      let ids = Set(chosen.map(\.optionID))
      return group.choosing(ids.count == 1 ? ids.first.flatMap { $0 } : nil, conflicted: ids.count > 1)
    }
    return Alternatives(groups: current, byRow: Dictionary(
      uniqueKeysWithValues: current.flatMap { group in group.options.map { ($0.id, group) } }
    ), choiceIDs: grouped.mapValues { $0.map(\.id) })
  }
}
