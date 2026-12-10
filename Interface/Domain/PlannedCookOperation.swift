// Kitchen Memory
// Copyright © 2026 the Kitchen Memory contributors.
// SPDX-License-Identifier: MIT

import Foundation

/// Deliberate edits to a retained Plan. Create and revision/scale updates require Recipe authority.
public enum PlannedCookChange: Codable, Equatable, Sendable {
  case readiness(RecipeIngredient.ID, PlannedCookDecision)
  case chooseAlternative(IngredientAlternative.ID, RecipeIngredient.ID?)
  case purchase(RecipeIngredient.ID, PlannedCookPurchaseKind)
  case correctPurchase(PlannedCookOperation.ID, replacement: PlannedCookPurchaseKind?)
  /// Explicitly accepts the listed purchases together, or removes overlap by correcting an entry.
  case acceptOverlappingPurchases(RecipeIngredient.ID, Set<PlannedCookOperation.ID>)
  case date(PlannedCookDay?)
  case cancel
  case delete
  /// Restores only the observed deletion markers, leaving unobserved deletions effective.
  case restore
}

/// Durable domain receipt metadata, not a second copy of the local Undo timeline.
/// Only opaque identities and direction travel with Plan evidence.
struct PlannedCookHistoryStamp: Codable, Equatable, Sendable {
  let group: UUID
  let timeline: UUID
  let forward: Bool
}

/// Immutable accepted Plan evidence. The repository retains envelopes independently on sync.
public struct PlannedCookOperation: Codable, Equatable, Identifiable, Sendable {
  public typealias ID = StableIdentifier<PlannedCookOperation>
  public let id: ID
  public let planID: PlannedCook.ID
  public let recipeID: Recipe.ID
  /// Stable identities of causal heads observed by this operation, never wall-clock order.
  public let parents: [ID]
  let value: Value
  let history: PlannedCookHistoryStamp?

  init(id: ID, planID: PlannedCook.ID, recipeID: Recipe.ID, parents: [ID], value: Value,
       history: PlannedCookHistoryStamp? = nil) {
    self.id = id
    self.planID = planID
    self.recipeID = recipeID
    self.parents = parents
    self.value = value
    self.history = history
  }

  enum Value: Codable, Equatable, Sendable {
    case create(PlannedCookRequirements, PlannedCookDay?, source: PlannedCook.ID?)
    case pin(PlannedCookRequirements)
    case readiness(RecipeIngredient, PlannedCookDecision)
    case chooseAlternative(IngredientAlternative.ID, RecipeIngredient.ID?)
    case purchase(RecipeIngredient, PlannedCookRequest, PlannedCookPurchaseKind)
    case correctPurchase(ID, PlannedCookPurchaseKind?)
    case acceptOverlappingPurchases(RecipeIngredient.ID, [ID])
    case date(PlannedCookDay?)
    case cancel
    case uncancel([ID])
    case delete
    case restore([ID])
    case link(PlannedCookSessionLink)
  }

  var change: PlannedCookChange? {
    switch value {
    case let .readiness(row, choice): .readiness(row.id, choice)
    case let .chooseAlternative(group, option): .chooseAlternative(group, option)
    case let .purchase(row, _, kind): .purchase(row.id, kind)
    case let .correctPurchase(id, replacement): .correctPurchase(id, replacement: replacement)
    case let .acceptOverlappingPurchases(id, purchases): .acceptOverlappingPurchases(id, Set(purchases))
    case let .date(day): .date(day)
    case .cancel: .cancel
    case .delete: .delete
    case .restore: .restore
    case .create, .pin, .link, .uncancel: nil
    }
  }
}
