// Kitchen Memory
// Copyright © 2026 the Kitchen Memory contributors.
// SPDX-License-Identifier: MIT

import CloudKit
import Foundation
import KitchenKit

import CryptoKit

@MainActor struct LiveTrial {
  static let identifier = "iCloud.net.ctwelve.dev.KitchenMemory"
  let id: UUID
  let owner: KitchenOwner.ID
  let root: URL
  let db: CKDatabase
  var subscription: String { "Kitchen355-" + id.uuidString }
  var kitchen: Kitchen { Kitchen(id: .init(rawValue: id), ownerID: owner, name: "Trial") }
  var zone: CKRecordZone.ID { Self.zoneID(id) }
  var binding: URL { root.appending(path: "binding") }
  var replicaURL: URL { root.appending(path: "replica") }
  var localURL: URL { root.appending(path: "isolated") }

  static func zoneID(_ id: UUID) -> CKRecordZone.ID {
    .init(zoneName: id.uuidString, ownerName: CKCurrentUserDefaultName)
  }

  // The opaque container identity never enters the payload or console.
  // Both devices independently derive a different pseudonym for every run.
  static func resolve(_ id: UUID) async throws -> String {
    let account = try await CloudKitKitchenOwnerIDResolver(containerIdentifier: identifier).ownerID()
    return SHA256.hash(data: Data((id.uuidString + account.rawValue).utf8))
      .map { String(format: "%02x", $0) }.joined()
  }

  func verifyOwner() async throws {
    try check(try await Self.resolve(id) == owner.rawValue, "Owner changed")
  }

  func run(_ phase: String) async throws {
    let role = ["edit", "isolated", "confirm", "finishB", "cleanB"].contains(phase) ? "B" : "A"
    let mark = Data((role + owner.rawValue).utf8)
    if phase != "offline" { try await verifyOwner() }
    if phase == "prepare" || phase == "edit" {
      try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
      try mark.write(to: binding, options: .withoutOverwriting)
    }
    try check(Data(contentsOf: binding) == mark, "Unknown trial, owner or device role")
    if phase == "cleanA" || phase == "cleanB" {
      if role == "A" { try await cleanRemote() }
      try FileManager.default.removeItem(at: root)
      print("Removed trial files on \(role)")
      return
    }
    if phase == "prepare" {
      try await prepare()
      return
    }
    var replica = try PersonalReplica(kitchen, at: replicaURL, create: phase == "stage" || phase == "edit")
    let delivery = Delivery(self)
    switch phase {
    case "stage":
      try await verifyControl()
      let recipe = Recipe.ID()
      let isolated = Kitchen(ownerID: owner, name: "Local only")
      try JSONEncoder().encode(isolated).write(to: root.appending(path: "local"), options: .withoutOverwriting)
      var local = try PersonalReplica(isolated, at: localURL, create: true)
      try local.author("Local only", recipeID: recipe)
      try replica.author("Lemon cake", recipeID: recipe)
      try await delivery.stage(replica, offline: false)
    case "edit":
      try await delivery.fetch(into: &replica, count: 1)
      try await edit(&replica)
    case "retryA":
      try await delivery.stage(replica, offline: false, reconnect: true)
    case "receive":
      try check(replica.history.count == 1, "Expected first Save")
      try await delivery.fetch(into: &replica, count: 2)
    case "offline":
      try check(replica.history.count == 2, "Expected return edit")
      try replica.author("Lemon and thyme loaf", recipeID: replica.history[1].command.recipe.id)
      try await delivery.stage(replica, offline: true)
      print("Offline · one durable pending Save · no transport requested")
    case "isolated":
      try check(replica.history.count == 2, "Unexpected local history")
      try await delivery.fetch(into: &replica, count: 2)
      try await verifyRemote(replica)
    case "reconnect":
      try check(replica.history.count == 3, "Unexpected pending history")
      try await delivery.stage(replica, offline: false, reconnect: true)
    case "confirm":
      try check(replica.history.count == 2, "Expected two Saves")
      try await delivery.fetch(into: &replica, count: 3)
      try await verifyRemote(replica)
    case "finishA", "finishB":
      try check(replica.history.count == 3, "Missing history on reopen")
      try await delivery.fetch(into: &replica, count: 3)
      try await verifyRemote(replica)
      if role == "A" {
        let isolated = try JSONDecoder().decode(Kitchen.self, from: Data(contentsOf: root.appending(path: "local")))
        let local = try PersonalReplica(isolated, at: localURL, create: false)
        try check(local.history.count == 1 && isolated.id != kitchen.id &&
          local.history[0].command.recipe.id == replica.history[0].command.recipe.id &&
          local.history[0].command.revision.title == "Local only", "Local-only evidence changed")
        try await requireAbsent(Self.zoneID(isolated.id.rawValue))
        try await verifyControl()
        print("Unchanged private marker · local-only Kitchen has no zone")
      }
    default: throw Failure(reason: "Unknown live phase")
    }
    try replica.verify()
    let titles = ["Lemon cake", "Lemon and thyme cake", "Lemon and thyme loaf"]
    try check(replica.history.map(\.command.revision.title) == Array(titles.prefix(replica.history.count)),
              "Unexpected synthetic contents")
    print("\(role) · \(replica.history.count) Revisions · ancestry verified · one Selection head")
  }

  private func edit(_ replica: inout PersonalReplica) async throws {
    try replica.author("Lemon and thyme cake", recipeID: replica.history[0].command.recipe.id)
    try await Delivery(self).stage(replica, offline: false)
  }
}
