// Kitchen Memory
// Copyright © 2026 the Kitchen Memory contributors.
// SPDX-License-Identifier: MIT

import Foundation

/// A civil calendar day, without a time, time zone or reminder.
public struct PlannedCookDay: Codable, Equatable, Sendable {
  public let year: Int
  public let month: Int
  public let day: Int

  /// Creates a Gregorian calendar day; invalid day components are rejected.
  public init?(year: Int, month: Int, day: Int) {
    self.year = year
    self.month = month
    self.day = day
    guard (1...9999).contains(year), date != nil else { return nil }
  }

  /// A noon-UTC date used only to validate the date without changing its civil day.
  var date: Date? {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = .gmt
    let components = DateComponents(year: year, month: month, day: day, hour: 12)
    guard let date = calendar.date(from: components),
          calendar.dateComponents([.year, .month, .day], from: date)
            == DateComponents(year: year, month: month, day: day) else { return nil }
    return date
  }
}

/// The chosen output, including the specific basis selected for a ranged Recipe yield.
public enum PlannedCookYield: Codable, Equatable, Sendable {
  case asWritten
  case scaled(base: RationalQuantity, desired: RationalQuantity)
}

/// Exact maintained intent pinned by a Plan, independent of the Recipe's current selection.
public struct PlannedCookSelection: Codable, Equatable, Sendable {
  public let recipeID: Recipe.ID
  public let revisionID: RecipeRevision.ID
  public let yield: PlannedCookYield

  public init(recipeID: Recipe.ID, revisionID: RecipeRevision.ID, yield: PlannedCookYield = .asWritten) {
    self.recipeID = recipeID
    self.revisionID = revisionID
    self.yield = yield
  }

  public var scale: RecipeScale? {
    guard case let .scaled(base, desired) = yield else { return nil }
    return RecipeScale(baseYield: base, workingYield: desired)
  }
}

/// A pinned, ordered set of requirements and the authored yield used to interpret it.
public struct PlannedCookRequirements: Codable, Equatable, Sendable {
  public let selection: PlannedCookSelection
  public let recipeTitle: String
  public let authoredYield: RecipeYield?
  public let ingredients: [RecipeIngredient]
}

/// A precise shopping amount, with authored unit wording retained.
public struct PlannedCookMeasure: Codable, Equatable, Sendable {
  public let quantity: RationalQuantity
  public let unit: String?

  public init(quantity: RationalQuantity, unit: String? = nil) {
    self.quantity = quantity
    self.unit = unit
  }
}

/// What the cook asked to buy, kept separately from purchases.
public enum PlannedCookRequest: Codable, Equatable, Sendable {
  case requirement
  case exact(PlannedCookMeasure)
  case wording(String)
}

/// Advisory readiness. None of these values confirms Cooking Session progress.
public enum PlannedCookDecision: Codable, Equatable, Sendable {
  case unchecked
  case haveIt
  case needToBuy(PlannedCookRequest)
  case skip
}

/// Evidence the cook accepted as a purchase, with or without an exact amount.
public enum PlannedCookPurchaseKind: Codable, Equatable, Sendable {
  case partial(PlannedCookMeasure)
  case bought
}

/// One authored choice and the exact requirement the cook saw when making it.
public struct PlannedCookChoice: Equatable, Identifiable, Sendable {
  public let id: PlannedCookOperation.ID
  public let ingredient: RecipeIngredient
  public let decision: PlannedCookDecision
}

/// A requirement and its live or preserved readiness choices.
public struct PlannedCookIngredient: Equatable, Identifiable, Sendable {
  public var id: RecipeIngredient.ID { ingredient.id }
  public let ingredient: RecipeIngredient
  public let choices: [PlannedCookChoice]
  public let previousChoices: [PlannedCookChoice]
  /// Most recent differing requirements from the Plan's pinned history, even when they were unchecked.
  public let previousRequirements: [RecipeIngredient]
  public let isRemoved: Bool
  /// False for an unchosen option; its earlier decisions and purchases remain visible.
  public let participatesInRequirements: Bool

  /// Nil denotes competing choices that need explicit selection, not unchecked readiness.
  public var decision: PlannedCookDecision? {
    guard let first = choices.first?.decision else { return .unchecked }
    return choices.allSatisfy { $0.decision == first } ? first : nil
  }

  /// A difference against prior exact requirements when all such comparisons agree.
  public var requirementDifference: PlannedCookQuantityDifference? {
    guard !isRemoved else { return nil }
    let differences = previousRequirements.map { ingredient.planningDifference(from: $0) }
    guard let first = differences.first, differences.allSatisfy({ $0 == first }) else { return nil }
    return first
  }
}

/// A computable change in exact, compatible amounts.
public enum PlannedCookQuantityDifference: Equatable, Sendable {
  case increased(PlannedCookMeasure)
  case decreased(PlannedCookMeasure)
}

/// A retained purchase and its current correction state. A corrected-away purchase
/// remains part of plan history. Overlaps or conflicting corrections do not satisfy shopping.
public struct PlannedCookPurchase: Codable, Equatable, Identifiable, Sendable {
  public let id: PlannedCookOperation.ID
  public let ingredient: RecipeIngredient
  public let original: PlannedCookPurchaseKind
  public let corrections: [PlannedCookPurchaseKind?]
  public let hasOverlap: Bool

  public var hasCompetingCorrections: Bool {
    guard let first = corrections.first else { return false }
    return corrections.contains { $0 != first }
  }

  public var current: PlannedCookPurchaseKind? {
    if let first = corrections.first {
      return hasCompetingCorrections ? nil : first
    }
    return original
  }
}

/// Purchases for one ingredient that the cook must explicitly count together or correct.
public struct PlannedCookPurchaseOverlap: Equatable, Identifiable, Sendable {
  public var id: RecipeIngredient.ID { ingredient.id }
  public let ingredient: RecipeIngredient
  public let purchaseIDs: Set<PlannedCookOperation.ID>
}

/// One outstanding contribution, never merged with a request from another ingredient or Plan.
public struct PlannedCookShoppingRequest: Codable, Equatable, Identifiable, Sendable {
  public enum Amount: Codable, Equatable, Sendable {
    case ingredientRequirement
    case exact(PlannedCookMeasure)
    case wording(String)
  }

  public var id: RecipeIngredient.ID { ingredient.id }
  public let ingredient: RecipeIngredient
  public let requested: PlannedCookRequest
  public let outstanding: Amount
  public let purchasesNeedReview: Bool
}

/// Active shopping grouped by Plan, preserving all source IDs.
public struct PlannedCookShoppingGroup: Equatable, Identifiable, Sendable {
  public let id: PlannedCook.ID
  public let recipeTitle: String
  public let day: PlannedCookDay?
  public let requests: [PlannedCookShoppingRequest]
}

/// One independent, Kitchen-owned intention to cook from a pinned revision.
public struct PlannedCook: Equatable, Identifiable, Sendable {
  public typealias ID = StableIdentifier<PlannedCook>
  public let id: ID
  public let kitchenID: Kitchen.ID
  public let requirements: PlannedCookRequirements
  /// Incomparable pinned requirement sets, which require an explicit new selection.
  public let competingRequirements: [PlannedCookRequirements]
  public let day: PlannedCookDay?
  public let hasCompetingDays: Bool
  public let ingredients: [PlannedCookIngredient]
  public let alternatives: [IngredientAlternativeOptions]
  public let purchases: [PlannedCookPurchase]
  public let purchaseOverlaps: [PlannedCookPurchaseOverlap]
  public let shopping: [PlannedCookShoppingRequest]
  public let isCanceled: Bool
  public let isDeleted: Bool
  public let sessionLinks: [PlannedCookSessionLink]
  public var sessionIDs: [CookingSession.ID] { sessionLinks.map(\.id) }
  /// Some relevant operations refer to evidence that has not arrived locally yet.
  public let hasPendingEvidence: Bool

  /// Deletion does not remove an independently owned Recipe or Cooking Session.
  public var deletionNeedsConfirmation: Bool { !purchases.isEmpty || !sessionIDs.isEmpty }
}

/// The exact Preparation and ingredient choices shown before a Planned Start.
public struct PlannedCookStartSelection: Codable, Equatable, Sendable {
  public let selection: PlannedCookSelection
  public let alternatives: [IngredientAlternativeSelection]

  public init(plan: PlannedCook) {
    selection = plan.requirements.selection
    alternatives = plan.alternatives.map { .init(groupID: $0.id, optionID: $0.selectedOptionID) }
      .sorted { $0.groupID.rawValue.uuidString < $1.groupID.rawValue.uuidString }
  }
}

/// One independently owned Cooking Session started from the Plan.
public struct PlannedCookSessionLink: Codable, Equatable, Identifiable, Sendable {
  public let id: CookingSession.ID
  public let startedAt: Date
  public let componentWorkingRatios: [RecipeComponentWorkingRatio]?
  public let startSelection: PlannedCookStartSelection?

  public init(
    id: CookingSession.ID, startedAt: Date, componentWorkingRatios: [RecipeComponentWorkingRatio]? = nil,
    startSelection: PlannedCookStartSelection? = nil
  ) {
    self.id = id
    self.startedAt = startedAt
    self.componentWorkingRatios = RecipeComponentWorkingRatio.ordered(componentWorkingRatios)
    self.startSelection = startSelection
  }
}

/// Store-level classification when immutable evidence does not yet form a complete Plan.
public enum PlannedCookRead: Equatable, Sendable {
  case available(PlannedCook)
  case unavailable(PlannedCook.ID)
  case recovery(PlannedCook.ID)
}

/// Whether a Session's retained Plan link can be opened in Planning.
public enum PlannedCookSessionContext: Equatable, Sendable {
  case available(PlannedCook.ID)
  case unavailable
}
