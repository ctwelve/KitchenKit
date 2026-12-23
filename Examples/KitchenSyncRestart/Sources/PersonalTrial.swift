// Kitchen Memory
// Copyright © 2026 the Kitchen Memory contributors.
// SPDX-License-Identifier: MIT

import CloudKit
import Foundation
import KitchenKit

// One process per phase. Only archived batch records cross the local relay.
// There is no server operation, even during the simulated reconnect.
@MainActor struct PersonalTrial {
  let root: URL
  let kitchen: Kitchen
  let titles = ["Lemon cake", "Lemon and thyme cake", "Lemon and thyme loaf"]
  private var relay: URL { root.appending(path: "relay") }
  private var markerFile: URL { root.appending(path: "marker.json") }
  private var privateZone: CKRecordZone.ID {
    .init(zoneName: "Control-\(kitchen.id.rawValue.uuidString)", ownerName: CKCurrentUserDefaultName)
  }

  init(root: URL, id: UUID) {
    self.root = root
    kitchen = Kitchen(id: .init(rawValue: id), ownerID: Database.personal.owner, name: "Trial")
  }

  func run(_ phase: String, container: CKContainer) async throws {
    switch phase {
    case "stage":
      try FileManager.default.createDirectory(at: relay, withIntermediateDirectories: false)
      let recipeID = Recipe.ID()
      // A separate same-owner Kitchen deliberately uses the same Recipe ID.
      let marker = Kitchen(ownerID: Database.personal.owner, name: "Local only")
      try JSONEncoder().encode(marker).write(to: markerFile, options: .withoutOverwriting)
      var local = try PersonalReplica(marker, at: root.appending(path: "marker"), create: true)
      try local.author("Local only", recipeID: recipeID)
      // The relay never accepts the local Kitchen, even with a matching owner.
      do {
        try await transfer(local, container: container)
        throw Failure(reason: "Local-only Kitchen exported")
      } catch PersonalReplica.AdmissionError.misrouted {}
      let control = CKRecord(recordType: "PrivateMarker", recordID: .init(recordName: "marker", zoneID: privateZone))
      control["payload"] = Data("Unchanged".utf8) as NSData
      try NSKeyedArchiver.archivedData(withRootObject: control, requiringSecureCoding: true)
        .write(to: root.appending(path: "control.record"), options: .withoutOverwriting)
      var a = try replica("A", count: 0)
      try a.author(titles[0], recipeID: recipeID)
      try await transfer(a, container: container)
      print("A · first Save in local relay")
    case "edit":
      var b = try replica("B", count: 0)
      let first = try record(1)
      try rejectMisrouting(first, on: &b)
      try b.receive(first)
      try b.receive(first)
      try rejectChangedReplay(first, on: &b)
      let current = try selected(b, count: 1)
      try b.author(titles[1], recipeID: current.recipe.id)
      try await transfer(b, container: container)
      print("B · rejected wrong zone, owner and changed replay · received twice · edited once")
    case "receive":
      var a = try replica("A", count: 1)
      try a.receive(record(2))
      try a.receive(record(2))
      _ = try selected(a, count: 2)
      print("A · reopened · verified returned edit and original Revision")
    case "offline":
      var a = try replica("A", count: 2)
      let current = try selected(a, count: 2)
      try a.author(titles[2], recipeID: current.recipe.id)
      try await transfer(a, container: container, mode: .offline)
      print("A · offline Save persisted · native pending count 1 · batch withheld")
    case "isolated":
      _ = try replica("B", count: 2)
      try check(!FileManager.default.fileExists(atPath: file(3).path), "Offline Save escaped")
      print("B · still at two Revisions while A offline")
    case "reconnect":
      let a = try replica("A", count: 3)
      try await transfer(a, container: container, mode: .reconnect)
      print("A · restored native pending Save · reverified · relayed once")
    case "confirm":
      var b = try replica("B", count: 2)
      try b.receive(record(3))
      try b.receive(record(3))
      try b.receive(record(1)) // A late duplicate must not roll the Selection back.
      _ = try selected(b, count: 3)
      print("B · duplicated reconnect and replayed first Save late · three Revisions and one current Selection")
    case "reopen":
      let a = try replica("A", count: 3)
      let b = try replica("B", count: 3)
      try check(a.history == b.history, "Replica histories diverged")
      let entries = try FileManager.default.contentsOfDirectory(atPath: relay.path)
      try check(entries.count == 3, "Unexpected relay activity")
      try verifyEmptyQueue(a, container: container)
      try verifyEmptyQueue(b, container: container)
      let control = try readRecord(root.appending(path: "control.record"))
      try check(control.recordID.zoneID == privateZone && control["payload"] as? Data == Data("Unchanged".utf8),
                "Unrelated private marker changed")
      let marker = try JSONDecoder().decode(Kitchen.self, from: Data(contentsOf: markerFile))
      let local = try PersonalReplica(marker, at: root.appending(path: "marker"), create: false)
      try check(local.history.count == 1 && local.history.first?.command.revision.title == "Local only" &&
                local.history.first?.command.recipe.id == a.history.first?.command.recipe.id &&
                marker.id != kitchen.id, "Local-only Recipe changed")
      print("Reopened · histories agree · queues empty · private marker and local-only Recipe intact")
    default:
      throw Failure(reason: "Unknown round-trip phase")
    }
  }

  private func replica(_ name: String, count: Int) throws -> PersonalReplica {
    let result = try PersonalReplica(kitchen, at: root.appending(path: name), create: count == 0)
    if count > 0 { _ = try selected(result, count: count) }
    return result
  }

  private func selected(_ replica: PersonalReplica, count: Int) throws -> StoredRecipe {
    guard replica.history.map(\.command.revision.title) == Array(titles.prefix(count)),
          let current = try replica.repository.recipes(in: kitchen.id).first,
          current.revision.title == titles[count - 1] else {
      throw Failure(reason: "Unexpected Recipe after relaunch or delivery")
    }
    return current
  }

  private func file(_ number: Int) -> URL { relay.appending(path: "\(number).record") }

  private func record(_ number: Int) throws -> CKRecord {
    try readRecord(file(number))
  }

  private func readRecord(_ url: URL) throws -> CKRecord {
    guard let record = try NSKeyedUnarchiver.unarchivedObject(ofClass: CKRecord.self,
      from: Data(contentsOf: url)) else { throw Failure(reason: "Unreadable relay record") }
    return record
  }

  private func rejectMisrouting(_ record: CKRecord, on replica: inout PersonalReplica) throws {
    let foreign = CKRecord(recordType: record.recordType,
                           recordID: .init(recordName: record.recordID.recordName, zoneID: privateZone))
    foreign["payload"] = record["payload"]
    let unrelated = try readRecord(root.appending(path: "control.record"))
    let wrongOwner = Kitchen(id: kitchen.id, ownerID: .init(rawValue: "Different"), name: kitchen.name)
    let original = try JSONDecoder().decode(PendingSave.self, from: record["payload"] as? Data ?? Data())
    let invalid = PendingSave(database: .personal, actor: original.actor, kitchen: wrongOwner, command: original.command)
    let wrong = CKRecord(recordType: record.recordType, recordID: record.recordID)
    wrong["payload"] = try JSONEncoder().encode(invalid) as NSData
    for candidate in [foreign, unrelated, wrong] {
      do {
        try replica.receive(candidate)
        throw Failure(reason: "Misrouted Save admitted")
      } catch PersonalReplica.AdmissionError.misrouted {}
      try replica.verify()
    }
  }

  private func rejectChangedReplay(_ first: CKRecord, on replica: inout PersonalReplica) throws {
    guard let save = replica.history.first else { throw Failure(reason: "Missing original Save") }
    let command = save.command
    let changed = RecipeSaveCommand(id: command.id, recipe: command.recipe, revision: command.revision,
      savedAt: command.savedAt.addingTimeInterval(60), parentRevisionIDs: [], selection: command.selection)
    let altered = CKRecord(recordType: first.recordType, recordID: first.recordID)
    altered["payload"] = try JSONEncoder().encode(PendingSave(database: .personal, actor: save.actor,
                                                              kitchen: kitchen, command: changed)) as NSData
    do {
      try replica.receive(altered)
      throw Failure(reason: "Altered Save replay admitted")
    } catch PersonalReplica.AdmissionError.changedReplay {}
    try replica.verify()
  }

  private func verifyEmptyQueue(_ replica: PersonalReplica, container: CKContainer) throws {
    guard let save = replica.history.last else { throw Failure(reason: "Missing history") }
    let local = LocalSave(pending: save, payload: try JSONEncoder().encode(save),
                          repository: replica.repository, directory: replica.directory)
    try check(FileManager.default.fileExists(atPath: replica.directory.appending(path: "state").path) &&
              !FileManager.default.fileExists(atPath: replica.directory.appending(path: "pending.json").path),
              "Missing checkpoint or pending local work")
    let queue = SaveQueue(local: local)
    let engine = try queue.makeEngine(container)
    try check(engine.state.pendingRecordZoneChanges.isEmpty && !queue.stopped, "Pending work after reopen")
  }

  private enum Mode { case online, offline, reconnect }

  private func transfer(_ replica: PersonalReplica, container: CKContainer,
                        mode: Mode = .online) async throws {
    guard replica.kitchen == kitchen else { throw PersonalReplica.AdmissionError.misrouted }
    guard let save = replica.history.last else { throw Failure(reason: "Missing pending Save") }
    let frozen = replica.directory.appending(path: "pending.json")
    if mode != .reconnect { try JSONEncoder().encode(save).write(to: frozen, options: .withoutOverwriting) }
    let payload = try Data(contentsOf: frozen)
    try check(JSONDecoder().decode(PendingSave.self, from: payload) == save, "Pending command changed")
    let local = LocalSave(pending: save, payload: payload, repository: replica.repository, directory: replica.directory)
    let queue = SaveQueue(local: local)
    let engine = try queue.makeEngine(container)
    let expected = mode == .reconnect ? [queue.change] : []
    try check(engine.state.pendingRecordZoneChanges == expected, "Unexpected native queue on launch")
    try check(await queue.batch([queue.change]) == nil, "Unverified batch after relaunch")
    if mode == .offline {
      try await queue.stageOffline(engine)
      try check(await queue.batch(engine.state.pendingRecordZoneChanges) == nil && !queue.stopped,
                "Batch available offline")
      return
    }
    let grant = Grant(account: "Cook", kitchenID: kitchen.id, owner: Database.personal.owner, role: .owner)
    queue.verify(grant)
    try await queue.reconcile(engine)
    try check(await queue.batch([queue.change], scope: .zoneIDs([privateZone])) == nil,
              "Returned a Save for an unrelated private zone")
    let zone = CKRecordZone.ID(zoneName: kitchen.id.rawValue.uuidString, ownerName: CKCurrentUserDefaultName)
    let scope = CKSyncEngine.SendChangesOptions.Scope.zoneIDs([zone])
    guard let batch = await queue.batch(engine.state.pendingRecordZoneChanges, scope: scope),
          batch.recordsToSave.count == 1, batch.recordIDsToDelete.isEmpty,
          let record = batch.recordsToSave.first, record.recordID == save.recordID,
          record["payload"] as? Data == payload else { throw Failure(reason: "Expected one exact personal Save") }
    let archive = try NSKeyedArchiver.archivedData(withRootObject: record, requiringSecureCoding: true)
    try archive.write(to: file(replica.history.count), options: .withoutOverwriting)

    try await queue.acknowledgeRelay(engine)
    try FileManager.default.removeItem(at: frozen)
  }
}
