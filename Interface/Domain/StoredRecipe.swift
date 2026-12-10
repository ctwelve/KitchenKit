// Kitchen Memory
// Copyright © 2026 the Kitchen Memory contributors.
// SPDX-License-Identifier: MIT

import Foundation

/// A recipe together with the revision selected as its current content.
public struct StoredRecipe: Codable, Equatable, Identifiable, Sendable {
  /// Stable Recipe identity, independent of which Revision is selected.
  public var id: Recipe.ID { recipe.id }
  /// Durable Recipe identity and the selected current-revision reference.
  public let recipe: Recipe
  /// Immutable revision presented as current content for the paired Recipe.
  public let revision: RecipeRevision

  /// Pairs domain values without validation or storage; repository writes validate their identities.
  public init(recipe: Recipe, revision: RecipeRevision) {
    self.recipe = recipe
    self.revision = revision
  }
}
