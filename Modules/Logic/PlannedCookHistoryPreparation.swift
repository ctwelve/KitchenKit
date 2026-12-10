// Kitchen Memory
// Copyright © 2026 the Kitchen Memory contributors.
// SPDX-License-Identifier: MIT

import Foundation

extension PlannedCooks {
  func prepareHistory(
    _ request: PlannedCookHistoryRequest, first: PlannedCookOperation.ID, timeline: UUID
  ) throws -> (PlannedCookOperation, PlannedCookHistoryEffect)? {
    let id = request.command.planID
    let retained = try repository.operations(for: id, in: kitchenID)
    let prepared: HistoryPreparation
    switch request.command {
    case let .create(_, selection, day):
      guard retained.isEmpty else { return nil }
      prepared = HistoryPreparation(value: .create(try pin(selection), day, source: nil),
                                    edit: .create, recipeID: selection.recipeID)
    case let .planAgain(source, _):
      guard retained.isEmpty, source != id else { return nil }
      let evidence = try repository.operations(for: source, in: kitchenID)
      let (projection, plan) = try requiredPlan(id: source, operations: evidence)
      guard !plan.isDeleted, !projection.hasPending, plan.competingRequirements.isEmpty else { return nil }
      prepared = HistoryPreparation(value: .create(plan.requirements, nil, source: source),
                                    edit: .create, recipeID: projection.root.recipeID)
    case let .requirements(_, selection):
      guard let existing = try historyContext(id: id, retained: retained),
            let edit = try prepareExistingPlan(.requirements(selection), context: existing, first: first)
      else { return nil }
      prepared = edit
    case let .change(_, change):
      guard let existing = try historyContext(id: id, retained: retained),
            let edit = try prepareExistingPlan(.change(change), context: existing, first: first)
      else { return nil }
      prepared = edit
    case let .purchase(_, displayed, kind):
      guard let existing = try historyContext(id: id, retained: retained),
            let current = existing.plan.shopping.first(where: { $0.id == displayed.id }),
            current.ingredient.samePlanningRequirement(as: displayed.ingredient),
            current.requested == displayed.requested, current.outstanding == displayed.outstanding,
            current.purchasesNeedReview == displayed.purchasesNeedReview,
            let edit = try prepareExistingPlan(.change(.purchase(displayed.id, kind)), context: existing, first: first)
      else { return nil }
      prepared = edit
    case let .delete(consent):
      guard let existing = try historyContext(id: id, retained: retained),
            consent == PlannedCookDeletionConsent(plan: existing.plan),
            let edit = try prepareExistingPlan(.change(.delete), context: existing, first: first)
      else { return nil }
      prepared = edit
    }
    let stamp = PlannedCookHistoryStamp(group: request.id, timeline: timeline, forward: true)
    return (PlannedCookOperation(id: first, planID: id, recipeID: prepared.recipeID, parents: prepared.parents,
                                 value: prepared.value, history: stamp),
            PlannedCookHistoryEffect(id: request.id, planID: id, first: first, forward: true, edit: prepared.edit))
  }

  func compensatingHistory(
    _ effect: PlannedCookHistoryEffect, id: PlannedCookOperation.ID, timeline: UUID
  ) throws -> PlannedCookOperation? {
    let retained = try repository.operations(for: effect.planID, in: kitchenID)
    let (projection, plan) = try requiredPlan(id: effect.planID, operations: retained)
    guard let value = effect.compensatingValue(projection: projection, plan: plan, timeline: timeline)
    else { return nil }
    let stamp = PlannedCookHistoryStamp(group: effect.id, timeline: timeline, forward: effect.forward)
    return PlannedCookOperation(id: id, planID: effect.planID, recipeID: projection.root.recipeID,
      parents: projection.heads.sorted(by: planOperationPrecedes), value: value, history: stamp)
  }

  private struct HistoryPreparation {
    let value: PlannedCookOperation.Value
    let edit: PlannedCookHistoryEffect.Edit
    let recipeID: Recipe.ID
    var parents: [PlannedCookOperation.ID] = []
  }

  private enum ExistingPlanEdit {
    case requirements(PlannedCookSelection)
    case change(PlannedCookChange)
  }

  private func historyContext(id: PlannedCook.ID, retained: [PlannedCookOperation]) throws
    -> (projection: PlannedCookProjection, plan: PlannedCook)? {
    let existing = try requiredPlan(id: id, operations: retained)
    return existing.plan.isDeleted || existing.projection.hasPending ? nil : existing
  }

  private func prepareExistingPlan(
    _ command: ExistingPlanEdit, context: (projection: PlannedCookProjection, plan: PlannedCook),
    first: PlannedCookOperation.ID
  ) throws -> HistoryPreparation? {
    let (projection, plan) = context
    let recipeID = projection.root.recipeID
    let parents = projection.heads.sorted(by: planOperationPrecedes)
    switch command {
    case let .requirements(selection):
      guard !plan.isCanceled, selection.recipeID == recipeID,
            plan.requirements.selection != selection || !plan.competingRequirements.isEmpty else { return nil }
      let requirements = try pin(selection)
      return HistoryPreparation(value: .pin(requirements),
        edit: .requirements(before: plan.requirements, after: requirements), recipeID: recipeID, parents: parents)
    case let .change(change):
      let value = try value(for: change, plan: plan, projection: projection)
      guard let edit = historyEdit(value, plan: plan, first: first) else { return nil }
      return HistoryPreparation(value: value, edit: edit, recipeID: recipeID, parents: parents)
    }
  }

  private func historyEdit(
    _ value: PlannedCookOperation.Value, plan: PlannedCook, first: PlannedCookOperation.ID
  ) -> PlannedCookHistoryEffect.Edit? {
    switch value {
    case let .chooseAlternative(group, after):
      guard let current = plan.alternatives.first(where: { $0.id == group }) else { return nil }
      return .alternative(group, options: current.options.map(\.id), before: current.selectedOptionID, after: after)
    case let .readiness(row, after):
      let before = plan.ingredients.first(where: { $0.id == row.id })?.decision
      return before == after ? nil : .readiness(row, before: before ?? .unchecked, after: after)
    case let .purchase(_, _, purchase):
      return .purchase(first, before: nil, after: purchase)
    case let .correctPurchase(id, after):
      let before = plan.purchases.first(where: { $0.id == id })
      guard let before, !before.hasCompetingCorrections, before.current != after else { return nil }
      return .purchase(id, before: before.current, after: after)
    case let .date(after):
      return after == plan.day && !plan.hasCompetingDays ? nil : .date(before: plan.day, after: after)
    case .cancel:
      return .cancellation
    case .delete:
      return .deletion
    default:
      return nil
    }
  }
}
