// Kitchen Memory
// Copyright © 2026 the Kitchen Memory contributors.
// SPDX-License-Identifier: MIT

import CoreData
import Foundation
@testable import KitchenKit
import XCTest

@MainActor
final class IndependentKitchenTests: XCTestCase {
  private let owner = KitchenOwner.ID(rawValue: "Ana")
  private let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)

  func testIndependentKitchenRequiresAnAttachedStoreBeforeMarkingOwnership() throws {
    let coordinator = NSPersistentStoreCoordinator(managedObjectModel: try KitchenMemorySchema.loadModel())
    XCTAssertThrowsError(try coordinator.markIndependentKitchen()) { error in
      XCTAssertEqual(error as? KitchenMemorySchemaError, .independentKitchenMismatch)
    }
    XCTAssertFalse(coordinator.hasIndependentKitchen)
  }

  func testPersonalStartupCannotRehomeAnIndependentKitchenWithTheSameOwner() throws {
    let club = Kitchen(ownerID: owner, name: "Club")
    let url = directory.appending(path: "Club.sqlite")
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    let container = try KitchenMemorySchema.createIndependentKitchen(club, at: url)
    let repository = CoreDataRecipeRepository(modelContainer: container)
    let id = Recipe.ID()
    let cake = RecipeRevision(recipeID: id, revisionNumber: 1, title: "Rum cake")
    let recipe = Recipe(id: id, kitchenID: club.id, currentRevisionID: cake.id)
    try repository.save(recipe: recipe, revision: cake)

    let startup = KitchenBootstrapService(repository: repository)
    XCTAssertThrowsError(try startup.prepareInitialKitchenWithStatus(named: "Home", ownerID: owner))
    XCTAssertThrowsError(try startup.prepareInitialKitchen(named: "Home"))
    let foreign = Recipe(id: id, kitchenID: KitchenBootstrapService.personalKitchenID, currentRevisionID: cake.id)
    XCTAssertThrowsError(try repository.save(recipe: foreign, revision: cake))
    XCTAssertEqual(try repository.kitchens(), [club])
    XCTAssertEqual(try repository.recipe(id: id), StoredRecipe(recipe: recipe, revision: cake))
  }

  func testIndependentKitchenRejectsAnAdditionalKitchenOrAReplacementOwner() throws {
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    let club = Kitchen(ownerID: owner, name: "Club")
    let container = try KitchenMemorySchema.createIndependentKitchen(club, at: directory.appending(path: "Club.sqlite"))
    let repository = CoreDataRecipeRepository(modelContainer: container)
    let other = Kitchen(ownerID: owner, name: "Home")
    let replacement = Kitchen(id: club.id, ownerID: .init(rawValue: "Ben"), name: "Other")

    XCTAssertThrowsError(try repository.save(other))
    XCTAssertThrowsError(try repository.create(other, with: []))
    XCTAssertThrowsError(try repository.save(replacement))
    XCTAssertThrowsError(try repository.save(Kitchen(id: club.id, name: "Unowned")))
    XCTAssertEqual(try repository.kitchens(), [club])

    var renamed = club
    renamed.name = "Baking Club"
    try repository.save(renamed)
    XCTAssertEqual(try repository.kitchens(), [renamed])
  }

  func testOnlyTheExpectedKitchenAndOwnerCanReopenTheIndependentStore() throws {
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    let home = Kitchen(id: KitchenBootstrapService.personalKitchenID, ownerID: owner, name: "Ana")
    let url = directory.appending(path: "Home.sqlite")
    _ = try KitchenMemorySchema.createIndependentKitchen(home, at: url)

    XCTAssertThrowsError(try KitchenMemorySchema.makeContainer(storeURL: url))
    XCTAssertThrowsError(try KitchenMemorySchema.createIndependentKitchen(home, at: url))
    XCTAssertThrowsError(try KitchenMemorySchema.openIndependentKitchen(
      at: url, id: home.id, ownerID: .init(rawValue: "Ben")))
    XCTAssertThrowsError(try KitchenMemorySchema.openIndependentKitchen(at: url, id: Kitchen.ID(), ownerID: owner))

    let reopened = try KitchenMemorySchema.openIndependentKitchen(at: url, id: home.id, ownerID: owner)
    let repository = CoreDataRecipeRepository(modelContainer: reopened)
    XCTAssertEqual(try repository.kitchens(), [home])
    XCTAssertThrowsError(try repository.save(Kitchen(ownerID: owner, name: "Club")))
    XCTAssertEqual(try repository.kitchens(), [home])
  }

  func testIndependentOpenDoesNotCreateAReplacementOrAdoptThePersonalStore() throws {
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    let file = directory.appending(path: "Home.sqlite")
    let home = Kitchen(id: KitchenBootstrapService.personalKitchenID, ownerID: owner, name: "Home")
    XCTAssertThrowsError(try KitchenMemorySchema.openIndependentKitchen(at: file, id: home.id, ownerID: owner))
    XCTAssertThrowsError(try KitchenMemorySchema.createIndependentKitchen(Kitchen(name: "Unowned"), at: file))
    XCTAssertFalse(FileManager.default.fileExists(atPath: file.path))

    let personal = try KitchenMemorySchema.makeContainer(storeURL: file)
    let repository = CoreDataRecipeRepository(modelContainer: personal)
    try repository.save(home)
    XCTAssertThrowsError(try KitchenMemorySchema.createIndependentKitchen(home, at: file))
    XCTAssertThrowsError(try KitchenMemorySchema.openIndependentKitchen(at: file, id: home.id, ownerID: owner))
    let prepared = try KitchenBootstrapService(repository: repository)
      .prepareInitialKitchenWithStatus(named: "Home", ownerID: owner)
    XCTAssertEqual(prepared, PreparedKitchen(kitchen: home, wasCreated: false))
  }
}
