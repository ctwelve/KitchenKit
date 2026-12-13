// Kitchen Memory
// Copyright © 2026 the Kitchen Memory contributors.
// SPDX-License-Identifier: MIT

import Foundation
import KitchenKit

struct NoSamples: SampleRecipeProviding {
  func recipes(in kitchenID: Kitchen.ID) -> [StoredRecipe] { [] }
}

@MainActor struct ForwardingStore: RecipeEditingStoring {
  let file: FileRecipeEditingStore
  func load() throws -> [RecipeEditingRecord] { try file.load() }
  func save(_ drafts: [RecipeEditingRecord]) throws { try file.save(drafts) }
}

@main struct Companion {
  @MainActor static func main() throws {
    guard CommandLine.arguments.count == 3, ["create", "reopen"].contains(CommandLine.arguments[2]) else {
      throw CocoaError(.fileReadInvalidFileName)
    }
    let file = URL(fileURLWithPath: CommandLine.arguments[1])
    let first = CommandLine.arguments[2] == "create"
    let evidence = file.appendingPathExtension("accepted.json")
    guard first != FileManager.default.fileExists(atPath: file.path) else {
      throw CocoaError(.fileReadUnknown)
    }
    let db = try KitchenMemorySchema.makeContainer(storeURL: file)
    let kitchen = Kitchen(
      id: .init(rawValue: UUID(uuidString: "BFB8A605-E09B-4903-90BC-4BE75FECF401")!),
      name: "Test Kitchen")
    let recipes = CoreDataRecipeRepository(modelContainer: db)
    let library = RecipeLibrary(
      kitchenID: kitchen.id, repository: recipes, samples: NoSamples(),
      sampleFolderName: "Samples", sampleTagName: "sample")
    let sessions = CookingSessions(
      kitchenID: kitchen.id, recipeRepository: recipes,
      sessionRepository: CoreDataCookingSessionRepository(modelContainer: db))
    let request = RecipeURLImportRequest(
      id: UUID(uuidString: "1CE75553-3A54-445B-ACAF-F2497A0F9A83")!,
      url: URL(string: "https://example.invalid/toast")!, automaticSave: true)
    let store = FileRecipeEditingStore(url: file.appendingPathExtension("drafts.json"))
    let drafts = RecipeDrafts(library: library, store: store)
    if first {
      try recipes.save(kitchen)
      let markup =
        #"{"@context":"https://schema.org","@type":"Recipe","name":"Toast","recipeIngredient":["1 slice bread"],"recipeInstructions":["Toast the bread."]}"#
      let options = try library.importDocument(
        Data(markup.utf8), sourceURL: URL(fileURLWithPath: "/Toast.json"), format: .jsonLD)
      guard options.count == 1 else { throw CocoaError(.fileReadCorruptFile) }
      let unsupportedURL = file.appendingPathExtension("unsupported.json")
      let unsupported = RecipeDrafts(library: library, store: ForwardingStore(
        file: FileRecipeEditingStore(url: unsupportedURL)))
      do {
        _ = try unsupported.retainDeliveredImport(request, options: options)
        throw CocoaError(.fileWriteUnknown)
      } catch RecipeImportDelivery.Failure.storageUnavailable {
        guard !FileManager.default.fileExists(atPath: unsupportedURL.path), unsupported.drafts.isEmpty else {
          throw CocoaError(.fileWriteUnknown)
        }
      }
      _ = try drafts.retainDeliveredImport(request, options: options)
    }
    if !first {
      let prior = try JSONDecoder().decode(StoredRecipe.self, from: Data(contentsOf: evidence))
      guard try library.load().recipes == [prior] else { throw CocoaError(.fileReadCorruptFile) }
    }
    guard let target = try drafts.publishDeliveredImport(request) else {
      throw CocoaError(.fileWriteUnknown)
    }
    let contents = try library.load()
    guard contents.recipes.count == 1, let recipe = contents.recipes.first,
      recipe.revision.title == "Toast"
    else { throw CocoaError(.fileReadCorruptFile) }
    guard target == recipe.id else { throw CocoaError(.fileReadCorruptFile) }
    guard let capture = recipe.revision.sourceCapture,
      capture.sourceURL.lastPathComponent == "Toast.json", !capture.payload.isEmpty
    else {
      throw CocoaError(.fileReadCorruptFile)
    }
    if first {
      try JSONEncoder().encode(recipe).write(to: evidence, options: .atomic)
    } else {
      guard try JSONDecoder().decode(StoredRecipe.self, from: Data(contentsOf: evidence)) == recipe
      else {
        throw CocoaError(.fileReadCorruptFile)
      }
    }
    let plans = PlannedCooks(
      kitchenID: kitchen.id, recipeRepository: recipes,
      repository: CoreDataPlannedCookRepository(modelContainer: db))
    let planID = PlannedCook.ID(rawValue: UUID(uuidString: "1564FB1B-C13C-48F0-A77B-4395199679ED")!)
    let op = PlannedCookOperation.ID(
      rawValue: UUID(uuidString: "3B90158F-F4B9-4E83-9B95-FBA3C5983E85")!)
    let id = CookingSession.ID(rawValue: UUID(uuidString: "DF53DA8D-F00D-434F-87F3-C8C7278692AA")!)
    if !first {
      let prior = try sessions.history()
      guard try plans.reads().count == 1,
        try plans.plan(id: planID)?.requirements.selection
          == .init(recipeID: recipe.id, revisionID: recipe.revision.id),
        prior.sessions.count == 1, prior.sessionIDsByRecipe[recipe.id] == [id]
      else { throw CocoaError(.fileReadCorruptFile) }
    }
    _ = try plans.create(
      id: planID, selection: .init(recipeID: recipe.id, revisionID: recipe.revision.id),
      operationID: op)
    guard try plans.reads().count == 1,
      try plans.plan(id: planID)?.requirements.selection
        == .init(recipeID: recipe.id, revisionID: recipe.revision.id)
    else { throw CocoaError(.fileReadCorruptFile) }
    print("Pinned Plan", planID)
    let intention = StartCookingSessionIntention(
      sessionID: id, recipeID: recipe.id, recipeRevisionID: recipe.revision.id,
      startedAt: Date(timeIntervalSince1970: 1_796_100_000))
    guard case .accepted = try sessions.start(intention) else {
      throw CocoaError(.fileWriteUnknown)
    }
    let history = try sessions.history()
    guard history.sessions.count == 1, history.sessionIDsByRecipe[recipe.id] == [id] else {
      throw CocoaError(.fileReadCorruptFile)
    }
    try verifyKitchenIsolation(beside: file, creating: first)
    print(first ? "FIRST" : "REOPEN", recipe.revision.title, recipe.id, id, history.sessions.count)
  }
}
