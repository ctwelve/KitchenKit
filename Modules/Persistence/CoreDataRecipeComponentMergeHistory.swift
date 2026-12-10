// Kitchen Memory
// Copyright © 2026 the Kitchen Memory contributors.
// SPDX-License-Identifier: MIT

import CoreData
import Foundation
import KitchenEvidence
import UndoKit

extension CoreDataRecipeOrganizationRepository: RecipeComponentMergeHistoryRepository {
  public func previewComponentMerge(
    _ component: Recipe.ID, in scope: RecipeOrganizationHistoryScope
  ) throws -> RecipeComponentMergePreview {
    let context = container.newSiblingContext()
    let source = try authorityHistorySnapshot(component, scope: scope, context: context)
    guard source.isVisible else { throw RecipeComponentMergeError.unavailable }
    let repository = CoreDataRecipeRepository(context: context)
    let dependentIDs = try repository.currentComponentDependents(of: component, in: scope.kitchenID)
    guard !dependentIDs.isEmpty else { throw RecipeComponentMergeError.noDependents }
    let id = UUID()
    let assembly = RecipeComponentMergeAssembly(repository: repository, kitchenID: scope.kitchenID)
    var parents: [RecipeComponentMergePlan.Parent] = []
    var previews: [RecipeComponentMergePreview.Parent] = []
    for recipeID in dependentIDs {
      let snapshot = try authorityHistorySnapshot(recipeID, scope: scope, context: context)
      let current = snapshot.authority.current
      let outputID = mergeRevisionID(planID: id, recipeID: recipeID)
      let occurrences = try assembly.occurrences(for: component, in: current)
      // Check ingredient arithmetic and copy coverage before the person confirms.
      _ = try assembly.materialize(current, component: component, revisionID: outputID)
      parents.append(.init(recipeID: recipeID, original: current.id, merged: outputID, baseline: try snapshot.data))
      previews.append(.init(id: recipeID, title: current.title, sources: assembly.sources(in: occurrences)))
    }
    return .init(id: id, title: source.authority.current.title, parents: previews,
      plan: .init(id: id, component: component, componentBaseline: try source.data, parents: parents))
  }

  func prepareComponentMergeDelivery(
    _ change: RecipeOrganizationHistoryChange, memberID: UUID, token: UndoKit.HistoryToken,
    scope: RecipeOrganizationHistoryScope
  ) throws -> RecipeOrganizationHistoryDelivery {
    guard let merge = change.componentMerge, token.scope == scope.identity else {
      throw RecipeOrganizationHistoryError.invalidScope
    }
    let historyToken = OrganizationHistoryToken(token)
    let context = container.newSiblingContext()
    let receipts = try historyReceipts(in: scope.kitchenID, context: context)
    let expected = try expectedEvidence(for: merge, token: historyToken, receipts: receipts)
    let command = RecipeOrganizationCommand(id: token.command, kitchenID: scope.kitchenID,
      authoredAt: Date(), folders: [], tags: [])
    return .init(scope: scope, token: historyToken, memberID: memberID, change: change, command: command,
      beforeWitness: try OrganizationCoding.encode(expected))
  }

  func validRecipeHistoryAnchor(
    _ change: RecipeOrganizationHistoryChange, seen: inout Set<UUID>, receipt: RecipeOrganizationHistoryReceipt,
    receipts: [RecipeOrganizationHistoryReceipt], context: NSManagedObjectContext
  ) throws -> Bool? {
    if let merge = change.componentMerge {
      guard seen.insert(merge.plan.id).inserted else { return true }
      return try componentMergeIsEligible(merge.plan, scope: receipt.delivery.scope, token: receipt.delivery.token,
        receipts: receipts, context: context)
    }
    guard let authority = change.recipeAuthority else { return nil }
    return try validAuthorityAnchor(authority, seen: &seen, receipt: receipt, receipts: receipts, context: context)
  }

  func componentMergeIsEligible(
    _ plan: RecipeComponentMergePlan, scope: RecipeOrganizationHistoryScope, token: OrganizationHistoryToken,
    receipts: [RecipeOrganizationHistoryReceipt], context: NSManagedObjectContext
  ) throws -> Bool {
    let expected = try mergeWitnesses(plan, token: token, receipts: receipts)
    let actual = try plan.affected.compactMap {
      try RecipeHistoryAuthoritySnapshot(recipeID: $0, kitchenID: scope.kitchenID, context: context)?.data
    }
    return actual == expected
  }

  func commitComponentMerge(
    _ delivery: RecipeOrganizationHistoryDelivery, receipts: [RecipeOrganizationHistoryReceipt], context: NSManagedObjectContext
  ) throws -> RecipeOrganizationHistoryReceipt {
    let scope = delivery.scope
    let token = delivery.token
    guard let change = delivery.change.componentMerge, token.scope == scope.identity,
          delivery.command.kitchenID == scope.kitchenID, delivery.command.id == token.command,
          delivery.command.folders.isEmpty, delivery.command.tags.isEmpty else {
      throw RecipeOrganizationHistoryError.invalidScope
    }
    let plan = change.plan
    let preceding = try requireMergeTransition(change, token: token, receipts: receipts)
    let before = try plan.affected.map { try authorityHistorySnapshot($0, scope: scope, context: context) }
    let data = try before.map { try $0.data }
    guard try data == expectedEvidence(for: change, token: token, receipts: receipts),
          try OrganizationCoding.encode(data) == delivery.beforeWitness else {
      throw RecipeOrganizationHistoryError.ineligible
    }
    let repository = CoreDataRecipeRepository(context: context)
    let source = before[0]
    let dependents = try repository.currentComponentDependents(of: plan.component, in: scope.kitchenID)
    if change.step == .restore {
      guard let preceding, source.witness.disposition.active == [preceding.delivery.token.command],
            dependents.isEmpty else { throw RecipeOrganizationHistoryError.ineligible }
      try repository.acceptRestoration(.init(kitchenID: scope.kitchenID, recipeID: plan.component,
        restorations: [.init(id: token.command, deletionID: preceding.delivery.token.command)],
        restoredAt: delivery.command.authoredAt))
    } else {
      guard source.isVisible, dependents == plan.parents.map(\.recipeID) else {
        throw RecipeOrganizationHistoryError.ineligible
      }
    }
    for (member, snapshot) in zip(plan.parents, before.dropFirst()) {
      try acceptMergeParent(member, change: change, snapshot: snapshot,
        delivery: delivery, repository: repository)
    }
    if change.step != .restore {
      // Fresh deletion admission verifies current parents again in this transaction.
      try repository.acceptDeletion(.init(id: token.command, kitchenID: scope.kitchenID,
        recipeID: plan.component, deletedAt: delivery.command.authoredAt))
    }
    let after = try plan.affected.map { try authorityHistorySnapshot($0, scope: scope, context: context) }
    let afterData = try after.map { try $0.data }
    let witnesses = zip(plan.affected, zip(data, afterData)).map {
      RecipeComponentMergeWitness(recipeID: $0, before: $1.0, after: $1.1)
    }
    let disposition = RecipeDispositionHistoryAdvance(recipeID: plan.component, before: source.witness.disposition,
      after: after[0].witness.disposition, actualAuthorityBefore: data[0])
    return .init(delivery: delivery, afterWitness: try OrganizationCoding.encode(afterData),
      recipeDispositionWitness: disposition, mergeWitnesses: witnesses)
  }

  private func acceptMergeParent(
    _ member: RecipeComponentMergePlan.Parent, change: RecipeComponentMergeChange,
    snapshot: RecipeHistoryAuthoritySnapshot,
    delivery: RecipeOrganizationHistoryDelivery, repository: CoreDataRecipeRepository
  ) throws {
    let restoring = change.step == .restore
    guard snapshot.isVisible, snapshot.witness.revisionID == (restoring ? member.merged : member.original) else {
      throw RecipeOrganizationHistoryError.ineligible
    }
    let date = delivery.command.authoredAt
    let token = delivery.token
    let selected = restoring ? member.original : member.merged
    let selection = RecipeSelectionCommand(id: .init(rawValue: derivedID(namespace: token.command,
      kind: "merge-selection", source: member.recipeID.rawValue)), kitchenID: delivery.scope.kitchenID,
      recipeID: member.recipeID, selectedRevisionID: selected, selectedAt: date,
      observedSelectionIDs: snapshot.witness.heads)
    if change.step == .publish {
      let assembly = RecipeComponentMergeAssembly(repository: repository, kitchenID: delivery.scope.kitchenID)
      let revision = try assembly.materialize(snapshot.authority.current, component: change.plan.component,
        revisionID: member.merged)
      var recipe = snapshot.authority.recipe
      recipe.currentRevisionID = member.merged
      try repository.accept(.init(id: .init(rawValue: derivedID(namespace: token.command,
        kind: "merge-save", source: member.recipeID.rawValue)), recipe: recipe, revision: revision,
        savedAt: date, parentRevisionIDs: [member.original], selection: selection))
    } else {
      try repository.acceptHistorySelection(selection)
    }
  }

  private func requireMergeTransition(
    _ change: RecipeComponentMergeChange, token: OrganizationHistoryToken, receipts: [RecipeOrganizationHistoryReceipt]
  ) throws -> RecipeOrganizationHistoryReceipt? {
    let plan = change.plan
    let ids = plan.parents.map(\.recipeID)
    guard !ids.isEmpty, !ids.contains(plan.component), ids == RecipeHistoryAuthoritySnapshot.sorted(
      Set(ids.map(\.rawValue))).map({ .init(rawValue: $0) }),
      plan.parents.allSatisfy({ $0.merged == mergeRevisionID(planID: plan.id, recipeID: $0.recipeID) }) else {
      throw RecipeOrganizationHistoryError.invalidEvidence
    }
    let previous = ownedAuthorityReceipts(token, receipts: receipts).filter {
      $0.delivery.change.componentMerge?.plan.id == plan.id
    }
    guard previous.allSatisfy({ $0.delivery.change.componentMerge?.plan == plan }) else {
      throw RecipeOrganizationHistoryError.invalidEvidence
    }
    let preceding = previous.last
    switch (preceding?.delivery.change.componentMerge?.step, change.step) {
    case (nil, .publish), (.restore, .reselect), (.publish, .restore), (.reselect, .restore): return preceding
    default: throw RecipeOrganizationHistoryError.ineligible
    }
  }

  private func expectedEvidence(
    for change: RecipeComponentMergeChange, token: OrganizationHistoryToken,
    receipts: [RecipeOrganizationHistoryReceipt]
  ) throws -> [Data] {
    if change.step == .publish {
      return [change.plan.componentBaseline] + change.plan.parents.map(\.baseline)
    }
    return try mergeWitnesses(change.plan, token: token, receipts: receipts)
  }

  private func mergeWitnesses(
    _ plan: RecipeComponentMergePlan, token: OrganizationHistoryToken, receipts: [RecipeOrganizationHistoryReceipt]
  ) throws -> [Data] {
    try plan.affected.map { recipeID in
      guard var witness = plan.baseline(recipeID) else { throw RecipeOrganizationHistoryError.invalidEvidence }
      for receipt in ownedAuthorityReceipts(token, receipts: receipts) {
        // Earlier selected, exact same-scene changes can be safely reversed and
        // advanced without comparing the lossy display projection.
        if let advance = receipt.mergeWitnesses?.first(where: { $0.recipeID == recipeID }),
           advance.before == witness { witness = advance.after }
        if receipt.delivery.change.recipeAuthority?.recipeID == recipeID,
           (receipt.recipeDispositionWitness?.actualAuthorityBefore ?? receipt.delivery.beforeWitness) == witness {
          witness = receipt.afterWitness
        }
      }
      return witness
    }
  }
}
