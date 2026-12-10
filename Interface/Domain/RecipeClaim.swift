// Kitchen Memory
// Copyright © 2026 the Kitchen Memory contributors.
// SPDX-License-Identifier: MIT

import CryptoKit
import Foundation

/// Attributed wording, never verification of nutrition, allergies, or dietary suitability.
public struct RecipeClaim: Codable, Equatable, Identifiable, Sendable {
  public enum Kind: String, Codable, Sendable { case nutrition, dietary }
  public enum Attribution: Codable, Equatable, Sendable {
    /// The source that supplied the statement, not the provenance of the current Recipe.
    case supplied(RecipeSource)
    /// Explicit correction by a cook. A name is retained only when supplied.
    case cook(author: String?)
  }

  public let id: UUID
  public let kind: Kind
  /// Machine field name as received from a publisher, when supplied.
  public let sourceField: String?
  /// The authored assertion, not a computed or verified value.
  public let wording: String
  /// The supplied basis, if any. Absence never implies “per serving.”
  public let basis: String?
  public let attribution: Attribution
  public private(set) var wasReaffirmed = false
  private var applicability: Data?

  init(id: UUID, kind: Kind, sourceField: String? = nil, wording: String, basis: String?,
       attribution: Attribution, applicability: Data?) {
    self.id = id
    self.kind = kind
    self.sourceField = sourceField
    self.wording = wording
    self.basis = basis
    self.attribution = attribution
    self.applicability = applicability
  }

  /// Whether the claim needs review against the current authored context.
  public func needsReview(in context: RecipeClaimReviewContext?) -> Bool { needsReview(context?.fingerprint) }

  func needsReview(_ current: Data?) -> Bool { current == nil || applicability != current }

  func reaffirmed(for current: Data) -> Self {
    var result = self
    result.applicability = current
    result.wasReaffirmed = true
    return result
  }

  func preservingApplicability(from prior: Data?, to current: Data?) -> Self {
    guard !needsReview(prior) else { return self }
    var result = self
    result.applicability = current
    return result
  }

  func corrected(wording: String, basis: String?, author: String?, for current: Data) -> Self {
    Self(id: id, kind: kind, wording: wording, basis: basis, attribution: .cook(author: author),
      applicability: current)
  }
}

/// The exact ingredient, pinned component, and yield context shown for a deliberate claim review.
public struct RecipeClaimReviewContext: Codable, Equatable, Sendable {
  let fingerprint: Data
}

/// Authored ingredients, component pins, and yield, excluding editor-only identities and parse state.
/// Encoding whole ingredient values means new authored fields (including option
/// membership) participate without making any statement about what they imply.
enum RecipeClaimApplicability {
  static func fingerprint(
    ingredients: [IngredientSection], yield: RecipeYield?, components: [RecipeComponentLink]
  ) -> Data? {
    do {
      let encoder = JSONEncoder()
      encoder.outputFormatting = [.sortedKeys]
      let values = try encoder.encode(ingredients.flatMap(\.ingredients))
      guard let rows = try JSONSerialization.jsonObject(with: values) as? [[String: Any]] else { return nil }
      let canonical = try rows.map { row in
        let authored = row.filter { !["id", "parseState", "presentationMode"].contains($0.key) }
        return try JSONSerialization.data(withJSONObject: authored, options: [.sortedKeys])
      }.sorted { $0.lexicographicallyPrecedes($1) }
      let references = components.map(ComponentBasis.init(link:))
      let basis = Basis(ingredients: canonical, yield: yield, components: references.isEmpty ? nil : references)
      return Data(SHA256.hash(data: try encoder.encode(basis)))
    } catch { return nil }
  }

  private struct Basis: Encodable {
    let ingredients: [Data]
    let yield: RecipeYield?
    // An omitted list keeps the same review context for Recipes with no pins.
    let components: [ComponentBasis]?
  }

  private struct ComponentBasis: Encodable {
    let recipeID: Recipe.ID
    let revisionID: RecipeRevision.ID
    let quantity: RecipeYield
    let chosenRatio: RationalQuantity?

    init(link: RecipeComponentLink) {
      recipeID = link.recipeID
      revisionID = link.revisionID
      quantity = link.quantity
      chosenRatio = link.chosenRatio
    }
  }
}

public extension RecipeRevision {
  /// Whether ingredients, pinned components, or yield differ from the last stated applicable context.
  func claimNeedsReview(_ claim: RecipeClaim) -> Bool { claim.needsReview(in: claimReviewContext) }

  /// Computes the review context once for any number of claims in this Revision.
  var claimReviewContext: RecipeClaimReviewContext? {
    RecipeClaimApplicability.fingerprint(ingredients: ingredientSections, yield: recipeYield, components: components)
      .map(RecipeClaimReviewContext.init(fingerprint:))
  }
}
