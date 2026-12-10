// Kitchen Memory
// Copyright © 2026 the Kitchen Memory contributors.
// SPDX-License-Identifier: MIT

import Foundation
@testable import KitchenKit
import CoreData
import UndoKit
import XCTest

@MainActor
struct HistoryFixture {
  let directory: URL
  let container: NSPersistentContainer
  let recipes: CoreDataRecipeRepository
  let repository: CoreDataRecipeOrganizationRepository
  let kitchenID: Kitchen.ID
  let recipeID: Recipe.ID
  let first: Folder.ID
  let second: Folder.ID
  let scope: RecipeOrganizationHistoryScope
  var historyURL: URL { directory.appendingPathComponent("History.sqlite") }

  init(draft: RecipeDraft = RecipeDraft(title: "Soup")) throws {
    directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    container = try KitchenMemorySchema.makeContainer(storeURL: directory.appendingPathComponent("Kitchen.store"))
    recipes = CoreDataRecipeRepository(modelContainer: container)
    repository = CoreDataRecipeOrganizationRepository(modelContainer: container)
    let kitchen = Kitchen(name: "Home")
    kitchenID = kitchen.id
    try recipes.save(kitchen)
    first = Folder.ID(); second = Folder.ID()
    try repository.accept(repository.load(in: kitchen.id).prepare(
      folder: .create(id: first, name: "Meals", parentID: nil)))
    try repository.accept(repository.load(in: kitchen.id).prepare(
      folder: .create(id: second, name: "Other", parentID: nil)))
    let save = try RecipeEditor(repository: recipes).prepareSave(in: kitchen.id, from: draft,
                                                               original: nil, observedSelectionIDs: [])
    try recipes.save(save)
    recipeID = save.recipe.id
    scope = RecipeOrganizationHistoryScope(ownerID: KitchenOwner.ID(rawValue: "test-owner"), storeID: "local-test",
      kitchenID: kitchen.id, logicalSceneID: UUID())
  }

  func placement() throws -> Folder.ID? { try repository.load(in: kitchenID).folders.primaryFolder(for: recipeID) }
  func moveOutsideHistory(to folderID: Folder.ID?) throws {
    try repository.accept(repository.load(in: kitchenID).move([recipeID], to: folderID))
  }
  func removeFiles() { try? FileManager.default.removeItem(at: directory) }
}

/// The public repository is the fault boundary. Every accepted effect still uses
/// the real Core Data transaction; failures model a proved refusal or lost reply.
@MainActor
final class ControlledHistoryRepository: SessionHistoryRepository {
  let base: CoreDataRecipeOrganizationRepository
  var rejectNextAcceptance = false
  var failNextAcceptance = false
  var failNextEligibilityRead = false
  var rejectNextScope = false
  var loseNextReply = false
  var loseReplyAfterAcceptances: Int?
  var withholdReceipts = false
  var beforeNextAcceptance: (() throws -> Void)?
  var afterNextMovePreparation: (() -> Void)?
  var deliveries: [RecipeOrganizationHistoryDelivery] = []
  init(_ base: CoreDataRecipeOrganizationRepository) { self.base = base }
  func historySessionIDs(in scope: RecipeOrganizationHistoryScope, generation: UUID) throws -> Set<CookingSession.ID> {
    try base.historySessionIDs(in: scope, generation: generation)
  }
  func prepareHistoryProgress(_ sessionID: CookingSession.ID, to progress: SessionProgress,
                              in scope: RecipeOrganizationHistoryScope) throws -> RecipeOrganizationHistoryChange? {
    try base.prepareHistoryProgress(sessionID, to: progress, in: scope)
  }
  func prepareHistoryScale(_ sessionID: CookingSession.ID, to scale: SessionWorkingScale,
                           in scope: RecipeOrganizationHistoryScope) throws -> RecipeOrganizationHistoryChange? {
    try base.prepareHistoryScale(sessionID, to: scale, in: scope)
  }
  func prepareHistoryOutcome(_ sessionID: CookingSession.ID, to outcome: SessionOutcome?,
                             in scope: RecipeOrganizationHistoryScope) throws -> RecipeOrganizationHistoryChange? {
    try base.prepareHistoryOutcome(sessionID, to: outcome, in: scope)
  }
  func prepareHistoryDisposition(
    _ sessionID: CookingSession.ID, deleting: Bool, intentionID: UUID,
    observedDeletionIDs: [SessionDeletion.ID], in scope: RecipeOrganizationHistoryScope
  ) throws -> RecipeOrganizationHistoryChange? {
    try base.prepareHistoryDisposition(sessionID, deleting: deleting, intentionID: intentionID,
      observedDeletionIDs: observedDeletionIDs, in: scope)
  }
  func historyHasAdoptedDisposition(
    _ receipt: RecipeOrganizationHistoryReceipt, generation: UUID, in scope: RecipeOrganizationHistoryScope
  ) throws -> Bool {
    try base.historyHasAdoptedDisposition(receipt, generation: generation, in: scope)
  }
  func prepareHistoryEntry(
    _ sessionID: CookingSession.ID, operation: SessionEntryHistoryOperation, in scope: RecipeOrganizationHistoryScope
  ) throws -> RecipeOrganizationHistoryChange? {
    try base.prepareHistoryEntry(sessionID, operation: operation, in: scope)
  }
  func load(in kitchenID: Kitchen.ID) throws -> RecipeOrganization { try base.load(in: kitchenID) }
  func accept(_ command: RecipeOrganizationCommand, firstSave: RecipeSaveCommand?) throws {
    try base.accept(command, firstSave: firstSave)
  }
  func prepareHistoryMove(_ recipeID: Recipe.ID, to folderID: Folder.ID?, in scope: RecipeOrganizationHistoryScope)
    throws -> RecipeOrganizationHistoryChange? { try base.prepareHistoryMove(recipeID, to: folderID, in: scope) }
  func prepareHistoryMove(_ recipeIDs: Set<Recipe.ID>, to folderID: Folder.ID?,
                          in scope: RecipeOrganizationHistoryScope)
    throws -> RecipeOrganizationHistoryChange? {
    let change = try base.prepareHistoryMove(recipeIDs, to: folderID, in: scope)
    let prepared = afterNextMovePreparation
    afterNextMovePreparation = nil
    prepared?()
    return change
  }
  func prepareHistoryTags(_ recipeIDs: Set<Recipe.ID>, tagID: Tag.ID, adding: Bool,
                          in scope: RecipeOrganizationHistoryScope) throws -> RecipeOrganizationHistoryChange? {
    try base.prepareHistoryTags(recipeIDs, tagID: tagID, adding: adding, in: scope)
  }
  func prepareHistoryDelivery(_ change: RecipeOrganizationHistoryChange, memberID: UUID, token: UndoKit.HistoryToken,
                              in scope: RecipeOrganizationHistoryScope) throws -> RecipeOrganizationHistoryDelivery {
    try base.prepareHistoryDelivery(change, memberID: memberID, token: token, in: scope)
  }
  func prepareHistoryDelete(_ command: RecipeDeleteCommand, in scope: RecipeOrganizationHistoryScope)
    throws -> RecipeOrganizationHistoryChange? {
    try base.prepareHistoryDelete(command, in: scope)
  }
  func prepareHistoryRestore(_ command: RecipeRestoreCommand, in scope: RecipeOrganizationHistoryScope)
    throws -> RecipeOrganizationHistoryChange? {
    try base.prepareHistoryRestore(command, in: scope)
  }
  func prepareHistorySave(_ command: RecipeSaveCommand, in scope: RecipeOrganizationHistoryScope)
    throws -> RecipeOrganizationHistoryChange {
    try base.prepareHistorySave(command, in: scope)
  }
  func historySaveWasAccepted(_ command: RecipeSaveCommand, in scope: RecipeOrganizationHistoryScope) throws -> Bool {
    try base.historySaveWasAccepted(command, in: scope)
  }
  func acceptHistory(_ delivery: RecipeOrganizationHistoryDelivery) throws -> RecipeOrganizationHistoryReceipt {
    try acceptHistory(delivery, save: nil)
  }
  func acceptHistory(_ delivery: RecipeOrganizationHistoryDelivery, save: RecipeSaveCommand?)
    throws -> RecipeOrganizationHistoryReceipt {
    deliveries.append(delivery)
    let beforeAcceptance = beforeNextAcceptance
    beforeNextAcceptance = nil
    try beforeAcceptance?()
    if failNextAcceptance { failNextAcceptance = false; throw LostReply() }
    if rejectNextScope { rejectNextScope = false; throw RecipeOrganizationHistoryError.invalidScope }
    if rejectNextAcceptance {
      rejectNextAcceptance = false
      throw RecipeOrganizationHistoryError.ineligible
    }
    let receipt = try base.acceptHistory(delivery, save: save)
    if let remaining = loseReplyAfterAcceptances {
      loseReplyAfterAcceptances = remaining == 1 ? nil : remaining - 1
      if remaining == 1 { withholdReceipts = true; throw LostReply() }
    }
    if loseNextReply { loseNextReply = false; throw LostReply() }
    return receipt
  }
  func recoverHistory(_ delivery: RecipeOrganizationHistoryDelivery) throws -> RecipeOrganizationHistoryReceipt {
    deliveries.append(delivery)
    return try base.recoverHistory(delivery)
  }
  func historyReceipt(for token: UndoKit.HistoryToken, in scope: RecipeOrganizationHistoryScope)
    throws -> RecipeOrganizationHistoryReceipt? {
    withholdReceipts ? nil : try base.historyReceipt(for: token, in: scope)
  }
  func historyIsEligible(in scope: RecipeOrganizationHistoryScope, generation: UUID) throws -> Bool {
    if failNextEligibilityRead { failNextEligibilityRead = false; throw LostReply() }
    return try base.historyIsEligible(in: scope, generation: generation)
  }
  private struct LostReply: Error {}
}

struct FutureHistoryReceipt: OrganizationPayload {
  let version: Int
  let receipt: RecipeOrganizationHistoryReceipt
  var compactableRegister: String? { nil }
}

func assertOrganizationHistoryAccepted(
  _ result: HistorySubmissionResult, file: StaticString = #filePath, line: UInt = #line
) {
  guard case .accepted = result else {
    XCTFail("Expected accepted organization history, got \(result)", file: file, line: line)
    return
  }
}
