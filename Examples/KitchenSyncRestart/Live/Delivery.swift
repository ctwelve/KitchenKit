// Kitchen Memory
// Copyright © 2026 the Kitchen Memory contributors.
// SPDX-License-Identifier: MIT

import CloudKit
import Foundation
import KitchenKit

// One operation per process. Publish a new engine token only after the
// corresponding repository delivery (or server receipt) has been verified.
@MainActor final class Delivery: CKSyncEngineDelegate {
  private let trial: LiveTrial
  private let checkpoint: URL
  private var outgoing: SaveQueue?
  private var state: CKSyncEngine.State.Serialization?
  private var received: [CKRecord] = []
  private var receipts: [CKRecord] = []
  private var failed = false

  init(_ trial: LiveTrial) {
    self.trial = trial
    checkpoint = trial.root.appending(path: "checkpoint")
  }

  private func engine() throws -> CKSyncEngine {
    var prior: CKSyncEngine.State.Serialization?
    if FileManager.default.fileExists(atPath: checkpoint.path) {
      prior = try JSONDecoder().decode(CKSyncEngine.State.Serialization.self, from: Data(contentsOf: checkpoint))
    }
    var config = CKSyncEngine.Configuration(database: trial.db, stateSerialization: prior, delegate: self)
    config.automaticallySync = false
    config.subscriptionID = trial.subscription
    return CKSyncEngine(config)
  }

  private func publish() async throws {
    for _ in 0..<100 where state == nil && !failed {
      try await Task.sleep(for: .milliseconds(20))
    }
    try check(!failed, "Sync event failed")
    if let state {
      try JSONEncoder().encode(state).write(to: checkpoint, options: .atomic)
    }
  }

  func stage(_ replica: PersonalReplica, offline: Bool, reconnect: Bool = false) async throws {
    guard let save = replica.history.last, save.kitchen == trial.kitchen,
          save.recordID.zoneID == trial.zone else { throw Failure(reason: "Unroutable Save") }
    let pending = trial.root.appending(path: "outbox")
    if !reconnect {
      try JSONEncoder().encode(save).write(to: pending, options: .withoutOverwriting)
    }
    let bytes = try Data(contentsOf: pending)
    try check(JSONDecoder().decode(PendingSave.self, from: bytes) == save, "Outbox changed")
    let queue = SaveQueue(local: LocalSave(pending: save, payload: bytes,
      repository: replica.repository, directory: trial.root))
    let sync = try engine()
    try check(sync.state.pendingDatabaseChanges.isEmpty, "Unexpected database mutation")
    if reconnect {
      try check(sync.state.pendingRecordZoneChanges == [queue.change], "Lost pending Save")
    } else {
      try check(sync.state.pendingRecordZoneChanges.isEmpty, "Unexpected pending work")
      sync.state.add(pendingRecordZoneChanges: [queue.change])
      try await publish()
      try check(state != nil && sync.state.pendingRecordZoneChanges == [queue.change], "No pending checkpoint")
    }
    try check(await queue.batch([queue.change]) == nil, "Batch available without owner")
    if offline { return }
    try await trial.verifyOwner()
    if reconnect {
      do {
        let existing = try await trial.db.record(for: save.recordID)
        try check(existing.recordType == SaveQueue.recordType && existing.recordChangeTag != nil &&
                  existing["payload"] as? Data == bytes, "Server has different evidence")
        state = nil
        sync.state.remove(pendingRecordZoneChanges: [queue.change])
        try await publish()
        try check(state != nil && sync.state.pendingRecordZoneChanges.isEmpty, "Retry checkpoint failed")
        try FileManager.default.removeItem(at: pending)
        print("Server receipt recovered by exact read-back after interruption")
        return
      } catch let error as CKError where error.code == .unknownItem {}
    }
    queue.verify(Grant(account: trial.owner.rawValue, kitchenID: trial.kitchen.id, owner: trial.owner, role: .owner))
    outgoing = queue
    state = nil
    let start = ContinuousClock.now
    try await sync.sendChanges(.init(scope: .recordIDs([save.recordID])))
    outgoing = nil
    try await trial.verifyOwner()
    print("Server receipt count \(receipts.count) · pending \(sync.state.pendingRecordZoneChanges.count) · failed \(failed)")
    try check(!failed && receipts.count == 1 && receipts.first?.recordID == save.recordID &&
              receipts.first?.recordChangeTag != nil && sync.state.pendingRecordZoneChanges.isEmpty,
              "No exact service acknowledgement")
    let remote = try await trial.db.record(for: save.recordID)
    try check(remote.recordType == SaveQueue.recordType && remote.recordChangeTag == receipts.first?.recordChangeTag &&
              remote["payload"] as? Data == bytes, "Server read-back differs")
    try await publish()
    try check(state != nil, "Missing sent checkpoint")
    try FileManager.default.removeItem(at: pending)
    print("Server receipt and read-back verified · \(start.duration(to: .now))")
  }

  func fetch(into replica: inout PersonalReplica, count: Int) async throws {
    let sync = try engine()
    try check(sync.state.pendingDatabaseChanges.isEmpty && sync.state.pendingRecordZoneChanges.isEmpty,
              "Unexpected queued work on fetch")
    try await trial.verifyOwner()
    let start = ContinuousClock.now
    try await sync.fetchChanges(.init(scope: .zoneIDs([trial.zone])))
    try await trial.verifyOwner()
    try check(!failed, "CloudKit fetch failed")
    let before = replica.history.count
    try Self.apply(received, to: &replica, expected: count)
    try await publish()
    print("CloudKit fetch · \(received.count) records · \(count - before) new Saves · \(start.duration(to: .now))")
  }

  static func apply(_ records: [CKRecord], to replica: inout PersonalReplica, expected: Int) throws {
    // CloudKit can echo earlier local Saves and deliver them in any order.
    let commands = try records.map { record -> (Int, CKRecord) in
      guard let bytes = record["payload"] as? Data, record.recordChangeTag != nil,
            let save = try? JSONDecoder().decode(PendingSave.self, from: bytes) else {
        throw Failure(reason: "Missing service evidence")
      }
      return (Int(save.command.revision.revisionNumber), record)
    }
    for (_, record) in commands.sorted(by: { $0.0 < $1.0 }) { try replica.receive(record) }
    try replica.verify()
    try check(replica.history.count == expected, "Incomplete or unexpected delivery")
  }

  func nextRecordZoneChangeBatch(_ context: CKSyncEngine.SendChangesContext,
                                 syncEngine: CKSyncEngine) async -> CKSyncEngine.RecordZoneChangeBatch? {
    guard !failed, let outgoing else { return nil }
    do { try await trial.verifyOwner() } catch { failed = true; return nil }
    let result = await outgoing.batch(syncEngine.state.pendingRecordZoneChanges, scope: context.options.scope)
    print(result == nil ? "Batch withheld" : "Batch supplied")
    return failed ? nil : result
  }

  func nextFetchChangesOptions(_ context: CKSyncEngine.FetchChangesContext,
                               syncEngine: CKSyncEngine) async -> CKSyncEngine.FetchChangesOptions {
    .init(scope: .zoneIDs([trial.zone]))
  }

  func handleEvent(_ event: CKSyncEngine.Event, syncEngine: CKSyncEngine) async {
    switch event {
    case .stateUpdate(let update): state = update.stateSerialization
    case .accountChange(let change):
      // A new engine reports its initial sign-in. Recheck the current
      // account independently before allowing that first batch.
      if case .signIn(let current) = change.changeType {
        do {
          let container = CKContainer(identifier: LiveTrial.identifier)
          let actual = try await container.userRecordID()
          try check(actual == current, "Unexpected sign-in")
          try await trial.verifyOwner()
          print("Account sign-in reverified")
        } catch { failed = true }
      } else {
        print("Account changed")
        failed = true
      }
    case .sentDatabaseChanges(let changes):
      if !changes.savedZones.isEmpty || !changes.deletedZoneIDs.isEmpty ||
         !changes.failedZoneSaves.isEmpty || !changes.failedZoneDeletes.isEmpty {
        print("Unexpected zone mutation")
        failed = true
      }
    case .willFetchRecordZoneChanges(let start):
      if start.zoneID != trial.zone { failed = true }
    case .didFetchRecordZoneChanges(let end):
      if end.zoneID != trial.zone || end.error != nil { failed = true }
    case .sentRecordZoneChanges(let sent):
      for failure in sent.failedRecordSaves { print("Server failure code \(failure.error.code.rawValue)") }
      if !sent.deletedRecordIDs.isEmpty || !sent.failedRecordDeletes.isEmpty ||
         !sent.failedRecordSaves.isEmpty { failed = true }
      receipts += sent.savedRecords
    case .fetchedRecordZoneChanges(let fetched):
      if !fetched.deletions.isEmpty { failed = true }
      for modification in fetched.modifications {
        guard modification.record.recordID.zoneID == trial.zone else { failed = true; return }
        received.append(modification.record)
      }
    default: break
    }
    if failed { outgoing?.verify(nil) }
  }
}
