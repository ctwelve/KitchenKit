// Kitchen Memory
// Copyright © 2026 the Kitchen Memory contributors.
// SPDX-License-Identifier: MIT

import CloudKit
import Darwin
import Foundation
import KitchenKit

// This probe only produces batches. It never invokes sendChanges or fetchChanges.
@MainActor final class SaveQueue: CKSyncEngineDelegate {
  static let recordType = "RestartRecipeSave"
  let local: LocalSave
  private let checkpoint: URL
  private var verified = false
  private var generation = 0
  private var interrupt = false
  private(set) var writes = 0
  private(set) var stopped = false

  init(local: LocalSave) {
    self.local = local
    checkpoint = local.directory.appending(path: "state")
  }

  func makeEngine(_ container: CKContainer) throws -> CKSyncEngine {
    let database = local.pending.database == .personal
      ? container.privateCloudDatabase : container.sharedCloudDatabase
    var saved: CKSyncEngine.State.Serialization?
    if FileManager.default.fileExists(atPath: checkpoint.path) {
      saved = try JSONDecoder().decode(CKSyncEngine.State.Serialization.self, from: Data(contentsOf: checkpoint))
    }
    var config = CKSyncEngine.Configuration(database: database, stateSerialization: saved, delegate: self)
    config.automaticallySync = false
    return CKSyncEngine(config)
  }

  func verify(_ grant: Grant?) {
    generation += 1
    verified = false
    guard let grant, grant.account == local.pending.actor,
          grant.kitchenID == local.pending.kitchen.id,
          grant.owner == local.pending.kitchen.ownerID else { return }
    switch (local.pending.database, grant.role) {
    case (.personal, .owner), (.shared, .contributor): verified = true
    default: break
    }
  }

  var change: CKSyncEngine.PendingRecordZoneChange { .saveRecord(local.recordID) }

  func reconcile(_ engine: CKSyncEngine, interruptNextWrite: Bool = false) async throws {
    try check(!stopped && verified, "Reconciliation attempted before verification")
    let existing = engine.state.pendingRecordZoneChanges
    if existing == [change] { return }
    try check(existing.isEmpty, "Unexpected pending record")
    try await enqueue(engine, interruptNextWrite: interruptNextWrite)
  }

  // Only a previously opened personal store participates in the offline trial.
  // Recording local work must not grant the delegate permission to send it.
  func stageOffline(_ engine: CKSyncEngine) async throws {
    try check(!stopped && !verified && local.pending.database == .personal &&
              engine.state.pendingRecordZoneChanges.isEmpty, "Invalid offline queue")
    try await enqueue(engine, interruptNextWrite: false)
  }

  private func enqueue(_ engine: CKSyncEngine, interruptNextWrite: Bool) async throws {
    let previous = writes
    interrupt = interruptNextWrite
    engine.state.add(pendingRecordZoneChanges: [change])
    try await waitForCheckpoint(after: previous)
    try check(engine.state.pendingRecordZoneChanges == [change], "Pending Save was not queued exactly once")
  }

  // The personal trial simulates receipt by its file relay only.
  func acknowledgeRelay(_ engine: CKSyncEngine) async throws {
    let previous = writes
    engine.state.remove(pendingRecordZoneChanges: [change])
    try await waitForCheckpoint(after: previous)
    try check(engine.state.pendingRecordZoneChanges.isEmpty, "Relay acknowledgement left pending work")
  }

  private func waitForCheckpoint(after previous: Int) async throws {
    for _ in 0..<200 {
      if stopped || writes > previous { break }
      try await Task.sleep(for: .milliseconds(25))
    }
    try check(!stopped && writes > previous, "No usable state update")
  }

  func batch(_ changes: [CKSyncEngine.PendingRecordZoneChange],
             scope: CKSyncEngine.SendChangesOptions.Scope = .all) async -> CKSyncEngine.RecordZoneChangeBatch? {
    guard !stopped, verified, changes == [change], scope.contains(change) else { return nil }
    let version = generation
    let record = CKRecord(recordType: Self.recordType, recordID: local.recordID)
    record["payload"] = local.payload as NSData
    let result = await CKSyncEngine.RecordZoneChangeBatch(pendingChanges: changes) { id in
      id == record.recordID ? record : nil
    }
    guard !stopped, verified, generation == version else { return nil }
    return result
  }

  func nextRecordZoneChangeBatch(_ context: CKSyncEngine.SendChangesContext,
                                 syncEngine: CKSyncEngine) async -> CKSyncEngine.RecordZoneChangeBatch? {
    await batch(syncEngine.state.pendingRecordZoneChanges, scope: context.options.scope)
  }

  func handleEvent(_ event: CKSyncEngine.Event, syncEngine: CKSyncEngine) async {
    guard !stopped else { return }
    switch event {
    case .stateUpdate(let update):
      do {
        let bytes = try JSONEncoder().encode(update.stateSerialization)
        if interrupt {
          // Abrupt exit during the first checkpoint, before atomic publication.
          // A later launch must ignore this deliberately torn scratch file.
          try bytes.prefix(bytes.count / 2).write(to: checkpoint.appendingPathExtension("partial"))
          Darwin._exit(75)
        }
        try bytes.write(to: checkpoint, options: .atomic)
        writes += 1
      } catch { stopped = true }
    case .accountChange, .willFetchChanges, .willSendChanges:
      stopped = true
    default: break
    }
  }
}
