// Kitchen Memory
// Copyright © 2026 the Kitchen Memory contributors.
// SPDX-License-Identifier: MIT

import CloudKit
import Foundation
import KitchenKit

// The trial has one linear Recipe. Each replica keeps an independent witness
// of the commands it accepted, then checks the reopened store before replay.
@MainActor struct PersonalReplica {
  enum AdmissionError: Error { case misrouted, changedReplay }
  let kitchen: Kitchen
  private let owner: KitchenOwner.ID
  let directory: URL
  let repository: CoreDataRecipeRepository
  private(set) var history: [PendingSave] = []
  private var journal: URL { directory.appending(path: "history.json") }

  init(_ kitchen: Kitchen, at directory: URL, create: Bool) throws {
    guard let owner = kitchen.ownerID else { throw AdmissionError.misrouted }
    self.owner = owner
    self.kitchen = kitchen
    self.directory = directory
    let store = directory.appending(path: "Kitchen.sqlite")
    if create {
      try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
      let container = try KitchenMemorySchema.createIndependentKitchen(kitchen, at: store)
      repository = CoreDataRecipeRepository(modelContainer: container)
    } else {
      let container = try KitchenMemorySchema.openIndependentKitchen(
        at: store, id: kitchen.id, ownerID: owner)
      repository = CoreDataRecipeRepository(modelContainer: container)
      history = try JSONDecoder().decode([PendingSave].self, from: Data(contentsOf: journal))
    }
    try verify()
    if create { try JSONEncoder().encode(history).write(to: journal, options: .withoutOverwriting) }
  }

  mutating func author(_ title: String, recipeID: Recipe.ID) throws {
    let prior = try repository.recipe(id: recipeID)
    let heads = try repository.selectionHeads(for: recipeID)
    let revision = RecipeRevision(recipeID: recipeID, revisionNumber: (prior?.revision.revisionNumber ?? 0) + 1,
                                  title: title, authorName: "Cook")
    let command = RecipeSaveCommand(
      recipe: Recipe(id: recipeID, kitchenID: kitchen.id, currentRevisionID: revision.id),
      revision: revision, parentRevisionIDs: prior.map { [$0.revision.id] } ?? [],
      selection: RecipeSelectionCommand(kitchenID: kitchen.id, recipeID: recipeID,
                                       selectedRevisionID: revision.id, observedSelectionIDs: heads))
    try accept(PendingSave(database: .personal, actor: owner.rawValue, kitchen: kitchen, command: command))
  }

  // Reject misrouted input before asking KitchenKit to accept any evidence.
  mutating func receive(_ record: CKRecord) throws {
    guard record.recordType == SaveQueue.recordType, let data = record["payload"] as? Data,
          let save = try? JSONDecoder().decode(PendingSave.self, from: data),
          record.recordID == save.recordID, save.database == .personal,
          save.kitchen == kitchen, save.actor == owner.rawValue,
          save.command.recipe.kitchenID == kitchen.id else {
      throw AdmissionError.misrouted
    }
    try accept(save)
  }

  private mutating func accept(_ save: PendingSave) throws {
    if let previous = history.first(where: { $0.command.id == save.command.id }) {
      guard previous == save else { throw AdmissionError.changedReplay }
      try repository.save(save.command)
    } else {
      try validate(save, after: history.last?.command)
      try repository.save(save.command)
      history.append(save)
      try JSONEncoder().encode(history).write(to: journal, options: .atomic)
    }
    try verify()
  }

  private func validate(_ save: PendingSave, after prior: RecipeSaveCommand?) throws {
    let command = save.command
    try check(save.kitchen == kitchen && save.database == .personal &&
              save.actor == owner.rawValue && command.recipe.kitchenID == kitchen.id,
              "Unexpected owner or Kitchen")
    try check(prior == nil || command.recipe.id == prior?.recipe.id, "Changed Recipe identity")
    try check(command.revision.revisionNumber == (prior?.revision.revisionNumber ?? 0) + 1,
              "Unexpected trial Revision number")
    try check(command.parentRevisionIDs == (prior.map { [$0.revision.id] } ?? []) &&
              command.selection.observedSelectionIDs == (prior.map { [$0.selection.id] } ?? []) &&
              command.selection.selectedRevisionID == command.revision.id, "Unexpected ancestry or Selection")
  }

  func verify() throws {
    try check(repository.kitchens() == [kitchen], "Store owner changed")
    let recipes = try repository.recipes(in: kitchen.id)
    guard let last = history.last?.command else {
      try check(recipes.isEmpty, "Unexpected Recipe in empty store")
      return
    }
    let id = last.recipe.id
    try check(recipes == [StoredRecipe(recipe: last.recipe, revision: last.revision)], "Wrong selected Recipe")
    try check(repository.revisions(for: id) == history.reversed().map(\.command.revision),
              "Missing, changed or duplicated Revision")
    try check(repository.selectionHeads(for: id) == [last.selection.id], "Selection frontier changed")
    guard case .available(let authority) = try repository.recipeAuthority(id: id) else {
      throw Failure(reason: "Recipe unavailable after delivery")
    }
    var prior: RecipeSaveCommand?
    for save in history {
      try validate(save, after: prior)
      let expected: ProjectedRecipeRevision.State = save.command.id == last.id ? .current : .previous
      try check(authority.revisions.contains { $0.revision == save.command.revision && $0.state == expected },
                "Revision outside current ancestry")
      prior = save.command
    }
  }
}
