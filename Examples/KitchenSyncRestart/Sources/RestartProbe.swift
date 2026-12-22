// Kitchen Memory
// Copyright © 2026 the Kitchen Memory contributors.
// SPDX-License-Identifier: MIT

import CloudKit
import Darwin
import Foundation
import KitchenKit

struct Failure: Error { let reason: String }
func check(_ condition: Bool, _ reason: String) throws {
  if !condition { throw Failure(reason: reason) }
}

@main @MainActor struct RestartProbe {
  static func main() async {
    do {
      try await run()
    } catch {
      // Keep account information, device paths and payloads out of the report.
      let reason = (error as? Failure)?.reason ?? String(describing: type(of: error))
      FileHandle.standardError.write(Data("Restart probe failed: \(reason)\n".utf8))
      exit(1)
    }
  }

  static func run() async throws {
    let args = CommandLine.arguments
    guard Bundle.main.bundleIdentifier == "net.ctwelve.dev.KitchenMemory",
          args.count == 4, let id = UUID(uuidString: args[1]),
          ["normal", "personal", "shared", "roundtrip"].contains(args[3]) else {
      throw Failure(reason: "Expected Development host, disposable UUID, phase and interruption case")
    }
    let root = FileManager.default.temporaryDirectory.appending(path: "KitchenSyncRestart-\(id.uuidString)")
    let phase = args[2]
    let roundTrip = args[3] == "roundtrip"
    try check(roundTrip || ["stage", "recover", "confirm", "clean"].contains(phase), "Unknown restart phase")
    let marker = root.appending(path: "trial")
    if phase == "stage" {
      try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
      try Data(args[3].utf8).write(to: marker, options: .withoutOverwriting)
    } else {
      try check(Data(contentsOf: marker) == Data(args[3].utf8), "Different trial")
    }
    if phase == "clean" {
      try FileManager.default.removeItem(at: root)
      return
    }

    let container = CKContainer(identifier: "iCloud.net.ctwelve.dev.KitchenMemory")
    if roundTrip {
      try await PersonalTrial(root: root, id: id).run(phase, container: container)
      return
    }
    let interrupted = Database(rawValue: args[3])
    // The non-interrupted scope must checkpoint successfully before the fault.
    let order: [Database] = interrupted == .personal ? [.shared, .personal] : [.personal, .shared]
    let queues = try order.map { db in
      let local = try LocalSave(database: db, root: root, staging: phase == "stage")
      let queue = SaveQueue(local: local)
      return (queue: queue, engine: try queue.makeEngine(container))
    }
    let ids = Set(queues.map { $0.queue.local.pending.command.id })
    try check(ids.count == 2, "Save collision")
    for (index, pair) in queues.enumerated() {
      try await exercise(pair.queue, engine: pair.engine, other: queues[1 - index].queue,
                         phase: phase, interrupted: interrupted)
    }
    try check(queues.allSatisfy { !$0.queue.stopped }, "Unexpected account, sync or checkpoint event")
    if phase != "stage" {
      print("Withheld unverified, reader and misrouted batches · rejected altered Save · exact retry passed")
    }
  }

  static func exercise(_ queue: SaveQueue, engine: CKSyncEngine, other: SaveQueue,
                       phase: String, interrupted: Database?) async throws {
    let database = queue.local.pending.database
    let missing = phase == "recover" && interrupted == database
    let native = engine.state.pendingRecordZoneChanges
    let expected = phase == "stage" || missing ? [] : [queue.change]
    try check(native == expected, "Unexpected \(database.rawValue) native checkpoint before replay")
    if missing {
      let partial = queue.local.directory.appending(path: "state.partial")
      try check(!Data(contentsOf: partial).isEmpty, "Interruption was not observed")
    }

    let allowed = Grant(account: "Cook", kitchenID: KitchenBootstrapService.personalKitchenID,
                        owner: database.owner, role: database == .personal ? .owner : .contributor)
    if phase != "stage" {
      try await checkSuspension(queue, allowed: allowed)
    }
    queue.verify(allowed)
    try await queue.reconcile(engine, interruptNextWrite: phase == "stage" && interrupted == database)
    try await queue.reconcile(engine)
    try check(await queue.batch([other.change]) == nil, "Accepted the other database's Save")
    try check(await queue.batch([queue.change], scope: .zoneIDs([other.local.recordID.zoneID])) == nil,
              "Returned a record outside the requested zone")
    try await verifyBatch(queue, engine)
    queue.verify(nil)
    try check(await queue.batch(engine.state.pendingRecordZoneChanges) == nil, "Stale batch after suspension")
    let origin = phase == "stage" ? "queued" : (missing ? "rebuilt" : "restored")
    print("\(phase) \(database.rawValue) · \(origin) one exact Save · one Revision and Selection")
  }

  static func checkSuspension(_ queue: SaveQueue, allowed: Grant) async throws {
    // Supply the original pending ID even when the native checkpoint is absent.
    // An empty queue cannot stand in as proof that the adapter withheld a batch.
    let changes = [queue.change]
    try check(await queue.batch(changes) == nil, "Reopened with cached write permission")
    var otherAccount = allowed
    otherAccount.account = "Different"
    var wrongKitchen = allowed
    wrongKitchen.kitchenID = Kitchen.ID()
    var wrongOwner = allowed
    wrongOwner.owner = .init(rawValue: "Different")
    var reader = allowed
    reader.role = .reader
    var wrongRole = allowed
    wrongRole.role = allowed.role == .owner ? .contributor : .owner
    for grant in [nil, otherAccount, wrongKitchen, wrongOwner, reader, wrongRole] {
      queue.verify(allowed)
      queue.verify(grant)
      try check(await queue.batch(changes) == nil, "Stale authorization survived recheck")
    }
  }

  static func verifyBatch(_ queue: SaveQueue, _ engine: CKSyncEngine) async throws {
    let native = engine.state.pendingRecordZoneChanges
    guard native == [queue.change], let batch = await queue.batch(native),
          batch.recordIDsToDelete.isEmpty, batch.recordsToSave.count == 1,
          let record = batch.recordsToSave.first,
          record.recordID == queue.local.recordID, let data = record["payload"] as? Data else {
      throw Failure(reason: "Expected one authorized batch record in its original zone")
    }
    try check(data == queue.local.payload, "Changed batch bytes")
    let command = try JSONDecoder().decode(PendingSave.self, from: data).command
    try check(command == queue.local.pending.command, "Save identity or content changed")
    // Prove that the Save itself survived, before an exact retry could recreate
    // missing evidence. A changed timestamp with the same ID must collide.
    let altered = RecipeSaveCommand(id: command.id, recipe: command.recipe, revision: command.revision,
      savedAt: command.savedAt.addingTimeInterval(60), parentRevisionIDs: command.parentRevisionIDs,
      selection: command.selection)
    do {
      try queue.local.repository.save(altered)
      throw Failure(reason: "Accepted an altered Save with the original identity")
    } catch KitchenMemoryPersistenceError.recipeSaveCommandCollision(let id) {
      try check(id == command.id, "Unexpected Save collision")
    }
    try queue.local.repository.save(command)
    try queue.local.verifyStore()
  }
}
