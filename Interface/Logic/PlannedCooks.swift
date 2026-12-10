// Kitchen Memory
// Copyright © 2026 the Kitchen Memory contributors.
// SPDX-License-Identifier: MIT

import Foundation

/// Plan validation and recoverable evidence failures.
public enum PlannedCookError: Error, Equatable, Sendable {
  case operationIdentityCollision
  case planNotFound
  case planUnavailable
  case invalidRetainedEvidence
  case recipeNotAvailable
  case wrongRecipe
  case invalidYield
  case invalidChange
  case planDeleted
  case planCanceled
  case competingRequirements
  case startSelectionChanged
  case competingReadiness
  case purchaseNotFound
}

/// Kitchen-scoped command/read seam for manual readiness and shopping.
@MainActor
public final class PlannedCooks {
  let kitchenID: Kitchen.ID
  let recipeRepository: any RecipeRepository
  let repository: any PlannedCookRepository

  public init(kitchenID: Kitchen.ID, recipeRepository: any RecipeRepository, repository: any PlannedCookRepository) {
    self.kitchenID = kitchenID
    self.recipeRepository = recipeRepository
    self.repository = repository
  }

  /// Creates independent unchecked readiness from a specific maintained revision.
  /// Keep the same Plan and operation IDs when retrying an uncertain result.
  @discardableResult
  public func create(
    id: PlannedCook.ID, selection: PlannedCookSelection, day: PlannedCookDay? = nil,
    operationID: PlannedCookOperation.ID = .init()
  ) throws -> PlannedCook {
    let retained = try repository.operations(for: id, in: kitchenID)
    if let existing = retained.first(where: { $0.id == operationID }) {
      guard case let .create(requirements, savedDay, nil) = existing.value,
            requirements.selection == selection, savedDay == day else {
        throw PlannedCookError.operationIdentityCollision
      }
      return try requiredPlan(id: id, operations: retained).plan
    }
    guard retained.isEmpty else { throw PlannedCookError.operationIdentityCollision }
    let requirements = try pin(selection)
    return try append(.create(requirements, day, source: nil), id: id,
                      recipeID: selection.recipeID, operationID: operationID)
  }

  /// Explicitly updates the Recipe Revision and/or desired yield within the same Plan.
  @discardableResult
  public func updateRequirements(
    _ selection: PlannedCookSelection, in id: PlannedCook.ID, operationID: PlannedCookOperation.ID = .init()
  ) throws -> PlannedCook {
    let retained = try repository.operations(for: id, in: kitchenID)
    let (projection, plan) = try requiredPlan(id: id, operations: retained)
    if let existing = retained.first(where: { $0.id == operationID }) {
      guard case let .pin(requirements) = existing.value, requirements.selection == selection
      else { throw PlannedCookError.operationIdentityCollision }
      return plan
    }
    guard !plan.isDeleted else { throw PlannedCookError.planDeleted }
    guard !plan.isCanceled else { throw PlannedCookError.planCanceled }
    guard selection.recipeID == projection.root.recipeID else { throw PlannedCookError.wrongRecipe }
    let requirements = try pin(selection)
    return try append(.pin(requirements), id: id, recipeID: selection.recipeID,
                      operationID: operationID, parents: projection.heads)
  }

  /// Applies one deliberate change. Changing the same amount requires a new operation ID.
  @discardableResult
  public func change(
    _ change: PlannedCookChange, in id: PlannedCook.ID, operationID: PlannedCookOperation.ID = .init()
  ) throws -> PlannedCook {
    let retained = try repository.operations(for: id, in: kitchenID)
    let (projection, plan) = try requiredPlan(id: id, operations: retained)
    if let existing = retained.first(where: { $0.id == operationID }) {
      guard existing.change == change else { throw PlannedCookError.operationIdentityCollision }
      return plan
    }
    if plan.isDeleted && change != .restore { throw PlannedCookError.planDeleted }
    let value = try value(for: change, plan: plan, projection: projection)
    return try append(value, id: id, recipeID: projection.root.recipeID,
                      operationID: operationID, parents: projection.heads)
  }

  /// Returns a usable or explicitly classified Plan. Unknown plan identity returns nil.
  public func read(id: PlannedCook.ID) throws -> PlannedCookRead? {
    let operations = try repository.operations(for: id, in: kitchenID)
    guard !operations.isEmpty else { return nil }
    return classify(id: id, operations: operations)
  }

  /// Returns a known, reconstructable Plan, including canceled and deleted history.
  public func plan(id: PlannedCook.ID) throws -> PlannedCook? {
    switch try read(id: id) {
    case let .available(plan): plan
    case .unavailable, .recovery, nil: nil
    }
  }

  /// Returns retained classifications for planning; ordinary callers can exclude deleted plans.
  public func reads() throws -> [PlannedCookRead] {
    try repository.operations(in: kitchenID)
      .sorted { $0.key.rawValue.uuidString < $1.key.rawValue.uuidString }
      .map { classify(id: $0.key, operations: $0.value) }
  }

  /// Resolves a Session's Planning context from retained link evidence.
  /// An absent link leaves the original Plan unknown.
  public func originalPlan(for sessionID: CookingSession.ID) throws -> PlannedCookSessionContext? {
    let candidates = try repository.operations(in: kitchenID).filter { _, evidence in
      evidence.contains { operation in
        if case let .link(link) = operation.value { return link.id == sessionID }
        return false
      }
    }
    guard let (id, evidence) = candidates.first else { return nil }
    guard candidates.count == 1, case let .available(plan) = classify(id: id, operations: evidence),
          !plan.isDeleted, plan.sessionIDs.contains(sessionID) else { return .unavailable }
    return .available(id)
  }

  /// Maintained revisions available for an explicitly chosen Recipe, including retained deleted content.
  public func recipeRevisions(for id: Recipe.ID) throws -> [RecipeRevision] {
    switch try recipeRepository.recipeAuthority(id: id) {
    case let .available(authority), let .deleted(authority):
      guard authority.recipe.kitchenID == kitchenID else { throw PlannedCookError.recipeNotAvailable }
      return authority.revisions.map(\.revision)
    default: throw PlannedCookError.recipeNotAvailable
    }
  }

  /// Active outstanding contributions, grouped by their stable Plan identity.
  public func shopping() throws -> [PlannedCookShoppingGroup] {
    try reads().compactMap {
      guard case let .available(plan) = $0, !plan.shopping.isEmpty else { return nil }
      return PlannedCookShoppingGroup(
        id: plan.id, recipeTitle: plan.requirements.recipeTitle, day: plan.day, requests: plan.shopping
      )
    }
  }

  func requiredPlan(
    id: PlannedCook.ID, operations: [PlannedCookOperation]
  ) throws -> (projection: PlannedCookProjection, plan: PlannedCook) {
    guard !operations.isEmpty else { throw PlannedCookError.planNotFound }
    switch PlannedCookProjection.prepare(id: id, kitchenID: kitchenID, operations: operations) {
    case .unavailable: throw PlannedCookError.planUnavailable
    case .recovery: throw PlannedCookError.invalidRetainedEvidence
    case let .available(projection):
      return (projection, projection.project())
    }
  }

  func append(
    _ value: PlannedCookOperation.Value, id: PlannedCook.ID, recipeID: Recipe.ID,
    operationID: PlannedCookOperation.ID, parents: [PlannedCookOperation.ID] = []
  ) throws -> PlannedCook {
    let operation = PlannedCookOperation(
      id: operationID, planID: id, recipeID: recipeID, parents: parents.sorted(by: planOperationPrecedes), value: value
    )
    guard operation.isStructurallyValid else { throw PlannedCookError.invalidChange }
    try repository.append(operation, in: kitchenID)
    let retained = try repository.operations(for: id, in: kitchenID)
    return try requiredPlan(id: id, operations: retained).plan
  }

  private func classify(id: PlannedCook.ID, operations: [PlannedCookOperation]) -> PlannedCookRead {
    switch PlannedCookProjection.prepare(id: id, kitchenID: kitchenID, operations: operations) {
    case .unavailable: .unavailable(id)
    case .recovery: .recovery(id)
    case let .available(projection): .available(projection.project())
    }
  }
}
