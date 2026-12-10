// Kitchen Memory
// Copyright © 2026 the Kitchen Memory contributors.
// SPDX-License-Identifier: MIT

import Foundation
import KitchenEvidence

struct PlannedCookHistoryRequest: Codable, Sendable {
  let id: UUID
  let command: PlannedCookHistoryCommand
  let action: PlannedCookHistoryAction?
}

struct PlannedCookHistoryEffect: Codable, Equatable, Sendable {
  typealias Operation = PlannedCookOperation
  typealias Value = Operation.Value
  let id: UUID
  let planID: PlannedCook.ID
  let first: Operation.ID
  let forward: Bool
  let edit: Edit

  enum Edit: Codable, Equatable, Sendable {
    case create
    case alternative(
      IngredientAlternative.ID, options: [RecipeIngredient.ID],
      before: RecipeIngredient.ID?, after: RecipeIngredient.ID?
    )
    case readiness(RecipeIngredient, before: PlannedCookDecision, after: PlannedCookDecision)
    case requirements(before: PlannedCookRequirements, after: PlannedCookRequirements)
    case purchase(Operation.ID, before: PlannedCookPurchaseKind?, after: PlannedCookPurchaseKind?)
    case date(before: PlannedCookDay?, after: PlannedCookDay?)
    case cancellation
    case deletion
  }

  var undo: Self { .init(id: id, planID: planID, first: first, forward: false, edit: edit) }
  var redo: Self { .init(id: id, planID: planID, first: first, forward: true, edit: edit) }

  func compensatingValue(
    projection: PlannedCookProjection, plan: PlannedCook, timeline: UUID
  ) -> Value? {
    let own = projection.operations.filter {
      $0.history?.group == id && $0.history?.timeline == timeline
    }
    guard !projection.hasPending, own.contains(where: { $0.id == first }),
          let latest = projection.maximal(own).only, latest.history?.forward != forward,
          isUnchanged(since: first, projection: projection, timeline: timeline) else { return nil }
    return compensation(for: plan, projection: projection, latest: latest)
  }

  private func compensation(for plan: PlannedCook, projection: PlannedCookProjection, latest: Operation) -> Value? {
    guard !plan.isDeleted || canCompensateDeletedPlan,
          !plan.isCanceled || canCompensateCanceledPlan else { return nil }
    switch edit {
    case .create:
      return createsOrDeletes(for: plan, projection: projection, latest: latest, creating: true)
    case let .alternative(group, _, before, after):
      return .chooseAlternative(group, forward ? after : before)
    case let .readiness(row, before, after):
      return .readiness(row, forward ? after : before)
    case let .requirements(before, after):
      return .pin(forward ? after : before)
    case let .purchase(id, before, after):
      return .correctPurchase(id, forward ? after : before)
    case let .date(before, after):
      return .date(forward ? after : before)
    case .cancellation:
      return compensateCancellation(for: plan, projection: projection, latest: latest)
    case .deletion:
      return createsOrDeletes(for: plan, projection: projection, latest: latest, creating: false)
    }
  }

  private var canCompensateDeletedPlan: Bool {
    switch edit {
    case .create, .deletion: true
    default: false
    }
  }

  private var canCompensateCanceledPlan: Bool {
    switch edit {
    case .alternative, .readiness, .requirements: false
    default: true
    }
  }

  private func compensateCancellation(
    for plan: PlannedCook, projection: PlannedCookProjection, latest: Operation
  ) -> Value? {
    if forward { return plan.isCanceled ? nil : .cancel }
    return projection.activeCancellationIDs == [latest.id] ? .uncancel([latest.id]) : nil
  }

  private func createsOrDeletes(
    for plan: PlannedCook, projection: PlannedCookProjection, latest: Operation, creating: Bool
  ) -> Value? {
    if forward == creating {
      return projection.activeDeletionIDs == [latest.id] ? .restore([latest.id]) : nil
    }
    return plan.isDeleted ? nil : .delete
  }

  private func isUnchanged(
    since anchor: Operation.ID, projection: PlannedCookProjection, timeline: UUID
  ) -> Bool {
    let scope = projection.operations.filter {
      $0.history?.group != id && $0.id != anchor && !projection.graph.isAncestor($0.id, of: anchor)
    }
    if edit == .create { return scope.isEmpty }
    let observed = projection.operations.filter { projection.graph.isAncestor($0.id, of: anchor) }
    let baseline = projection.historyDirections(in: timeline, evidence: observed)
    let current = projection.historyDirections(in: timeline, evidence: projection.operations)
    return scope.allSatisfy { operation in
      guard affects(operation.value) else { return true }
      guard let stamp = operation.history, stamp.timeline == timeline,
            let direction = current[stamp.group] else { return false }
      return direction == (baseline[stamp.group] ?? false)
    }
  }

  private func affects(_ value: Value) -> Bool {
    if affectsVisibility(value) { return true }
    return switch edit {
    case .create, .cancellation:
      true
    case .deletion:
      false
    case .requirements:
      affectsRequirements(value)
    case let .readiness(row, _, _):
      affectsReadiness(value, row: row)
    case let .alternative(group, options, _, _):
      affectsAlternative(value, group: group, options: options)
    case let .purchase(id, _, _):
      if case let .correctPurchase(target, _) = value { id == target } else { false }
    case .date:
      if case .date = value { true } else { false }
    }
  }

  private func affectsVisibility(_ value: Value) -> Bool {
    switch value {
    case .delete, .restore: true
    default: false
    }
  }

  private func affectsRequirements(_ value: Value) -> Bool {
    switch value {
    case .pin, .readiness, .chooseAlternative, .purchase, .correctPurchase,
         .acceptOverlappingPurchases, .link, .cancel, .uncancel: true
    default: false
    }
  }

  private func affectsReadiness(_ value: Value, row: RecipeIngredient) -> Bool {
    switch value {
    case let .readiness(other, _): row.id == other.id
    case let .chooseAlternative(group, _): row.alternative?.groupID == group
    case let .pin(requirements):
      requirements.ingredients.first(where: { $0.id == row.id })?.samePlanningRequirement(as: row) != true
    case .cancel, .uncancel: true
    default: false
    }
  }

  private func affectsAlternative(
    _ value: Value, group: IngredientAlternative.ID, options: [RecipeIngredient.ID]
  ) -> Bool {
    switch value {
    case let .chooseAlternative(other, _): group == other
    case let .readiness(row, _), let .purchase(row, _, _): options.contains(row.id)
    case .pin, .cancel, .uncancel, .correctPurchase: true
    default: false
    }
  }
}

extension Array {
  fileprivate var only: Element? { count == 1 ? first : nil }
}
