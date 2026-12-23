// Kitchen Memory
// Copyright © 2026 the Kitchen Memory contributors.
// SPDX-License-Identifier: MIT

import CloudKit
import Foundation
import KitchenKit

extension LiveTrial {
  private var controlFile: URL { root.appending(path: "control.json") }
  private var tagFile: URL { root.appending(path: "control.tag") }
  private var receiptFile: URL { root.appending(path: "created.json") }

  func requireAbsent(_ zoneID: CKRecordZone.ID) async throws {
    do {
      _ = try await db.recordZone(for: zoneID)
      throw Failure(reason: "Zone already exists")
    } catch let error as CKError where error.code == .zoneNotFound || error.code == .unknownItem {}
  }

  func prepare() async throws {
    // The control uses the approved whole-Save field in a second disposable
    // private zone. It never enters the engine or a Core Data mirrored zone.
    let control = Kitchen(ownerID: owner, name: "Control")
    var marker = try PersonalReplica(control, at: root.appending(path: "marker"), create: true)
    try marker.author("Control", recipeID: Recipe.ID())
    let save = marker.history[0]
    let bytes = try JSONEncoder().encode(save)
    try bytes.write(to: controlFile, options: .withoutOverwriting)
    let ids = [id, control.id.rawValue]
    try check(id != control.id.rawValue, "Control overlaps trial")
    for value in ids { try await requireAbsent(Self.zoneID(value)) }
    do {
      _ = try await db.subscription(for: subscription)
      throw Failure(reason: "Subscription already exists")
    } catch let error as CKError where error.code == .unknownItem {}
    var created: [UUID] = []
    try JSONEncoder().encode(created).write(to: receiptFile, options: .withoutOverwriting)
    for value in ids {
      try await verifyOwner()
      let expected = Self.zoneID(value)
      let actual = try await db.save(CKRecordZone(zoneID: expected))
      try check(actual.zoneID == expected, "Different zone created")
      created.append(value)
      try JSONEncoder().encode(created).write(to: receiptFile, options: .atomic)
    }
    let record = CKRecord(recordType: SaveQueue.recordType, recordID: save.recordID)
    record["payload"] = bytes as NSData
    try await verifyOwner()
    guard let tag = try await db.save(record).recordChangeTag else { throw Failure(reason: "Missing marker receipt") }
    try Data(tag.utf8).write(to: tagFile, options: .withoutOverwriting)
    try await verifyControl()
    print("Created private trial and control zones · separate marker verified")
  }

  func verifyControl() async throws {
    let bytes = try Data(contentsOf: controlFile)
    let save = try JSONDecoder().decode(PendingSave.self, from: bytes)
    let record = try await db.record(for: save.recordID)
    let tag = try String(contentsOf: tagFile, encoding: .utf8)
    try check(record.recordChangeTag == tag && record.recordType == SaveQueue.recordType &&
              record["payload"] as? Data == bytes, "Control changed")
  }

  private func contents(of zoneID: CKRecordZone.ID) async throws -> [PendingSave] {
    let changes = try await db.recordZoneChanges(inZoneWith: zoneID, since: nil, resultsLimit: 10)
    try check(!changes.moreComing && changes.deletions.isEmpty, "Unexpected zone activity")
    return try changes.modificationResultsByID.values.map { item in
      let record = try item.get().record
      guard record.recordType == SaveQueue.recordType, let bytes = record["payload"] as? Data,
            let save = try? JSONDecoder().decode(PendingSave.self, from: bytes),
            save.actor == owner.rawValue, save.database == .personal, save.kitchen.ownerID == owner,
            save.recordID == record.recordID, record.recordID.zoneID == zoneID else {
        throw Failure(reason: "Unexpected record in disposable zone")
      }
      return save
    }
  }

  func verifyRemote(_ replica: PersonalReplica) async throws {
    let saves = try await contents(of: zone)
    try check(saves.count == replica.history.count && saves.allSatisfy(replica.history.contains),
              "Server history and local evidence differ")
    try check(!FileManager.default.fileExists(atPath: root.appending(path: "outbox").path), "Outbox remains")
    print("Independent server comparison · \(saves.count) exact Saves")
  }

  // Only A has creation receipts. Never enumerate or remove unrelated zones.
  func cleanRemote() async throws {
    guard FileManager.default.fileExists(atPath: receiptFile.path) else { return }
    let control = try JSONDecoder().decode(PendingSave.self, from: Data(contentsOf: controlFile))
    let created = try JSONDecoder().decode([UUID].self, from: Data(contentsOf: receiptFile))
    try check(created == Array([id, control.kitchen.id.rawValue].prefix(created.count)), "Invalid receipts")
    for value in created {
      let target = Self.zoneID(value)
      do {
        let saves = try await contents(of: target)
        if value == id {
          try check(saves.count <= 3 && saves.allSatisfy { $0.kitchen == kitchen }, "Unexpected trial data")
        } else {
          try check(saves.isEmpty || saves == [control], "Unknown control data")
        }
        try await verifyOwner()
        _ = try await db.deleteRecordZone(withID: target)
      } catch let error as CKError where error.code == .zoneNotFound {}
      try await requireAbsent(target)
    }
    do {
      _ = try await db.subscription(for: subscription)
      try await verifyOwner()
      _ = try await db.deleteSubscription(withID: subscription)
    } catch let error as CKError where error.code == .unknownItem {}
    print("Verified removal of \(created.count) trial zones · trial subscription cleared")
  }
}
