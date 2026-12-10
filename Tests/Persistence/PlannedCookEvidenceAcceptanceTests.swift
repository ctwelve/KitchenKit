// Kitchen Memory
// Copyright © 2026 the Kitchen Memory contributors.
// SPDX-License-Identifier: MIT

import Foundation
@testable import KitchenKit
import CoreData
import Testing

@MainActor
struct PlannedCookEvidenceAcceptanceTests {
  @Test func exactRetriesKeepTheOriginalDatedPlanAndVersionOrPlanAgainChoice() throws {
    let fixture = try PlannedCookSynchronizationTests.Fixture()
    let device = try fixture.device()
    let id = PlannedCook.ID()
    let day = try #require(PlannedCookDay(year: 2026, month: 12, day: 9))
    let create = PlannedCookOperation.ID()
    let first = try device.plans.create(id: id, selection: fixture.selection, day: day, operationID: create)
    #expect(try device.plans.create(id: id, selection: fixture.selection, day: day, operationID: create) == first)
    #expect(throws: PlannedCookError.operationIdentityCollision) {
      try device.plans.create(id: id, selection: fixture.selection, operationID: create)
    }

    let update = PlannedCookOperation.ID()
    let other = PlannedCookSelection(recipeID: fixture.revision.recipeID, revisionID: fixture.revision.id,
      yield: .scaled(base: .init(numerator: 2), desired: .init(numerator: 4)))
    let updated = try device.plans.updateRequirements(other, in: id, operationID: update)
    #expect(try device.plans.updateRequirements(other, in: id, operationID: update) == updated)
    #expect(throws: PlannedCookError.operationIdentityCollision) {
      try device.plans.updateRequirements(fixture.selection, in: id, operationID: update)
    }

    let repeated = PlannedCook.ID()
    let repeating = PlannedCookOperation.ID()
    let initialRepeat = try device.plans.planAgain(from: id, id: repeated, operationID: repeating)
    #expect(try device.plans.planAgain(from: id, id: repeated, operationID: repeating) == initialRepeat)
    let alternate = try device.plans.create(id: .init(), selection: fixture.selection)
    #expect(throws: PlannedCookError.operationIdentityCollision) {
      try device.plans.planAgain(from: alternate.id, id: repeated, operationID: repeating)
    }
  }

  @Test func stagedSessionRootCanBeCompletedButCannotBeAdoptedByAnUnrelatedPlan() throws {
    let fixture = try PlannedCookSynchronizationTests.Fixture()
    let origin = try fixture.device()
    let peer = try fixture.device()
    let plan = try origin.plans.create(id: .init(), selection: fixture.selection)
    let requested = CookingSession.ID()
    let attempted = PlannedCookOperation.ID()
    let time = Date(timeIntervalSince1970: 1_800_000_000)
    try origin.sync(plan.id, to: peer)
    let started = try origin.plans.startCooking(plan.id, sessionID: requested, operationID: attempted, startedAt: time)
    let root = try #require(try origin.sessions.evidence(id: requested)?.roots.first)
    let evidence = try origin.repository.operations(for: plan.id, in: fixture.kitchen.id)
    let created = try #require(evidence.first { $0.parents.isEmpty })
    let link = try #require(evidence.first { $0.id == attempted })

    #expect(started.deletionNeedsConfirmation)
    #expect(throws: PlannedCookError.invalidChange) {
      try peer.repository.appendStart(created, root: root, in: fixture.kitchen.id)
    }
    try peer.sessions.append(.start(root))
    let completed = try peer.plans.startCooking(plan.id, sessionID: requested, operationID: attempted, startedAt: time)
    #expect(completed.sessionIDs == [requested])
    #expect(try peer.sessions.sessions(in: fixture.kitchen.id).count == 1)
    let otherPeer = try fixture.device()
    let conflicting = CookingSessions(kitchenID: fixture.kitchen.id, recipeRepository: otherPeer.recipes,
                                       sessionRepository: otherPeer.sessions)
    _ = try conflicting.start(.init(sessionID: requested, recipeID: fixture.revision.recipeID,
      recipeRevisionID: fixture.revision.id, startedAt: time.addingTimeInterval(2)))
    #expect(throws: PlannedCookError.operationIdentityCollision) {
      try otherPeer.repository.appendStart(link, root: root, in: fixture.kitchen.id)
    }
    #expect(try otherPeer.sessions.evidence(id: requested)?.roots.count == 1)
    #expect(try otherPeer.plans.read(id: plan.id) == nil)
    #expect(throws: PlannedCookError.operationIdentityCollision) {
      try peer.repository.append(created, in: .init())
    }
  }

  @Test func rehydrationRejectsCorruptEnvelopesAndMisroutedPayloads() throws {
    let model = try KitchenMemorySchema.makeContainer(inMemory: true)
    let repository = CoreDataPlannedCookRepository(modelContainer: model)
    let kitchen = Kitchen(name: "Kitchen")
    let recipes = CoreDataRecipeRepository(modelContainer: model)
    try recipes.save(kitchen)
    let recipe = try RecipeEditor(repository: recipes).create(in: kitchen.id, from: RecipeDraft(title: "Soup"))
    let service = PlannedCooks(kitchenID: kitchen.id, recipeRepository: recipes, repository: repository)
    let selected = PlannedCookSelection(recipeID: recipe.id, revisionID: recipe.revision.id)
    let plan = try service.create(id: .init(), selection: selected)
    let writer = model.newSiblingContext()
    let row = try #require(try writer.fetch(PlannedCookEvidenceRecord.request()).first)
    let correctDigest = row.payloadDigest
    row.payloadDigest = Data([0])
    try writer.save()
    #expect(throws: PlannedCookError.invalidRetainedEvidence) {
      try service.read(id: plan.id)
    }

    row.payloadDigest = correctDigest
    row.recipeID = UUID()
    try writer.save()
    #expect(throws: PlannedCookError.invalidRetainedEvidence) {
      try service.read(id: plan.id)
    }
  }

  @Test func invalidSynchronizedReferencesNeverFabricateUsablePlanningState() throws {
    let fixture = try PlannedCookSynchronizationTests.Fixture()
    let origin = try fixture.device()
    let plan = try origin.plans.create(id: .init(), selection: fixture.selection)
    let evidence = try #require(try origin.repository.operations(for: plan.id, in: fixture.kitchen.id).first)
    let root = evidence.id

    let malformed: [PlannedCookOperation.Value] = [
      .correctPurchase(root, nil),
      .acceptOverlappingPurchases(fixture.onions.id, [
        root, .init(),
      ].sorted(by: planOperationPrecedes)),
      .uncancel([root]),
      .restore([root]),
    ]
    for value in malformed {
      let peer = try fixture.device()
      try origin.sync(plan.id, to: peer)
      let row = PlannedCookOperation(id: .init(), planID: plan.id, recipeID: fixture.revision.recipeID,
                                     parents: [root], value: value)
      try peer.repository.append(row, in: fixture.kitchen.id)
      #expect(try peer.plans.read(id: plan.id) == .recovery(plan.id))
    }
  }
}

extension PlannedCookEvidenceAcceptanceTests {
  @Test func multipleShoppingConflictsRemainSeparateAndKeepRemovedIngredientProvenance() throws {
    let fixture = try PlannedCookSynchronizationTests.Fixture()
    let origin = try fixture.device()
    let peer = try fixture.device()
    let plan = try origin.plans.create(id: .init(), selection: fixture.selection)
    let ingredientIDs = [fixture.onions.id, fixture.oil.id]
    for id in ingredientIDs { try origin.plans.change(.readiness(id, .needToBuy(.requirement)), in: plan.id) }
    try origin.sync(plan.id, to: peer)
    for id in ingredientIDs {
      try origin.plans.change(.purchase(id, .bought), in: plan.id)
      try peer.plans.change(.purchase(id, .bought), in: plan.id)
    }
    try peer.sync(plan.id, to: origin)
    let conflicted = try #require(try origin.plans.plan(id: plan.id))
    #expect(Set(conflicted.purchaseOverlaps.map(\.id)) == Set(ingredientIDs))
    let onions = try #require(conflicted.purchaseOverlaps.first { $0.id == fixture.onions.id })
    let resolved = try origin.plans.change(.acceptOverlappingPurchases(onions.id, onions.purchaseIDs), in: plan.id)
    #expect(resolved.purchaseOverlaps.map(\.id) == [fixture.oil.id])

    let editor = RecipeEditor(repository: origin.recipes)
    var draft = RecipeDraft(revision: fixture.revision)
    draft.ingredientSections = []
    let saved = try editor.revise(recipeID: fixture.revision.recipeID, from: draft)
    let updated = try origin.plans.updateRequirements(
      .init(recipeID: saved.id, revisionID: saved.revision.id), in: plan.id
    )
    #expect(Set(updated.ingredients.filter(\.isRemoved).map(\.id)) == Set(ingredientIDs))
    #expect(updated.shopping.isEmpty)
    #expect(updated.purchases.count == 4)
  }
}

extension PlannedCookEvidenceAcceptanceTests {
  @Test func aLegacyRecipeWithAmbiguousIngredientIdentityCannotBePinned() throws {
    let model = try KitchenMemorySchema.makeContainer(inMemory: true)
    let kitchen = Kitchen(name: "Kitchen")
    let recipes = CoreDataRecipeRepository(modelContainer: model)
    try recipes.save(kitchen)
    let row = RecipeIngredient(originalText: "oil")
    let revision = RecipeRevision(recipeID: .init(), revisionNumber: 1, title: "Legacy soup",
                                 ingredientSections: [.init(ingredients: [row]), .init(ingredients: [row])])
    // Historical compatibility rows have no V5 manifest to reject duplicate cross-section IDs.
    let writer = model.newSiblingContext()
    writer.insert(RecipeRecord(id: revision.recipeID.rawValue, kitchenID: kitchen.id.rawValue,
                               currentRevisionID: revision.id.rawValue))
    try RecipePayloadStore(context: writer).replace(revision)
    try writer.save()

    let service = PlannedCooks(kitchenID: kitchen.id, recipeRepository: recipes,
                               repository: CoreDataPlannedCookRepository(modelContainer: model))
    #expect(throws: PlannedCookError.invalidRetainedEvidence) {
      try service.create(id: .init(), selection: .init(recipeID: revision.recipeID, revisionID: revision.id))
    }
    #expect(try service.reads().isEmpty)
  }
}
