// Kitchen Memory
// Copyright © 2026 the Kitchen Memory contributors.
// SPDX-License-Identifier: MIT

import Foundation
import KitchenEvidence

struct PlannedCookProjection {
  typealias Operation = PlannedCookOperation
  let id: PlannedCook.ID
  let kitchenID: Kitchen.ID
  let operations: [Operation]
  let graph: CausalGraph<Operation.ID>
  let root: Operation
  let rootRequirements: PlannedCookRequirements
  let hasPending: Bool

  var heads: [Operation.ID] { graph.maximalNodes }

  enum Prepared {
    case available(PlannedCookProjection)
    case unavailable
    case recovery
  }

  static func prepare(
    id: PlannedCook.ID, kitchenID: Kitchen.ID, operations evidence: [Operation]
  ) -> Prepared {
    let operations: [Operation]
    switch IdentityCollection.coalesce(evidence, id: \.id, orderedBy: { planOperationPrecedes($0.id, $1.id) }) {
    case .collision: return .recovery
    case let .coalesced(value): operations = value
    }
    guard operations.allSatisfy({ $0.planID == id && $0.isStructurallyValid }),
          Set(operations.map(\.recipeID)).count <= 1
    else { return .recovery }
    let parents = Dictionary(uniqueKeysWithValues: operations.map { ($0.id, $0.parents) })
    let graph = CausalGraph(parentsByNode: parents, orderedBy: planOperationPrecedes)
    guard !graph.containsCycle else { return .recovery }
    let roots = operations.compactMap { operation -> (Operation, PlannedCookRequirements)? in
      if case let .create(requirements, _, _) = operation.value { return (operation, requirements) }
      return nil
    }
    guard roots.count <= 1 else { return .recovery }
    guard let (root, rootRequirements) = roots.first else { return .unavailable }
    let ready = operations.filter { operation in
      graph.reachableNodes(from: [operation.id]).allSatisfy { parents[$0] != nil }
    }
    guard ready.allSatisfy({ $0.id == root.id || graph.isAncestor(root.id, of: $0.id) }),
          referencesAreValid(ready, graph: graph) else { return .recovery }
    let completeParents = Dictionary(uniqueKeysWithValues: ready.map { ($0.id, $0.parents) })
    return .available(Self(
      id: id, kitchenID: kitchenID, operations: ready,
      graph: CausalGraph(parentsByNode: completeParents, orderedBy: planOperationPrecedes),
      root: root, rootRequirements: rootRequirements, hasPending: ready.count != operations.count
    ))
  }

  private static func referencesAreValid(_ evidence: [Operation], graph: CausalGraph<Operation.ID>) -> Bool {
    let byID = Dictionary(uniqueKeysWithValues: evidence.map { ($0.id, $0) })
    return evidence.allSatisfy { operation in
      func ancestor(_ id: Operation.ID) -> Operation.Value? {
        graph.isAncestor(id, of: operation.id) ? byID[id]?.value : nil
      }
      switch operation.value {
      case let .correctPurchase(id, _):
        if case .purchase? = ancestor(id) { return true }
        return false
      case let .acceptOverlappingPurchases(ingredientID, ids):
        return ids.allSatisfy { id in
          if case let .purchase(row, _, _)? = ancestor(id) { return row.id == ingredientID }
          return false
        }
      case let .uncancel(ids):
        return ids.allSatisfy { id in
          if case .cancel? = ancestor(id) { return true }
          return false
        }
      case let .restore(ids):
        return ids.allSatisfy { id in
          if case .delete? = ancestor(id) { return true }
          return false
        }
      default: return true
      }
    }
  }

  var activeDeletionIDs: [Operation.ID] {
    let restored = Set(operations.flatMap { operation -> [Operation.ID] in
      if case let .restore(ids) = operation.value { return ids }
      return []
    })
    return operations.compactMap {
      if case .delete = $0.value, !restored.contains($0.id) { return $0.id }
      return nil
    }
  }

  var activeCancellationIDs: [Operation.ID] {
    let reversed = Set(operations.flatMap { operation -> [Operation.ID] in
      if case let .uncancel(ids) = operation.value { return ids }
      return []
    })
    return operations.compactMap {
      if case .cancel = $0.value, !reversed.contains($0.id) { return $0.id }
      return nil
    }
  }

  func historyDirections(in timeline: UUID, evidence: [Operation]) -> [UUID: Bool] {
    let grouped = Dictionary(grouping: evidence.filter { $0.history?.timeline == timeline }, by: { $0.history?.group })
    var result: [UUID: Bool] = [:]
    for (group, occurrences) in grouped {
      guard let group else { continue }
      let directions = Set(maximal(occurrences).compactMap { $0.history?.forward })
      if directions.count == 1 { result[group] = directions.first }
    }
    return result
  }

  private func inactiveHistoryGroups(_ stamped: [Operation]) -> Set<UUID> {
    let grouped = Dictionary(grouping: stamped, by: { $0.history?.group })
    return Set(grouped.compactMap { group, operations in
      guard let group, maximal(operations).allSatisfy({ $0.history?.forward == false })
      else { return nil }
      return group
    })
  }

  /// The latest accepted direction of a history register leaves the preceding
  /// choices/pins intact. Its causal receipts remain available to later inverses.
  var choiceEvidence: [Operation] {
    let inactive = inactiveHistoryGroups(operations.filter { $0.history != nil })
    return operations.filter { operation in
      guard operation.id != root.id, let history = operation.history else { return true }
      return history.forward && !inactive.contains(history.group)
    }
  }

  func maximal(_ candidates: [Operation]) -> [Operation] {
    let ids = Set(graph.maximalNodes(among: candidates.map(\.id)))
    return candidates.filter { ids.contains($0.id) }
  }

  var pins: [Operation] { choiceEvidence.filter { $0.requirements != nil } }

  var sessionLinks: [PlannedCookSessionLink] {
    var seen: Set<CookingSession.ID> = []
    return operations.compactMap {
      if case let .link(link) = $0.value, seen.insert(link.id).inserted { return link }
      return nil
    }
  }

  func project() -> PlannedCook {
    let selectedPins = maximal(pins.filter { $0.id != root.id })
    var competing: [PlannedCookRequirements] = []
    for option in selectedPins.compactMap(\.requirements) where !competing.contains(option) {
      competing.append(option)
    }
    let requirements = competing.first ?? rootRequirements
    let conflicted = competing.count > 1
    let (day, hasCompetingDays) = plannedDay()
    let purchases = projectedPurchases()
    let alternatives = projectedAlternatives(for: requirements.ingredients)
    let ingredients = projectedIngredients(
      requirements: requirements, selectedPins: selectedPins.isEmpty ? [root] : selectedPins, alternatives: alternatives
    )
    let isCanceled = !activeCancellationIDs.isEmpty
    let isDeleted = !activeDeletionIDs.isEmpty
    let shopping = (isCanceled || isDeleted || conflicted) ? [] : projectedShopping(ingredients, purchases: purchases)
    return PlannedCook(
      id: id, kitchenID: kitchenID, requirements: requirements,
      competingRequirements: conflicted ? competing : [], day: day, hasCompetingDays: hasCompetingDays,
      ingredients: ingredients, alternatives: alternatives.groups, purchases: purchases.map(\.purchase),
      purchaseOverlaps: overlapGroups(purchases), shopping: shopping,
      isCanceled: isCanceled, isDeleted: isDeleted, sessionLinks: sessionLinks, hasPendingEvidence: hasPending
    )
  }

  private func plannedDay() -> (PlannedCookDay?, Bool) {
    let dates = maximal(choiceEvidence.filter {
      switch $0.value {
      case .date, .create: true
      default: false
      }
    }).map { operation -> PlannedCookDay? in
      switch operation.value {
      case let .date(day), let .create(_, day, _): day
      default: nil
      }
    }
    let first = dates.first.flatMap { $0 }
    return dates.allSatisfy { $0 == first } ? (first, false) : (nil, true)
  }

  private func projectedIngredients(
    requirements: PlannedCookRequirements, selectedPins: [Operation], alternatives: Alternatives
  ) -> [PlannedCookIngredient] {
    let choices = choiceEvidence.compactMap(\.choice)
    let choicesByIngredient = Dictionary(grouping: choices, by: \.ingredient.id)
    let previous = previousRequirements(requirements, before: selectedPins)
    let earlierRows = previous.compactMap { id, rows in rows.first.map { (id, $0) } }
    let known = Dictionary(earlierRows + choices.map { ($0.ingredient.id, $0.ingredient) } +
      operations.compactMap { operation -> (RecipeIngredient.ID, RecipeIngredient)? in
        if case let .purchase(row, _, _) = operation.value { return (row.id, row) }
        return nil
      }, uniquingKeysWith: { first, _ in first })
    let current = Set(requirements.ingredients.map(\.id))
    let history = known.values.filter { !current.contains($0.id) }
      .sorted { $0.id.rawValue.uuidString < $1.id.rawValue.uuidString }
    return (requirements.ingredients + history).map { row in
      let values = choicesByIngredient[row.id, default: []]
      let group = alternatives.byRow[row.id]
      let participates = group.map { $0.selectedOptionID == row.id } ?? true
      let observed = group.map { alternatives.choiceIDs[$0.id, default: []] } ?? []
      let live = values.filter { choice in
        participates && observed.allSatisfy { graph.isAncestor($0, of: choice.id) }
          && countsForCurrentRequirement(choice, row: row, selectedPins: selectedPins)
      }
      let removed = !current.contains(row.id)
      let liveIDs = Set(removed ? [] : graph.maximalNodes(among: live.map(\.id)))
      let historical = values.filter { choice in
        guard !liveIDs.contains(choice.id) else { return false }
        if removed || !live.contains(choice) { return true }
        if case .needToBuy(.wording) = choice.decision { return true }
        return false
      }
      let contexts = Set(graph.maximalNodes(among: historical.map(\.id)))
      return PlannedCookIngredient(
        ingredient: row, choices: live.filter { liveIDs.contains($0.id) },
        previousChoices: values.filter { contexts.contains($0.id) && !liveIDs.contains($0.id) },
        previousRequirements: previous[row.id, default: []],
        isRemoved: removed, participatesInRequirements: participates && !removed
      )
    }
  }

  private func previousRequirements(
    _ requirements: PlannedCookRequirements, before selectedPins: [Operation]
  ) -> [RecipeIngredient.ID: [RecipeIngredient]] {
    let selected = selectedPins.map(\.id)
    let ancestors = Set(graph.reachableNodes(from: selected)).subtracting(selected)
    let priorPins = pins.filter { ancestors.contains($0.id) }
    let rowsByPin = Dictionary(uniqueKeysWithValues: priorPins.compactMap { pin in
      pin.requirements.map { previous in
        (pin.id, Dictionary(uniqueKeysWithValues: previous.ingredients.map { ($0.id, $0) }))
      }
    })
    let currentRows = Dictionary(uniqueKeysWithValues: requirements.ingredients.map { ($0.id, $0) })
    let priorIDs = Set(rowsByPin.values.flatMap(\.keys))
    return priorIDs.reduce(into: [:]) { result, id in
      let differing = priorPins.filter { pin in
        let previous = rowsByPin[pin.id]?[id]
        if let current = currentRows[id] { return previous?.samePlanningRequirement(as: current) != true }
        return previous != nil
      }
      var previousRows: [RecipeIngredient] = []
      for pin in maximal(differing) {
        if let previous = rowsByPin[pin.id]?[id], !previousRows.contains(previous) {
          previousRows.append(previous)
        }
      }
      result[id] = previousRows
    }
  }

  private func countsForCurrentRequirement(
    _ choice: PlannedCookChoice, row: RecipeIngredient, selectedPins: [Operation]
  ) -> Bool {
    guard choice.ingredient.samePlanningRequirement(as: row) else { return false }
    return !pins.contains { pin in
      guard selectedPins.contains(where: {
        pin.id == $0.id || graph.isAncestor(pin.id, of: $0.id)
      }), !graph.isAncestor(pin.id, of: choice.id) else { return false }
      // A decision from an earlier occurrence must not reappear after a removal or incompatible change.
      let other = pin.requirements?.ingredients.first(where: { $0.id == row.id })
      return other?.samePlanningRequirement(as: row) != true
    }
  }
}

func planOperationPrecedes(_ lhs: PlannedCookOperation.ID, _ rhs: PlannedCookOperation.ID) -> Bool {
  lhs.rawValue.uuidString < rhs.rawValue.uuidString
}

extension PlannedCookOperation {
  var requirements: PlannedCookRequirements? {
    switch value {
    case let .create(requirements, _, _), let .pin(requirements): requirements
    default: nil
    }
  }

  var choice: PlannedCookChoice? {
    if case let .readiness(row, decision) = value {
      return PlannedCookChoice(id: id, ingredient: row, decision: decision)
    }
    return nil
  }

  var isStructurallyValid: Bool {
    guard !parents.contains(id), parents == Array(Set(parents)).sorted(by: planOperationPrecedes) else { return false }
    if let requirements {
      guard requirements.selection.recipeID == recipeID,
            Set(requirements.ingredients.map(\.id)).count == requirements.ingredients.count else { return false }
      if case .scaled = requirements.selection.yield, requirements.selection.scale == nil { return false }
    }
    switch value {
    case let .create(_, day, _): return parents.isEmpty && (day == nil || day?.date != nil)
    case let .date(day): return !parents.isEmpty && (day == nil || day?.date != nil)
    case let .readiness(_, .needToBuy(request)): return !parents.isEmpty && request.isValid
    case let .purchase(_, request, kind): return !parents.isEmpty && request.isValid && kind.isValid
    case let .correctPurchase(_, kind): return !parents.isEmpty && (kind?.isValid ?? true)
    case let .acceptOverlappingPurchases(_, ids):
      return !parents.isEmpty && ids.count > 1 && ids == Array(Set(ids)).sorted(by: planOperationPrecedes)
    case let .restore(ids), let .uncancel(ids): return !parents.isEmpty && !ids.isEmpty
    default: return !parents.isEmpty
    }
  }
}
