// Kitchen Memory
// Copyright © 2026 the Kitchen Memory contributors.
// SPDX-License-Identifier: MIT

import Foundation

/// One use of a particular immutable Recipe Revision inside another Recipe.
public struct RecipeComponentLink: Codable, Equatable, Identifiable, Sendable {
  public typealias ID = StableIdentifier<RecipeComponentLink>

  /// Stable authored occurrence, independent of the referenced Recipe's identity.
  public let id: ID
  public var recipeID: Recipe.ID
  public var revisionID: RecipeRevision.ID
  /// Exact, approximate, ranged, or textual requirement, retained verbatim.
  public var quantity: RecipeYield
  /// A cook's explicit choice of local multiplier when no exact comparable yield exists.
  public var chosenRatio: RationalQuantity?
  /// Positions between the parent revision's native sections, or nil to append.
  public var ingredientPosition: Int?
  public var instructionPosition: Int?

  public init(id: ID = .init(), recipeID: Recipe.ID, revisionID: RecipeRevision.ID, quantity: RecipeYield,
              chosenRatio: RationalQuantity? = nil, ingredientPosition: Int? = nil, instructionPosition: Int? = nil) {
    self.id = id
    self.recipeID = recipeID
    self.revisionID = revisionID
    self.quantity = quantity
    self.chosenRatio = chosenRatio
    self.ingredientPosition = ingredientPosition
    self.instructionPosition = instructionPosition
  }
}

public extension RecipeComponentLink {
  /// Parses one explicitly authored exact numeral or ratio, never a phrase or unit.
  static func explicitAmount(_ source: String, decimalSeparator: String) -> RationalQuantity? {
    guard let amount = AuthoredRecipeNumber.ratio(source, decimalSeparator: decimalSeparator),
          amount.numerator > 0 else { return nil }
    return amount
  }
}

/// A pre-order occurrence with its immutable source and exact effective multiplier when established.
public struct ResolvedRecipeComponent: Equatable, Sendable {
  public let path: [RecipeComponentLink.ID]
  public let link: RecipeComponentLink
  public let revision: RecipeRevision
  public let ratio: RationalQuantity?
}

public enum RecipeComponentIssue: Error, Equatable, Sendable {
  case cycle(path: [RecipeComponentLink.ID], recipes: [Recipe.ID])
  case unavailable(path: [RecipeComponentLink.ID], recipe: Recipe.ID, revision: RecipeRevision.ID)
  case invalidLink(path: [RecipeComponentLink.ID])
  case workingScaleRequired(path: [RecipeComponentLink.ID])
  case expansionLimit(path: [RecipeComponentLink.ID])
}

public struct RecipeComponentResolution: Equatable, Sendable {
  public let occurrences: [ResolvedRecipeComponent]
  public let issues: [RecipeComponentIssue]
}

/// Refusal at the native Recipe or Session authority boundary. Existing content remains readable.
public enum RecipeComponentError: Error, Equatable, Sendable {
  case invalidGraph([RecipeComponentIssue])
  case workingScalesRequired([RecipeComponentScaleRequest])
  case maintainedDependents([Recipe.ID])
  case dependencyEvidenceUnavailable
}

/// An explicit multiplier for one component occurrence in an individual cook.
public struct RecipeComponentWorkingRatio: Codable, Equatable, Sendable {
  public let path: [RecipeComponentLink.ID]
  public let multiplier: RationalQuantity

  public init(path: [RecipeComponentLink.ID], multiplier: RationalQuantity) {
    self.path = path
    self.multiplier = multiplier.normalized ?? multiplier
  }

  /// Replaces choices only at the same full occurrence path. Start admission validates the result.
  public static func merging(_ previous: [Self]?, with additions: [Self]) -> [Self] {
    let replaced = Set(additions.map(\.path))
    return (previous ?? []).filter { !replaced.contains($0.path) } + additions
  }

  static func ordered(_ values: [Self]?) -> [Self]? {
    guard let values, !values.isEmpty else { return nil }
    return values.sorted {
      $0.path.map(\.rawValue.uuidString).lexicographicallyPrecedes($1.path.map(\.rawValue.uuidString))
    }
  }
}

/// An unresolved authored requirement ready for an explicit cook-specific choice.
public struct RecipeComponentScaleRequest: Equatable, Identifiable, Sendable {
  public var id: [RecipeComponentLink.ID] { path }
  public let path: [RecipeComponentLink.ID]
  public let number: Int
  public let title: String
  public let requirement: RecipeYield
  public let authoredYield: RecipeYield?

  init(component: ResolvedRecipeComponent, number: Int) {
    self.path = component.path
    self.number = number
    title = component.revision.title
    requirement = component.link.quantity
    authoredYield = component.revision.recipeYield
  }
}
