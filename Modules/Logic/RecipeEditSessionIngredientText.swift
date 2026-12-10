// Kitchen Memory
// Copyright © 2026 the Kitchen Memory contributors.
// SPDX-License-Identifier: MIT

import Foundation

/// Kit-owned representation maintenance. Live operations publish both representations together.
extension RecipeEditSession {
  /// Opens the simple editor without reinterpreting any maintained content.
  mutating func prepareIngredientText(displayWording: [RecipeIngredient.ID: String] = [:]) {
    if let ingredientText {
      if ingredientText.sections != ingredientSections {
        self.ingredientText = ingredientText.incorporating(ingredientSections, displayWording: displayWording)
      }
    } else {
      ingredientText = RecipeIngredientTextDraft(sections: ingredientSections, displayWording: displayWording)
    }
  }

  /// Commits native text input to the same local draft used by the advanced editor.
  mutating func updateIngredientText(_ text: RecipeIngredientTextDraft,
                                     components preparedComponents: [RecipeComponentLink]? = nil) {
    let sections = text.sections
    components = preparedComponents ?? componentsPositioned(in: sections)
    ingredientText = text
    ingredientSections = sections
  }

  func componentsPositioned(in sections: [IngredientSection]) -> [RecipeComponentLink] {
    let links = components
    guard !links.isEmpty else { return links }
    let previous = ingredientSections.map(\.id)
    let current = sections.map(\.id)
    guard previous != current else { return links }
    let projection = RecipeComponentSectionPositions(from: previous, to: current)
    return links.map { link in
      var updated = link
      updated.ingredientPosition = projection.projected(link.ingredientPosition)
      return updated
    }
  }

  /// Completes pending lines before a mode switch, Close, or Save.
  mutating func finishIngredientText(locale: Locale = .current) {
    guard ingredientText != nil else { return }
    prepareIngredientText()
    guard var text = ingredientText else { return }
    text.finishEditing(locale: locale)
    updateIngredientText(text)
  }
}
