// Kitchen Memory
// Copyright © 2026 the Kitchen Memory contributors.
// SPDX-License-Identifier: MIT

import Foundation

extension RecipeDraftHistoryChange {
  struct ClaimEdit: Codable, Sendable {
    let before: [RecipeClaim]
    let after: [RecipeClaim]

    func apply(to session: inout RecipeEditSession, forward: Bool) -> Bool {
      guard session.attributedClaims == (forward ? before : after) else { return false }
      session.attributedClaims = forward ? after : before
      return true
    }
  }
}

extension RecipeDraftHistoryCommand {
  func prepareClaim(in session: RecipeEditSession) -> RecipeDraftHistoryChange.Edit? {
    guard let retained = session.attributedClaims else { return nil }
    let expected: RecipeClaim
    let replacement: RecipeClaim?
    switch self {
    case let .removeClaim(claim):
      expected = claim
      replacement = nil
    case let .reaffirmClaim(claim, context):
      guard session.claimReviewContext == context else { return nil }
      expected = claim
      replacement = claim.reaffirmed(for: context.fingerprint)
    case let .correctClaim(claim, context, wording, basis, author):
      guard session.claimReviewContext == context, Self.nonblank(wording) != nil else { return nil }
      expected = claim
      replacement = claim.corrected(wording: wording, basis: Self.nonblank(basis),
                                    author: Self.nonblank(author), for: context.fingerprint)
    default:
      return nil
    }
    guard let index = retained.firstIndex(of: expected) else { return nil }
    var result = retained
    if let replacement { result[index] = replacement } else { result.remove(at: index) }
    guard result != retained else { return nil }
    return .claims(RecipeDraftHistoryChange.ClaimEdit(before: retained, after: result))
  }

  private static func nonblank(_ value: String?) -> String? {
    guard let value, !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
    return value
  }
}
