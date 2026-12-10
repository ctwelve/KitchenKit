// Kitchen Memory
// Copyright © 2026 the Kitchen Memory contributors.
// SPDX-License-Identifier: MIT

import CoreData
import Foundation
import UndoKit

extension CoreDataRecipeOrganizationRepository {
  public func prepareHistorySave(_ command: RecipeSaveCommand, in scope: RecipeOrganizationHistoryScope)
    throws -> RecipeOrganizationHistoryChange {
    let context = container.newSiblingContext()
    let snapshot = try authorityHistorySnapshot(command.recipe.id, scope: scope, context: context)
    guard command.recipe.kitchenID == scope.kitchenID, snapshot.isVisible,
          !snapshot.witness.heads.isEmpty,
          command.parentRevisionIDs == [snapshot.witness.revisionID],
          Set(command.selection.observedSelectionIDs) == Set(snapshot.witness.heads) else {
      throw RecipeOrganizationHistoryError.ineligible
    }
    return RecipeOrganizationHistoryChange(recipeAuthority: try RecipeAuthorityHistoryChange(
      anchorID: command.id.rawValue, recipeID: command.recipe.id, action: .save, baseline: snapshot.data,
      step: .save(command.id, digest: historySaveDigest(command), source: snapshot.witness.revisionID,
                  target: command.revision.id)))
  }

  public func prepareHistoryDelete(_ command: RecipeDeleteCommand, in scope: RecipeOrganizationHistoryScope)
    throws -> RecipeOrganizationHistoryChange? {
    let context = container.newSiblingContext()
    let snapshot = try authorityHistorySnapshot(command.recipeID, scope: scope, context: context)
    guard command.kitchenID == scope.kitchenID else { throw RecipeOrganizationHistoryError.invalidScope }
    let identifier = command.id
    let existing = try context.fetch(RecipeDeletionRecord.request(
      predicate: NSPredicate(format: "id == %@", identifier as NSUUID)))
    guard existing.allSatisfy({ $0.recipeID == command.recipeID.rawValue && $0.kitchenID == command.kitchenID.rawValue
      && $0.deletedAt == command.deletedAt }) else { throw RecipeDispositionError.identityCollision }
    guard snapshot.isVisible, existing.isEmpty else { return nil }
    return RecipeOrganizationHistoryChange(recipeAuthority: try RecipeAuthorityHistoryChange(
      anchorID: UUID(), recipeID: command.recipeID, action: .delete, baseline: snapshot.data, step: .delete(command)))
  }

  public func prepareHistoryRestore(_ command: RecipeRestoreCommand, in scope: RecipeOrganizationHistoryScope)
    throws -> RecipeOrganizationHistoryChange? {
    let context = container.newSiblingContext()
    let snapshot = try authorityHistorySnapshot(command.recipeID, scope: scope, context: context)
    guard command.kitchenID == scope.kitchenID else { throw RecipeOrganizationHistoryError.invalidScope }
    try validateRestorationIdentity(command, disposition: snapshot.witness.disposition, context: context)
    guard !Set(command.observedDeletionIDs).isDisjoint(with: snapshot.witness.disposition.active) else { return nil }
    return RecipeOrganizationHistoryChange(recipeAuthority: try RecipeAuthorityHistoryChange(
      anchorID: UUID(), recipeID: command.recipeID, action: .restore, baseline: snapshot.data, step: .restore(command)))
  }

  private func validateRestorationIdentity(_ command: RecipeRestoreCommand, disposition: RecipeHistoryDisposition,
                                           context: NSManagedObjectContext) throws {
    let observed = Set(command.observedDeletionIDs)
    let IDs = Set(command.restorations.map(\.id))
    guard !observed.isEmpty, observed.count == command.restorations.count,
          IDs.count == command.restorations.count, observed.isSubset(of: Set(disposition.deletions)) else {
      throw RecipeDispositionError.invalidCommand
    }
    let existing = try context.fetch(RecipeDeletionResolutionRecord.request()).filter { IDs.contains($0.id) }
    guard existing.allSatisfy({ row in
      row.recipeID == command.recipeID.rawValue && row.kitchenID == command.kitchenID.rawValue
        && row.restoredAt == command.restoredAt
        && command.restorations.contains(RecipeRestoration(id: row.id, deletionID: row.deletionID))
    }) else { throw RecipeDispositionError.identityCollision }
  }

  public func historySaveWasAccepted(_ command: RecipeSaveCommand, in scope: RecipeOrganizationHistoryScope)
    throws -> Bool {
    let context = container.newSiblingContext()
    try validateHistoryScope(scope, context: context)
    guard command.recipe.kitchenID == scope.kitchenID else { throw RecipeOrganizationHistoryError.invalidScope }
    let matches = try historyReceipts(in: scope.kitchenID, context: context).filter {
      $0.delivery.change.recipeAuthority?.saveCommandID == command.id
    }
    guard let receipt = matches.first else { return false }
    guard matches.count == 1, receipt.delivery.scope == scope,
          let change = receipt.delivery.change.recipeAuthority, change.recipeID == command.recipe.id,
          case let .save(_, acceptedDigest, _, _) = change.step,
          try historySaveDigest(command) == acceptedDigest else { throw RecipeOrganizationHistoryError.invalidEvidence }
    return true
  }

  func prepareAuthorityHistoryDelivery(
    _ change: RecipeOrganizationHistoryChange, memberID: UUID, token: UndoKit.HistoryToken,
    scope: RecipeOrganizationHistoryScope
  ) throws -> RecipeOrganizationHistoryDelivery {
    guard let intent = change.recipeAuthority, token.scope == scope.identity else {
      throw RecipeOrganizationHistoryError.invalidScope
    }
    let context = container.newSiblingContext()
    let snapshot = try RecipeHistoryAuthoritySnapshot(recipeID: intent.recipeID, kitchenID: scope.kitchenID,
                                                       context: context)
    let receipts = try historyReceipts(in: scope.kitchenID, context: context)
    let date = Date()
    let historyToken = OrganizationHistoryToken(token)
    // Even if authority has become unavailable, freeze the meaning of the inverse
    // so acceptance can durably refuse it rather than lose the outstanding callback.
    let baseline = try foldedAuthorityHistoryWitness(intent, token: historyToken, receipts: receipts)
    let witness = try snapshot?.data ?? baseline
    let expected = try JSONDecoder().decode(RecipeHistoryAuthorityWitness.self, from: witness)
    let operation = try authorityHistoryOperation(intent, token: historyToken, witness: expected,
      receipts: receipts, stamp: AuthorityHistoryStamp(kitchenID: scope.kitchenID, date: date))
    let command = RecipeOrganizationCommand(id: token.command, kitchenID: scope.kitchenID,
      authoredAt: date, folders: [], tags: [])
    return RecipeOrganizationHistoryDelivery(scope: scope, token: historyToken, memberID: memberID,
      change: change, command: command, beforeWitness: witness, recipeAuthorityIntent: operation)
  }

  // The outer context owns the receipt and all domain rows in one transaction.
  func commitAuthorityHistory(_ delivery: RecipeOrganizationHistoryDelivery, save: RecipeSaveCommand?,
                              receipts: [RecipeOrganizationHistoryReceipt], context: NSManagedObjectContext)
    throws -> RecipeOrganizationHistoryReceipt {
    let scope = delivery.scope
    guard let change = delivery.change.recipeAuthority, delivery.token.scope == scope.identity,
          delivery.command.id == delivery.token.command, delivery.command.kitchenID == scope.kitchenID,
          delivery.command.folders.isEmpty, delivery.command.tags.isEmpty else {
      throw RecipeOrganizationHistoryError.invalidScope
    }
    try validateAuthorityCompensation(change, token: delivery.token, receipts: receipts)
    let before = try authorityHistorySnapshot(change.recipeID, scope: scope, context: context)
    let folded = try foldedAuthorityHistoryWitness(change, token: delivery.token, receipts: receipts)
    let expected = try JSONDecoder().decode(RecipeHistoryAuthorityWitness.self, from: folded)
    let frozen = try JSONDecoder().decode(RecipeHistoryAuthorityWitness.self, from: delivery.beforeWitness)
    let actual = before.witness
    if case .restore(.some) = change.step {
      // An ordinary named restoration still resolves only its own consent,
      // even when another unresolved deletion arrived after confirmation.
      guard frozen.canExtendDeletionConsent(from: expected), actual.canExtendDeletionConsent(from: frozen) else {
        throw RecipeOrganizationHistoryError.ineligible
      }
    } else if actual != expected || actual != frozen {
      throw RecipeOrganizationHistoryError.ineligible
    }
    let operation = try authorityHistoryOperation(change, token: delivery.token, witness: frozen,
      receipts: receipts, stamp: AuthorityHistoryStamp(kitchenID: scope.kitchenID, date: delivery.command.authoredAt))
    guard operation == delivery.recipeAuthorityIntent else { throw RecipeOrganizationHistoryError.invalidEvidence }
    if change.saveCommandID != nil,
       receipts.contains(where: { $0.delivery.change.recipeAuthority?.saveCommandID == change.saveCommandID }) {
      throw RecipeOrganizationHistoryError.ineligible
    }
    try applyAuthorityHistory(operation, change: change, snapshot: before, save: save, context: context)
    let after = try authorityHistorySnapshot(change.recipeID, scope: scope, context: context)
    return RecipeOrganizationHistoryReceipt(delivery: delivery, afterWitness: try after.data,
      recipeDispositionWitness: actual.disposition == after.witness.disposition ? nil
        : try RecipeDispositionHistoryAdvance(recipeID: change.recipeID, before: actual.disposition,
          after: after.witness.disposition, actualAuthorityBefore: before.data))
  }

  private func validateAuthorityCompensation(_ change: RecipeAuthorityHistoryChange, token: OrganizationHistoryToken,
                                             receipts: [RecipeOrganizationHistoryReceipt]) throws {
    guard change.isCompensation else { return }
    let anchor = ownedAuthorityReceipts(token, receipts: receipts).lazy.compactMap(\.delivery.change.recipeAuthority)
      .first { !$0.isCompensation && $0.anchorID == change.anchorID }
    guard let anchor, anchor.replay == change || anchor.inverse == change else {
      throw RecipeOrganizationHistoryError.ineligible
    }
  }

  func authorityHistoryIsEligible(_ change: RecipeAuthorityHistoryChange, scope: RecipeOrganizationHistoryScope,
                                  token: OrganizationHistoryToken, receipts: [RecipeOrganizationHistoryReceipt],
                                  context: NSManagedObjectContext) throws -> Bool {
    guard let snapshot = try RecipeHistoryAuthoritySnapshot(recipeID: change.recipeID, kitchenID: scope.kitchenID,
                                                            context: context) else { return false }
    return try snapshot.data == foldedAuthorityHistoryWitness(change, token: token, receipts: receipts)
  }

  func authorityHistorySnapshot(
    _ recipeID: Recipe.ID, scope: RecipeOrganizationHistoryScope, context: NSManagedObjectContext
  ) throws -> RecipeHistoryAuthoritySnapshot {
    try validateHistoryScope(scope, context: context)
    guard let snapshot = try RecipeHistoryAuthoritySnapshot(recipeID: recipeID, kitchenID: scope.kitchenID,
                                                            context: context) else {
      throw RecipeOrganizationHistoryError.ineligible
    }
    return snapshot
  }

  private func foldedAuthorityHistoryWitness(_ change: RecipeAuthorityHistoryChange, token: OrganizationHistoryToken,
                                             receipts: [RecipeOrganizationHistoryReceipt]) throws -> Data {
    var witness = change.baseline
    for receipt in ownedAuthorityReceipts(token, receipts: receipts) {
      if let advance = receipt.mergeWitnesses?.first(where: { $0.recipeID == change.recipeID }),
         advance.before == witness { witness = advance.after }
      guard let prior = receipt.delivery.change.recipeAuthority, prior.recipeID == change.recipeID else { continue }
      let before = receipt.recipeDispositionWitness?.actualAuthorityBefore ?? receipt.delivery.beforeWitness
      if before == witness || prior.anchorID == change.anchorID && prior.baseline == witness {
        witness = receipt.afterWitness
      }
    }
    return witness
  }

  private func authorityHistoryOperation(_ change: RecipeAuthorityHistoryChange, token: OrganizationHistoryToken,
                                         witness: RecipeHistoryAuthorityWitness,
                                         receipts: [RecipeOrganizationHistoryReceipt], stamp: AuthorityHistoryStamp)
    throws -> RecipeAuthorityHistoryIntent {
    let recipeID = change.recipeID
    let kitchenID = stamp.kitchenID
    let date = stamp.date
    switch change.step {
    case let .save(id, _, _, _): return .save(id)
    case let .select(_, target):
      return .select(RecipeSelectionCommand(id: .init(rawValue: token.command), kitchenID: kitchenID,
        recipeID: recipeID, selectedRevisionID: target, selectedAt: date, observedSelectionIDs: witness.heads))
    case let .delete(original):
      return .delete(original ?? RecipeDeleteCommand(
        id: token.command, kitchenID: kitchenID, recipeID: recipeID, deletedAt: date))
    case let .restore(original):
      if let original { return .restore(original) }
      // Only the fresh deletion produced by this group's last accepted inverse
      // belongs to it. No other active deletion becomes restoration consent.
      let deletion = ownedAuthorityReceipts(token, receipts: receipts).reversed().compactMap { receipt -> UUID? in
        guard receipt.delivery.change.recipeAuthority?.anchorID == change.anchorID,
              case let .delete(command) = receipt.delivery.recipeAuthorityIntent else { return nil }
        return command.id
      }.first
      guard let deletion else { throw RecipeOrganizationHistoryError.ineligible }
      return .restore(RecipeRestoreCommand(kitchenID: kitchenID, recipeID: recipeID,
        restorations: [RecipeRestoration(id: token.command, deletionID: deletion)], restoredAt: date))
    }
  }

  private func applyAuthorityHistory(_ operation: RecipeAuthorityHistoryIntent, change: RecipeAuthorityHistoryChange,
                                     snapshot: RecipeHistoryAuthoritySnapshot, save: RecipeSaveCommand?,
                                     context: NSManagedObjectContext) throws {
    let repository = CoreDataRecipeRepository(context: context)
    let witness = snapshot.witness
    switch operation {
    case let .save(id):
      guard let save, case let .save(_, digest, source, target) = change.step, save.id == id,
            try digest == historySaveDigest(save), snapshot.isVisible, !witness.heads.isEmpty,
            save.recipe.kitchenID == snapshot.authority.recipe.kitchenID, save.recipe.id == change.recipeID,
            witness.revisionID == source, save.revision.id == target, save.parentRevisionIDs == [source],
            Set(save.selection.observedSelectionIDs) == Set(witness.heads),
            !witness.saveIDs.contains(id.rawValue) else {
        throw RecipeOrganizationHistoryError.ineligible
      }
      try repository.accept(save)
    case let .select(command):
      guard case let .select(source, target) = change.step, snapshot.isVisible, !witness.heads.isEmpty,
            witness.revisionID == source, source != target,
            snapshot.authority.revisions.contains(where: { $0.revision.id == target }) else {
        throw RecipeOrganizationHistoryError.ineligible
      }
      try repository.acceptHistorySelection(command)
    case let .delete(command):
      guard command.recipeID == change.recipeID, command.kitchenID == snapshot.authority.recipe.kitchenID,
            snapshot.isVisible || change.action == .restore,
            !witness.disposition.deletions.contains(command.id) else { throw RecipeOrganizationHistoryError.ineligible }
      try repository.acceptDeletion(command)
    case let .restore(command):
      guard command.recipeID == change.recipeID, command.kitchenID == snapshot.authority.recipe.kitchenID,
            !Set(command.observedDeletionIDs).isDisjoint(with: witness.disposition.active) else {
        throw RecipeOrganizationHistoryError.ineligible
      }
      try repository.acceptRestoration(command)
    }
  }

  func ownedAuthorityReceipts(_ token: OrganizationHistoryToken, receipts: [RecipeOrganizationHistoryReceipt])
    -> [RecipeOrganizationHistoryReceipt] {
    receipts.filter { $0.delivery.token.scope == token.scope && $0.delivery.token.generation == token.generation }
      .sorted { $0.delivery.token.sequence < $1.delivery.token.sequence }
  }
}

private struct AuthorityHistoryStamp {
  let kitchenID: Kitchen.ID
  let date: Date
}
