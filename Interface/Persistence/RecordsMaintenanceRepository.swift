// Kitchen Memory
// Copyright © 2026 the Kitchen Memory contributors.
// SPDX-License-Identifier: MIT

import Algorithms
import CoreData
import Foundation

/// One maintenance boundary for accepted Kitchen evidence and retained dependencies.
/// Each opportunity limits complete aggregate transactions, never dependency evidence.
@MainActor
public final class RecordsMaintenanceRepository {
  private let container: NSPersistentContainer
  private let kitchenID: Kitchen.ID
  private let batchSize: Int

  /// Scopes opportunistic maintenance to one Kitchen and a candidate/removal batch size of at least one.
  /// Batch count is bounded; reconstructing each complete evidence aggregate is not constant-cost.
  public init(modelContainer: NSPersistentContainer, kitchenID: Kitchen.ID, batchSize: Int = 16) {
    container = modelContainer
    self.kitchenID = kitchenID
    self.batchSize = max(1, batchSize)
  }

  /// Nil marks the end of a sweep. A continuation resumes after the last candidate,
  /// including ineligible candidates; losing it safely repeats already committed work.
  public func run(_ job: RecordsMaintenanceJob, at date: Date, after: String?) throws -> String? {
    try Task.checkCancellation()
    switch job {
    case .deletedRecipes, .recipeTombstones:
      return try maintainRecipes(at: date, after: after, expireTombstone: job == .recipeTombstones)
    case .folders:
      return try compactFolders(at: date)
    case .tags:
      return try compactTags(at: date)
    case .folderCheckpoints, .folderOrphans:
      return try OrganizationStore<FolderChange>(modelContainer: container, namespace: "folders", recipeID: {
        if case let .assign(id, _) = $0 { return id }; return nil
      }).maintainCoveredEvidence(in: kitchenID, at: date, removeOldRaw: job == .folderOrphans,
                                 after: after, limit: batchSize)
    case .tagCheckpoints, .tagOrphans:
      return try OrganizationStore<TagChange>(modelContainer: container, namespace: "tags", recipeID: {
        if case let .assign(id, _) = $0 { return id }; return nil
      }).maintainCoveredEvidence(in: kitchenID, at: date, removeOldRaw: job == .tagOrphans,
                                 after: after, limit: batchSize)
    }
  }

  /// Runs the initial bounded page and reports whether this sweep has no continuation.
  /// True means this opportunity finished its sweep, not that every candidate was eligible
  /// or every attempted aggregate succeeded. Cancellation and outer read failures propagate.
  public func run(_ job: RecordsMaintenanceJob, at date: Date) throws -> Bool {
    try run(job, at: date, after: nil) == nil
  }

  private func maintainRecipes(at date: Date, after: String?, expireTombstone: Bool) throws -> String? {
    let context = container.newSiblingContext()
    let identifier = kitchenID.rawValue
    let ids: [UUID]
    if expireTombstone {
      ids = try context.fetch(RecipePruneRecord.request(
        predicate: NSPredicate(format: "kitchenID == %@", identifier as NSUUID)
      )).map(\.recipeID)
    } else {
      ids = try context.fetch(RecipeDeletionRecord.request(
        predicate: NSPredicate(format: "kitchenID == %@", identifier as NSUUID)
      )).map(\.recipeID)
    }
    let repository = CoreDataRecipeRepository(modelContainer: container)
    return try maintainPage(ids, after: after, limit: batchSize) { id in
      try repository.maintainRecipeCandidate(.init(rawValue: id), in: kitchenID, at: date,
                                            expireTombstone: expireTombstone)
    }
  }

  private func compactFolders(at date: Date) throws -> String? {
    let before = try rawCount(namespace: "folders")
    _ = try CoreDataFolderRepository(modelContainer: container)
      .compact(in: kitchenID, at: date, maximumRemovals: batchSize)
    let after = try rawCount(namespace: "folders")
    return after > 0 && after < before ? "remaining" : nil
  }

  private func compactTags(at date: Date) throws -> String? {
    let before = try rawCount(namespace: "tags")
    _ = try CoreDataTagRepository(modelContainer: container)
      .compact(in: kitchenID, at: date, maximumRemovals: batchSize)
    let after = try rawCount(namespace: "tags")
    return after > 0 && after < before ? "remaining" : nil
  }

  private func rawCount(namespace: String) throws -> Int {
    let identifier = kitchenID.rawValue
    return try container.newSiblingContext().count(for: OrganizationActionRecord.request(
      predicate: NSPredicate(format: "kitchenID == %@ AND namespace == %@", identifier as NSUUID, namespace)
    ))
  }
}

/// Stable logical-identity continuation; concurrent arrivals behind it enter the next sweep.
func maintenancePage(_ ids: [UUID], after: String?, limit: Int) -> (ids: Set<UUID>, continuation: String?) {
  let candidates = Set(ids).filter { id in after.map { id.uuidString > $0 } ?? true }
  let page = candidates.min(count: limit, sortedBy: { $0.uuidString < $1.uuidString })
  return (Set(page), candidates.count > page.count ? page.last?.uuidString : nil)
}

/// A failed aggregate remains retained and is retried next sweep without starving later identities.
func maintainPage(_ ids: [UUID], after: String?, limit: Int,
                  operation: (UUID) throws -> Void) throws -> String? {
  let page = maintenancePage(ids, after: after, limit: limit)
  for id in page.ids.sorted(by: { $0.uuidString < $1.uuidString }) {
    try Task.checkCancellation()
    do {
      try operation(id)
    } catch is CancellationError {
      throw CancellationError()
    } catch {
      continue
    }
  }
  return page.continuation
}
