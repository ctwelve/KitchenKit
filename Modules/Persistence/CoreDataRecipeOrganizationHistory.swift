// Kitchen Memory
// Copyright © 2026 the Kitchen Memory contributors.
// SPDX-License-Identifier: MIT

import CoreData
import Foundation
import KitchenEvidence
import UndoKit

extension CoreDataRecipeOrganizationRepository: RecipeOrganizationHistoryRepository {
  public func prepareHistoryMove(
    _ recipeID: Recipe.ID, to folderID: Folder.ID?, in scope: RecipeOrganizationHistoryScope
  ) throws -> RecipeOrganizationHistoryChange? {
    let context = container.newSiblingContext()
    try validateHistoryScope(scope, context: context)
    let folders = try CoreDataFolderRepository(modelContainer: container).library(
      in: scope.kitchenID, context: context)
    try requireHistoryRecipe(recipeID, scope: scope, context: context)
    try requireHistoryFolder(folderID, folders: folders)
    return try prepareHistoryMember(recipeID, to: folderID, folders: folders, context: context)
      .map { member in RecipeOrganizationHistoryChange(anchorID: member.anchorID, recipeID: recipeID,
        before: member.before, after: member.after, baseline: member.baseline, folderBaseline: member.folderBaseline) }
  }

  private func prepareHistoryMember(
    _ recipeID: Recipe.ID, to folderID: Folder.ID?, folders: FolderLibrary, context: NSManagedObjectContext
  ) throws -> RecipeOrganizationHistoryMember? {
    let before = folders.primaryFolder(for: recipeID)
    guard before != folderID else { return nil }
    let seed = RecipeOrganizationHistoryMember(anchorID: UUID(), recipeID: recipeID, before: before,
      after: folderID, baseline: Data(), folderBaseline: Data())
    return RecipeOrganizationHistoryMember(anchorID: seed.anchorID, recipeID: recipeID, before: before, after: folderID,
      baseline: try historyWitness(recipeID, folders: folders, context: context),
      folderBaseline: try historyFolderWitness(before: before, after: folderID, folders: folders))
  }

  public func prepareHistoryMove(
    _ recipeIDs: Set<Recipe.ID>, to folderID: Folder.ID?, in scope: RecipeOrganizationHistoryScope
  ) throws -> RecipeOrganizationHistoryChange? {
    let context = container.newSiblingContext()
    try validateHistoryScope(scope, context: context)
    let folders = try CoreDataFolderRepository(modelContainer: container).library(
      in: scope.kitchenID, context: context)
    try requireHistoryFolder(folderID, folders: folders)
    let members = try recipeIDs.sorted { $0.rawValue.uuidString < $1.rawValue.uuidString }.compactMap { recipeID in
      try requireHistoryRecipe(recipeID, scope: scope, context: context)
      return try prepareHistoryMember(recipeID, to: folderID, folders: folders, context: context)
    }
    guard let first = members.first else { return nil }
    return RecipeOrganizationHistoryChange(anchorID: first.anchorID, recipeID: first.recipeID,
      before: first.before, after: first.after, baseline: first.baseline, folderBaseline: first.folderBaseline,
      members: members.count == 1 ? nil : members)
  }

  public func prepareHistoryDelivery(
    _ change: RecipeOrganizationHistoryChange, memberID: UUID, token: UndoKit.HistoryToken,
    in scope: RecipeOrganizationHistoryScope
  ) throws -> RecipeOrganizationHistoryDelivery {
    if change.componentMerge != nil {
      return try prepareComponentMergeDelivery(change, memberID: memberID, token: token, scope: scope)
    }
    if change.recipeAuthority != nil {
      return try prepareAuthorityHistoryDelivery(change, memberID: memberID, token: token, scope: scope)
    }
    if change.sessionID != nil {
      return try prepareSessionHistoryDelivery(change, memberID: memberID, token: token, scope: scope)
    }
    if change.tagChange != nil {
      return try prepareTagHistoryDelivery(change, memberID: memberID, token: token, scope: scope)
    }
    guard token.scope == scope.identity else { throw RecipeOrganizationHistoryError.invalidScope }
    let context = container.newSiblingContext()
    let folders = try CoreDataFolderRepository(modelContainer: container).library(
      in: scope.kitchenID, context: context)
    // Freeze even an ineligible inverse before acceptance. Its exact intent remains retryable;
    // eligibility and all effects are still checked together by acceptHistory's fresh transaction.
    let evidence = try OrganizationEvidence(folders.actions, checkpoints: folders.checkpointEvidence)
    let commands = change.changedMembers.map { member in
      FolderCommand(kitchenID: scope.kitchenID, action: OrganizationAction(
        id: derivedID(namespace: token.command, kind: "history-folder", source: member.recipeID.rawValue),
        authoredAt: Date(), observed: evidence.heads,
        payload: .assign(recipeID: member.recipeID, folderID: member.after)))
    }
    let command = RecipeOrganizationCommand(id: token.command, kitchenID: scope.kitchenID, authoredAt: Date(),
      folders: commands, tags: [])
    return RecipeOrganizationHistoryDelivery(scope: scope, token: OrganizationHistoryToken(token), memberID: memberID,
      change: change, command: command, beforeWitness: try historyWitness(change, folders: folders, context: context))
  }

  public func acceptHistory(_ delivery: RecipeOrganizationHistoryDelivery) throws -> RecipeOrganizationHistoryReceipt {
    try acceptHistory(delivery, save: nil)
  }

  public func acceptHistory(_ delivery: RecipeOrganizationHistoryDelivery, save: RecipeSaveCommand?)
    throws -> RecipeOrganizationHistoryReceipt {
    try commitHistory(delivery, recovery: false, save: save)
  }

  public func recoverHistory(_ delivery: RecipeOrganizationHistoryDelivery) throws -> RecipeOrganizationHistoryReceipt {
    try commitHistory(delivery, recovery: true, save: nil)
  }

  public func acceptPhotoHistory(_ delivery: RecipeOrganizationHistoryDelivery, inputs: [SessionPhotoInput])
    throws -> RecipeOrganizationHistoryReceipt {
    guard delivery.change.sessionPhoto?.batchID != nil else { throw RecipeOrganizationHistoryError.invalidEvidence }
    return try commitHistory(delivery, recovery: false, save: nil, photos: inputs)
  }

  private func commitHistory(_ delivery: RecipeOrganizationHistoryDelivery, recovery: Bool, save: RecipeSaveCommand?,
                             photos: [SessionPhotoInput] = [])
    throws -> RecipeOrganizationHistoryReceipt {
    let context = container.newSiblingContext()
    var accepted: RecipeOrganizationHistoryReceipt?
    try context.transaction {
      let receipts = try historyReceipts(in: delivery.scope.kitchenID, context: context)
        let prior = recovery
        ? try historyReceipts(in: delivery.scope.kitchenID, context: context, recovery: true) : receipts
      if let receipt = prior.first(where: { $0.delivery.token == delivery.token }) {
        guard receipt.delivery == delivery else { throw RecipeOrganizationHistoryError.invalidEvidence }
        accepted = receipt
        return
      }
      try validateSessionHistoryGeneration(delivery, receipts: receipts, context: context)
      if delivery.change.componentMerge != nil || delivery.change.recipeAuthority != nil {
        let receipt = try commitRecipeHistory(delivery, save: save, receipts: receipts, context: context)
        try appendHistoryReceipt(receipt, recovery: recovery, context: context)
        accepted = receipt
        return
      }
      if delivery.change.sessionID != nil {
        accepted = try commitSessionHistory(delivery, recovery: recovery, receipts: receipts,
                                            context: context, photos: photos)
        return
      }
      if delivery.change.tagChange != nil {
        accepted = try commitTagHistory(delivery, recovery: recovery, receipts: receipts, context: context)
        return
      }
      try validateHistoryScope(delivery.scope, context: context)
      try validateHistoryDeliveryShape(delivery)
      let folders = try CoreDataFolderRepository(modelContainer: container).library(
        in: delivery.scope.kitchenID, context: context)
      try validateHistoryMembers(delivery, folders: folders, receipts: receipts, context: context)
      guard try historyWitness(delivery.change, folders: folders, context: context) == delivery.beforeWitness,
            try foldedHistoryWitness(delivery.change, token: delivery.token, receipts: receipts)
              == delivery.beforeWitness
      else { throw RecipeOrganizationHistoryError.ineligible }
      try accept(delivery.command, firstSave: nil, context: context)
      let after = try CoreDataFolderRepository(modelContainer: container).library(
        in: delivery.scope.kitchenID, context: context)
      let receipt = RecipeOrganizationHistoryReceipt(delivery: delivery,
            afterWitness: try historyWitness(delivery.change, folders: after, context: context))
      try appendHistoryReceipt(receipt, recovery: recovery, context: context)
      accepted = receipt
    }
    guard let accepted else { throw RecipeOrganizationHistoryError.invalidEvidence }
    return accepted
  }

  private func commitRecipeHistory(
    _ delivery: RecipeOrganizationHistoryDelivery, save: RecipeSaveCommand?,
    receipts: [RecipeOrganizationHistoryReceipt], context: NSManagedObjectContext
  ) throws -> RecipeOrganizationHistoryReceipt {
    if delivery.change.componentMerge != nil {
      return try commitComponentMerge(delivery, receipts: receipts, context: context)
    }
    return try commitAuthorityHistory(delivery, save: save, receipts: receipts, context: context)
  }

  private func validateSessionHistoryGeneration(
    _ delivery: RecipeOrganizationHistoryDelivery, receipts: [RecipeOrganizationHistoryReceipt], context: NSManagedObjectContext
  ) throws {
    guard !sessionDispositionRetiredGeneration(delivery.scope, generation: delivery.token.generation,
      receipts: receipts) else { throw RecipeOrganizationHistoryError.ineligible }
    // A Session boundary retires the entire interleaved scene generation, even
    // when its next native callback happens to compensate a Folder or Tag.
    for receipt in receipts where receipt.delivery.scope == delivery.scope
      && receipt.delivery.token.generation == delivery.token.generation {
      if receipt.delivery.change.sessionID != nil {
        guard try sessionHistoryIsEligible(receipt.delivery.change, scope: delivery.scope, token: delivery.token,
          receipts: receipts, context: context) else { throw RecipeOrganizationHistoryError.ineligible }
      }
    }
  }

  private func validateHistoryMembers(
    _ delivery: RecipeOrganizationHistoryDelivery, folders: FolderLibrary,
    receipts: [RecipeOrganizationHistoryReceipt], context: NSManagedObjectContext
  ) throws {
    for member in delivery.change.changedMembers {
      try requireHistoryRecipe(member.recipeID, scope: delivery.scope, context: context)
      try requireHistoryFolder(member.before, folders: folders)
      try requireHistoryFolder(member.after, folders: folders)
      guard try historyFolderWitness(before: member.before, after: member.after, folders: folders)
              == member.folderBaseline,
            folders.primaryFolder(for: member.recipeID) == member.before,
            try historyWitness(member.recipeID, folders: folders, context: context)
              == foldedHistoryWitness(member, token: delivery.token, receipts: receipts) else {
        throw RecipeOrganizationHistoryError.ineligible
      }
    }
  }

  private func validateHistoryDeliveryShape(_ delivery: RecipeOrganizationHistoryDelivery) throws {
    guard delivery.token.scope == delivery.scope.identity,
          delivery.command.kitchenID == delivery.scope.kitchenID,
          delivery.command.id == delivery.token.command,
          delivery.command.tags.isEmpty, delivery.command.folders.count == delivery.change.changedMembers.count,
          delivery.command.folders.allSatisfy({ $0.kitchenID == delivery.scope.kitchenID }),
          Set(delivery.command.folders.compactMap { command -> Recipe.ID? in
            guard case let .assign(recipeID, _) = command.action.payload else { return nil }
            return recipeID
          }) == Set(delivery.change.changedMembers.map(\.recipeID)),
          delivery.command.folders.allSatisfy({ command in
            delivery.change.changedMembers.contains { member in
              command.action.payload == .assign(recipeID: member.recipeID, folderID: member.after)
            }
          }) else {
      throw RecipeOrganizationHistoryError.invalidScope
    }
  }

  public func historyReceipt(for token: UndoKit.HistoryToken, in scope: RecipeOrganizationHistoryScope)
    throws -> RecipeOrganizationHistoryReceipt? {
    guard token.scope == scope.identity else { throw RecipeOrganizationHistoryError.invalidScope }
    return try historyReceipts(in: scope.kitchenID, context: container.newSiblingContext())
      .first { $0.delivery.scope == scope && $0.delivery.token == OrganizationHistoryToken(token) }
  }

  public func historyIsEligible(in scope: RecipeOrganizationHistoryScope, generation: UUID) throws -> Bool {
    let context = container.newSiblingContext()
    try validateHistoryScope(scope, context: context)
    let folders = try CoreDataFolderRepository(modelContainer: container).library(
      in: scope.kitchenID, context: context)
    let receipts = try historyReceipts(in: scope.kitchenID, context: context)
    guard !sessionDispositionRetiredGeneration(scope, generation: generation, receipts: receipts) else {
      return false
    }
    let owned = receipts.filter { $0.delivery.scope == scope && $0.delivery.token.generation == generation }
      .sorted { $0.delivery.token.sequence < $1.delivery.token.sequence }
    var seen: Set<UUID> = []
    for receipt in owned {
      let change = receipt.delivery.change
      if let eligible = try validRecipeHistoryAnchor(change, seen: &seen, receipt: receipt,
                                                     receipts: receipts, context: context) {
        guard eligible else { return false }
        continue
      }
      if change.sessionID != nil {
        guard try sessionHistoryIsEligible(change, scope: scope, token: receipt.delivery.token,
          receipts: receipts, context: context) else { return false }
        continue
      }
      if let tagChange = change.tagChange {
        guard try tagHistoryIsEligible(tagChange, scope: scope, token: receipt.delivery.token,
          receipts: receipts, context: context, allowHidden: true) else { return false }
        continue
      }
      for member in change.changedMembers where seen.insert(member.anchorID).inserted {
        guard try validHistoryMember(member, folders: folders,
          receipt: receipt, receipts: receipts, context: context) else { return false }
      }
    }
    return true
  }

  private func validHistoryMember(
    _ member: RecipeOrganizationHistoryMember, folders: FolderLibrary, receipt: RecipeOrganizationHistoryReceipt,
    receipts: [RecipeOrganizationHistoryReceipt], context: NSManagedObjectContext
  ) throws -> Bool {
    let recipe: Void? = try? requireHistoryRecipe(member.recipeID, scope: receipt.delivery.scope,
      context: context, allowHidden: true)
    guard recipe != nil, (try? requireHistoryFolder(member.before, folders: folders)) != nil,
        (try? requireHistoryFolder(member.after, folders: folders)) != nil else { return false }
    return try historyFolderWitness(before: member.before, after: member.after, folders: folders)
      == member.folderBaseline && historyWitness(member.recipeID, folders: folders, context: context)
      == foldedHistoryWitness(member, token: receipt.delivery.token, receipts: receipts)
  }

  private func foldedHistoryWitness(_ change: RecipeOrganizationHistoryChange, token: OrganizationHistoryToken,
                                    receipts: [RecipeOrganizationHistoryReceipt]) throws -> Data {
    guard change.members != nil else {
      return try foldedHistoryWitness(change.changedMembers[0], token: token, receipts: receipts)
    }
    let entries = try change.changedMembers.map { member in
      try OrganizationBatchWitnessEntry(recipeID: member.recipeID,
        witness: foldedHistoryWitness(member, token: token, receipts: receipts))
    }
    return try OrganizationCoding.encode(OrganizationBatchWitness(entries: entries))
  }

  private func foldedHistoryWitness(_ member: RecipeOrganizationHistoryMember, token: OrganizationHistoryToken,
                                    receipts: [RecipeOrganizationHistoryReceipt]) throws -> Data {
    var witness = member.baseline
    let owned = receipts.filter {
      $0.delivery.token.scope == token.scope && $0.delivery.token.generation == token.generation
    }
      .sorted { $0.delivery.token.sequence < $1.delivery.token.sequence }
    for receipt in owned {
      if let advance = receipt.recipeDispositionWitness, advance.recipeID == member.recipeID {
        var value = try JSONDecoder().decode(OrganizationHistoryWitness.self, from: witness)
        if value.deletions == advance.before.deletions, value.restorations == advance.before.restorations {
          value.deletions = advance.after.deletions
          value.restorations = advance.after.restorations
          witness = try OrganizationCoding.encode(value)
        }
      }
      guard receipt.delivery.change.tagChange == nil,
        receipt.delivery.change.changedMembers.contains(where: { $0.recipeID == member.recipeID }),
        let before = batchMemberWitness(receipt.delivery.beforeWitness, recipeID: member.recipeID,
          single: receipt.delivery.change.members == nil),
        let after = batchMemberWitness(receipt.afterWitness, recipeID: member.recipeID,
          single: receipt.delivery.change.members == nil) else { continue }
      if before == witness { witness = after }
    }
    return witness
  }

  private func historyWitness(_ change: RecipeOrganizationHistoryChange, folders: FolderLibrary,
                              context: NSManagedObjectContext) throws -> Data {
    if change.members == nil {
      return try historyWitness(change.recipeID, folders: folders, context: context)
    }
    let entries = try change.changedMembers.map { member in
      OrganizationBatchWitnessEntry(recipeID: member.recipeID,
        witness: try historyWitness(member.recipeID, folders: folders, context: context))
    }
    return try OrganizationCoding.encode(OrganizationBatchWitness(entries: entries))
  }

  private func batchMemberWitness(_ data: Data, recipeID: Recipe.ID, single: Bool) -> Data? {
    if single { return data }
    return (try? JSONDecoder().decode(OrganizationBatchWitness.self, from: data))?.entries
      .first(where: { $0.recipeID == recipeID })?.witness
  }

  private func historyWitness(_ recipeID: Recipe.ID, folders: FolderLibrary, context: NSManagedObjectContext) throws -> Data {
    let evidence = try OrganizationEvidence(folders.actions, checkpoints: folders.checkpointEvidence)
    let register = "membership:\(recipeID.rawValue.uuidString)"
    let assignments = evidence.receipts.filter { $0.register == register }
    let recipe = recipeID.rawValue
    let deletions = try context.fetch(RecipeDeletionRecord.request(
      predicate: NSPredicate(format: "recipeID == %@", recipe as NSUUID)
    ))
    let restorations = try context.fetch(RecipeDeletionResolutionRecord.request(
      predicate: NSPredicate(format: "recipeID == %@", recipe as NSUUID)
    ))
    return try OrganizationCoding.encode(OrganizationHistoryWitness(
      organization: assignments,
      deletions: RecipeHistoryAuthoritySnapshot.sorted(Set(deletions.map(\.id))),
      restorations: RecipeHistoryAuthoritySnapshot.sorted(Set(restorations.map(\.id)))))
  }

  private func historyFolderWitness(before: Folder.ID?, after: Folder.ID?, folders: FolderLibrary) throws -> Data {
    let folderIDs = Set([before, after].compactMap { $0 })
    let actions = folders.actions.filter { action in
      switch action.payload {
      case .assign: return false
      case let .delete(ids): return !folderIDs.isDisjoint(with: ids)
      case let .merge(ids, survivorID, _): return folderIDs.contains(survivorID) || !folderIDs.isDisjoint(with: ids)
      default: return action.payload.folderID.map(folderIDs.contains) ?? false
      }
    }
    let evidence = try OrganizationEvidence(folders.actions, checkpoints: folders.checkpointEvidence)
    let identities = Set(actions.map(\.id))
    let registers = Set(folderIDs.map { "name:\($0.rawValue.uuidString)" })
    return try OrganizationCoding.encode(evidence.receipts.filter {
      identities.contains($0.id) || $0.register.map(registers.contains) == true
    })
  }

  private func requireHistoryFolder(_ folderID: Folder.ID?, folders: FolderLibrary) throws {
    if let folderID, folders.canonicalFolderID(for: folderID) != folderID {
      throw RecipeOrganizationHistoryError.ineligible
    }
  }
}

private struct OrganizationHistoryWitness: Codable {
  let organization: [OrganizationReceipt]
  var deletions: [UUID]
  var restorations: [UUID]
}

private struct OrganizationBatchWitness: Codable {
  let entries: [OrganizationBatchWitnessEntry]
}

private struct OrganizationBatchWitnessEntry: Codable {
  let recipeID: Recipe.ID
  let witness: Data
}
