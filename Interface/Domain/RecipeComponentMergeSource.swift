// Kitchen Memory
// Copyright © 2026 the Kitchen Memory contributors.
// SPDX-License-Identifier: MIT

/// A provenance note for text copied into an immutable parent Revision.
/// This is not a component link, runtime dependency, or retention pin.
public struct RecipeComponentMergeSource: Codable, Equatable, Sendable {
  public let recipeID: Recipe.ID
  public let revisionID: RecipeRevision.ID
  public let revisionNumber: Int
  public let title: String
  public let source: RecipeSource?
  public let quantity: RecipeYield
  public let multiplier: RationalQuantity
}
