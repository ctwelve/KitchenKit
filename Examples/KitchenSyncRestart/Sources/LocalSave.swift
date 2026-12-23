// Kitchen Memory
// Copyright © 2026 the Kitchen Memory contributors.
// SPDX-License-Identifier: MIT

import CloudKit
import CryptoKit
import Foundation
import KitchenKit

struct Failure: Error { let reason: String }
func check(_ condition: Bool, _ reason: String) throws {
  if !condition { throw Failure(reason: reason) }
}

enum Database: String, Codable {
  case personal, shared

  var owner: KitchenOwner.ID { .init(rawValue: self == .personal ? "Cook" : "Host") }
  var title: String { self == .personal ? "Orange cake" : "Ginger soup" }
}

// An injected verification result. No cached role grants permission after relaunch.
struct Grant: Equatable {
  var account: String
  var kitchenID: Kitchen.ID
  var owner: KitchenOwner.ID
  enum Role { case owner, contributor, reader }
  var role: Role
}

struct PendingSave: Codable, Equatable {
  let database: Database
  let actor: String
  let kitchen: Kitchen
  let command: RecipeSaveCommand

  var recordID: CKRecord.ID {
    let zone = CKRecordZone.ID(zoneName: kitchen.id.rawValue.uuidString,
      ownerName: database == .personal ? CKCurrentUserDefaultName : database.owner.rawValue)
    return CKRecord.ID(recordName: command.id.rawValue.uuidString, zoneID: zone)
  }
}

extension PendingSave {
  @MainActor init(_ database: Database) {
    self.database = database
    actor = "Cook"
    kitchen = Kitchen(id: KitchenBootstrapService.personalKitchenID, ownerID: database.owner,
                      name: database.rawValue)
    let id = Recipe.ID()
    let revision = RecipeRevision(recipeID: id, revisionNumber: 1, title: database.title, authorName: actor)
    command = RecipeSaveCommand(
      recipe: Recipe(id: id, kitchenID: kitchen.id, currentRevisionID: revision.id),
      revision: revision, parentRevisionIDs: [],
      selection: RecipeSelectionCommand(kitchenID: kitchen.id, recipeID: id, selectedRevisionID: revision.id))
  }
}

// One immutable pending command per disposable store. The digest is test evidence
// recorded before staging. Neither Core Data nor the engine needs it for recovery.
@MainActor struct LocalSave {
  let pending: PendingSave
  let payload: Data
  let repository: CoreDataRecipeRepository
  let directory: URL

  var recordID: CKRecord.ID { pending.recordID }
}

extension LocalSave {
  init(database: Database, root: URL, staging: Bool) throws {
    directory = root.appending(path: database.rawValue)
    let file = directory.appending(path: "pending.json")
    let store = directory.appending(path: "Kitchen.sqlite")
    let witness = root.appending(path: database.rawValue + ".digest")
    if staging {
      try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
      pending = PendingSave(database)
      payload = try JSONEncoder().encode(pending)
      try Data(SHA256.hash(data: payload)).write(to: witness, options: .withoutOverwriting)
      let container = try KitchenMemorySchema.createIndependentKitchen(pending.kitchen, at: store)
      repository = CoreDataRecipeRepository(modelContainer: container)
      try payload.write(to: file, options: .atomic)
      try repository.save(pending.command)
    } else {
      payload = try Data(contentsOf: file)
      pending = try JSONDecoder().decode(PendingSave.self, from: payload)
      try check(pending.database == database && pending.actor == "Cook" &&
                pending.kitchen.ownerID == database.owner, "Misrouted journal")
      let container = try KitchenMemorySchema.openIndependentKitchen(
        at: store, id: KitchenBootstrapService.personalKitchenID, ownerID: database.owner)
      repository = CoreDataRecipeRepository(modelContainer: container)
    }
    try check(Data(SHA256.hash(data: payload)) == Data(contentsOf: witness), "Frozen command changed")
    try verifyStore()
  }

  func verifyStore() throws {
    let save = pending.command
    let id = save.recipe.id
    try check(repository.kitchens() == [pending.kitchen], "Kitchen or owner changed")
    try check(repository.recipes(in: pending.kitchen.id) == [StoredRecipe(recipe: save.recipe, revision: save.revision)],
              "Wrong stored Recipe")
    try check(repository.revisions(for: id) == [save.revision], "Missing or duplicate Revision")
    try check(repository.selectionHeads(for: id) == [save.selection.id], "Wrong Selection")
  }
}
