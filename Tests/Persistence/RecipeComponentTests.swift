// Kitchen Memory
// Copyright © 2026 the Kitchen Memory contributors.
// SPDX-License-Identifier: MIT

import Foundation
@testable import KitchenKit
import CoreData
import Testing
import UndoKit

@MainActor
struct RecipeComponentTests {
  @Test func nestedAndRepeatedLinksKeepTheirOccurrencesAndPinnedAmountsAfterLaterSaves() throws {
    let container = try KitchenMemorySchema.makeContainer(inMemory: true)
    let repository = CoreDataRecipeRepository(modelContainer: container)
    let kitchen = Kitchen(name: "Kitchen")
    try repository.save(kitchen)
    let library = RecipeLibrary(kitchenID: kitchen.id, repository: repository, samples: EmptyComponentSamples(),
      importer: RecipeImportService(), sampleFolderName: "Samples", sampleTagName: "Samples")
    let stock = try library.create(from: RecipeDraft(title: "Stock", recipeYield: amount(4, "liters")))
    let stockLink = link(stock, amount: amount(2, "liters"))
    let sauce = try library.create(from: RecipeDraft(title: "Sauce", recipeYield: amount(3, "cups"),
                                                      components: [stockLink]))
    let first = link(sauce, amount: amount(6, "cups"))
    let second = link(sauce, amount: amount(3, "cups"))
    let meal = try library.create(from: RecipeDraft(title: "Soup", components: [first, second]))
    _ = try library.revise(recipeID: stock.id,
      from: RecipeDraft(title: "Changed stock", recipeYield: amount(5, "liters")))
    let result = RecipeComponentResolver(kitchenID: kitchen.id, repository: repository).resolve(meal.revision)
    #expect(result.issues.isEmpty)
    let expectedPaths = [[first.id], [first.id, stockLink.id], [second.id], [second.id, stockLink.id]]
    #expect(result.occurrences.map(\.path) == expectedPaths)
    #expect(result.occurrences.map(\.revision.title) == ["Sauce", "Stock", "Sauce", "Stock"])
    let expectedRatios: [RationalQuantity] = [
      .init(numerator: 2), .init(numerator: 1), .init(numerator: 1), .init(numerator: 1, denominator: 2),
    ]
    #expect(result.occurrences.compactMap(\.ratio) == expectedRatios)
    #expect(try repository.recipe(id: meal.id)?.revision.components == [first, second])
  }

  @Test func aRecipeCannotReachItsOwnOlderRevisionThroughAnotherRecipe() throws {
    let fixture = try Fixture()
    let base = try fixture.library.create(from: .init(title: "Dough", recipeYield: amount(2, "balls")))
    let inner = link(base, amount: amount(2, "balls"))
    let pizza = try fixture.library.create(from: .init(title: "Pizza", components: [inner]))
    let outer = link(pizza, amount: amount(1, "pizza"))
    let expected = RecipeComponentError.invalidGraph([
      .cycle(path: [outer.id, inner.id], recipes: [base.id, pizza.id, base.id])
    ])
    #expect(throws: expected) {
      try fixture.library.revise(recipeID: base.id, from: .init(title: "Dough with pizza", components: [outer]))
    }
    #expect(try fixture.repository.recipe(id: base.id)?.revision == base.revision)
  }

  @Test func lateDependencyPreventsDeletionAndHistoricalPinStillPreventsPruning() throws {
    let fixture = try Fixture()
    let broth = try fixture.library.create(from: .init(title: "Broth", recipeYield: amount(1, "cup")))
    let command = fixture.library.prepareDeletion(of: broth.id)
    let pin = link(broth, amount: amount(1, "cup"))
    let stew = try fixture.library.create(from: .init(title: "Stew", components: [pin]))

    #expect(throws: RecipeComponentError.maintainedDependents([stew.id])) {
      try fixture.library.delete(command)
    }
    #expect(try fixture.library.componentDependents(of: broth.id).map(\.id) == [stew.id])
    _ = try fixture.library.revise(recipeID: stew.id, from: .init(title: "Stew without broth"))
    try fixture.library.delete(command)
    #expect((try fixture.repository.maintainDeletedRecipes(in: fixture.kitchen.id, at: .distantFuture))
      .prunedRecipeIDs.isEmpty)
    #expect(fixture.library.resolveComponents(in: stew.revision).occurrences.map(\.revision) == [broth.revision])
  }

  @Test func aMissingPinnedPayloadLeavesReadingIntactButCannotStartFromRecipeOrPlan() throws {
    let fixture = try Fixture()
    let spice = try fixture.library.create(from: .init(title: "Spice", recipeYield: amount(1, "gram")))
    let pin = link(spice, amount: amount(1, "gram"))
    let stew = try fixture.library.create(from: .init(title: "Stew", components: [pin]))
    let planID = PlannedCook.ID()
    let plans = PlannedCooks(kitchenID: fixture.kitchen.id, recipeRepository: fixture.repository,
      repository: CoreDataPlannedCookRepository(modelContainer: fixture.container))
    _ = try plans.create(id: planID, selection: .init(recipeID: stew.id, revisionID: stew.revision.id))
    let context = fixture.container.newSiblingContext()
    let payload = try #require(try context.fetch(RecipeRevisionRecord.request())
      .first { $0.id == spice.revision.id.rawValue })
    context.delete(payload)
    try context.save()

    let label = RecipeComponentIssue.unavailable(path: [pin.id], recipe: spice.id, revision: spice.revision.id)
    #expect(try fixture.repository.recipe(id: stew.id)?.revision == stew.revision)
    #expect(fixture.library.resolveComponents(in: stew.revision).issues == [label])
    let sessions = CookingSessions(kitchenID: fixture.kitchen.id, recipeRepository: fixture.repository,
      sessionRepository: CoreDataCookingSessionRepository(modelContainer: fixture.container))
    let direct = StartCookingSessionIntention(
      sessionID: .init(), recipeID: stew.id, recipeRevisionID: stew.revision.id, startedAt: Date()
    )
    let plannedSessionID = CookingSession.ID()
    let operationID = PlannedCookOperation.ID()
    let selection = PlannedCookStartSelection(plan: try #require(try plans.plan(id: planID)))
    let startPlanned = {
      try plans.startCooking(planID, sessionID: plannedSessionID, operationID: operationID,
                             startedAt: direct.startedAt, expectedSelection: selection)
    }
    let attempts: [() throws -> Void] = [{ _ = try sessions.start(direct) }, { _ = try startPlanned() }]
    for start in attempts {
      do {
        try start()
        Issue.record("Missing pinned content must prevent Start")
      } catch let error as RecipeComponentError {
        #expect(error == .invalidGraph([label]))
        #expect(error.isMissingSessionStartContent)
      }
    }
    #expect(try sessions.session(id: direct.sessionID) == nil)
    #expect(try sessions.session(id: plannedSessionID) == nil)
    #expect(try plans.plan(id: planID)?.sessionLinks.isEmpty == true)

    try fixture.repository.save(recipe: spice.recipe, revision: spice.revision)

    guard case .accepted = try sessions.start(direct) else {
      Issue.record("Arrival of the pinned revision must admit the same direct Start")
      return
    }
    let linked = try startPlanned()
    #expect(linked.sessionIDs == [plannedSessionID])
    #expect(try sessions.session(id: plannedSessionID) != nil)
    #expect(try startPlanned() == linked)
  }

  @Test func incompatibleAuthoredUnitsNeedAnExplicitOccurrenceScaleAndSurviveCanonicalRoundTrip() throws {
    let fixture = try Fixture()
    let sauce = try fixture.library.create(from: .init(title: "Sauce", recipeYield: amount(1, "cup")))
    let pin = link(sauce, amount: amount(20, "grams"))
    let meal = try fixture.library.create(from: .init(title: "Meal", components: [pin]))

    let resolver = RecipeComponentResolver(kitchenID: fixture.kitchen.id, repository: fixture.repository)
    let expected = RecipeComponentIssue.workingScaleRequired(path: [pin.id])
    #expect(throws: RecipeComponentError.invalidGraph([expected])) {
      try resolver.resolveForStart(meal.revision)
    }
    let half = RationalQuantity(numerator: 1, denominator: 2)
    let resolved = try resolver.resolveForStart(meal.revision, workingRatios: [[pin.id]: half])
    #expect(resolved.first?.ratio == half)
    let canonical = try RecipeRevisionCodec.encode(meal.revision)
    #expect(try RecipeRevisionCodec.decode(formatVersion: 1, data: canonical.data) == meal.revision)
  }

  @Test func expansionBoundStopsBeforeTheNextOccurrenceAndRejectsTheSave() throws {
    let fixture = try Fixture()
    let drizzle = try fixture.library.create(from: .init(title: "Drizzle", recipeYield: amount(1, "cup")))
    let links = (0...RecipeComponentResolver.maximumOccurrences).map { _ in link(drizzle, amount: amount(1, "cup")) }
    let path = [try #require(links.last).id]
    let draft = RecipeDraft(title: "Dessert", components: links)
    #expect(throws: RecipeComponentError.invalidGraph([.expansionLimit(path: path)])) {
      try fixture.library.create(from: draft)
    }
    #expect(try fixture.repository.recipes(in: fixture.kitchen.id).map(\.id) == [drizzle.id])
  }

  @Test func explicitRepinIsUndoableWithoutRevertingUnrelatedDraftEdits() async throws {
    let fixture = try Fixture()
    let original = try fixture.library.create(from: .init(title: "Sauce", recipeYield: amount(2, "cups")))
    let old = link(original, amount: amount(2, "cups"))
    let meal = try fixture.library.create(from: .init(title: "Meal", components: [old]))
    let revised = try fixture.library.revise(recipeID: original.id,
      from: .init(title: "New sauce", recipeYield: amount(4, "cups")))
    let next = RecipeComponentLink(id: old.id, recipeID: old.recipeID, revisionID: revised.revision.id,
                                   quantity: old.quantity)
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    let drafts = RecipeDrafts(library: fixture.library,
      store: FileRecipeEditingStore(url: directory.appendingPathComponent("Drafts.json")))
    let draft = try #require(drafts.begin(meal))
    let organization = CoreDataRecipeOrganizationRepository(modelContainer: fixture.container)
    let history = RecipeOrganizationHistory(repository: organization, drafts: drafts)
    let scope = RecipeOrganizationHistoryScope(ownerID: .init(rawValue: "test-owner"), storeID: "local-test",
      kitchenID: fixture.kitchen.id, logicalSceneID: UUID())
    try await history.open(scope: scope, historyURL: directory.appendingPathComponent("History.sqlite"))
    expectAccepted(try await history.editDraft(draft.id, command: .editComponent(from: old, to: next)))
    #expect(draft.session.components == [next])
    draft.session.title = "Renamed meal"
    expectAccepted(await history.undo())
    #expect(draft.session.components == [old])
    #expect(draft.session.title == "Renamed meal")
    expectAccepted(await history.redo())
    #expect(draft.session.components == [next])
    await history.close()
    #expect(try fixture.repository.recipe(id: meal.id)?.revision.components == [old])
  }

  private func expectAccepted(_ result: HistorySubmissionResult) {
    guard case .accepted = result else {
      Issue.record("Expected accepted component history")
      return
    }
  }

  @MainActor
  private struct Fixture {
    let kitchen = Kitchen(name: "Kitchen")
    let container: NSPersistentContainer
    let repository: CoreDataRecipeRepository
    let library: RecipeLibrary

    init() throws {
      container = try KitchenMemorySchema.makeContainer(inMemory: true)
      repository = CoreDataRecipeRepository(modelContainer: container)
      try repository.save(kitchen)
      library = RecipeLibrary(kitchenID: kitchen.id, repository: repository, samples: EmptyComponentSamples(),
        importer: RecipeImportService(), sampleFolderName: "Samples", sampleTagName: "Samples")
    }
  }

  private func link(_ recipe: StoredRecipe, amount: RecipeYield) -> RecipeComponentLink {
    .init(recipeID: recipe.id, revisionID: recipe.revision.id, quantity: amount)
  }

  private func amount(_ amount: Int, _ unit: String) -> RecipeYield {
    .init(quantity: .init(kind: .exact, lowerBound: .init(numerator: amount)), unitText: unit,
          originalText: "\(amount) \(unit)")
  }
}

extension RecipeComponentTests {
  @Test func preflightWithoutAuthorityCapabilityFindsOnlyCurrentMatchingParents() throws {
    let fixture = try Fixture()
    let sauce = try fixture.library.create(from: .init(title: "Sauce", recipeYield: amount(1, "cup")))
    let pin = link(sauce, amount: amount(1, "cup"))
    let parent = try fixture.library.create(from: .init(title: "Meal", components: [pin]))
    _ = try fixture.library.create(from: .init(title: "Dessert"))
    let current = try fixture.repository.recipes(in: fixture.kitchen.id)
    let narrowReader = SessionRecipeRepository(stored: current)
    let library = RecipeLibrary(kitchenID: fixture.kitchen.id, repository: narrowReader,
      samples: EmptyComponentSamples(), importer: RecipeImportService(),
      sampleFolderName: "Samples", sampleTagName: "Samples")
    #expect(try library.componentDependents(of: sauce.id) == [parent])
    #expect(try library.componentDependents(of: parent.id).isEmpty)
  }

  @Test func duplicateOccurrenceAndOutOfBoundsPlacementRejectSaveWithoutChangingAuthority() throws {
    let fixture = try Fixture()
    let sauce = try fixture.library.create(from: .init(title: "Sauce", recipeYield: amount(1, "cup")))
    let parent = try fixture.library.create(from: .init(title: "Meal"))
    let pin = link(sauce, amount: amount(1, "cup"))
    var misplaced = link(sauce, amount: amount(1, "cup"))
    misplaced.instructionPosition = 1
    var negative = link(sauce, amount: amount(1, "cup"))
    negative.chosenRatio = .init(numerator: -1)
    var missingWording = link(sauce, amount: amount(1, "cup"))
    missingWording.quantity = .init(originalText: "  ")
    let links = [pin, pin, misplaced, negative, missingWording]
    let issues = [pin, misplaced, negative, missingWording].map { RecipeComponentIssue.invalidLink(path: [$0.id]) }
    #expect(throws: RecipeComponentError.invalidGraph(issues)) {
      try fixture.library.revise(recipeID: parent.id, from: .init(title: "Meal", components: links))
    }
    #expect(try fixture.repository.recipe(id: parent.id)?.revision == parent.revision)
  }

  @Test func sharedLeafCountsAgainAgainstTheExpandedRowsLimit() throws {
    let fixture = try Fixture()
    let tools = (0..<128).map { EquipmentItem(originalText: "Tool \($0)", name: "Tool \($0)") }
    let stock = try fixture.library.create(from: .init(title: "Stock", recipeYield: amount(1, "cup"), equipment: tools))
    let numberOfUses = RecipeComponentResolver.maximumAuthoredRows / tools.count
    let pins = (0...numberOfUses).map { _ in link(stock, amount: amount(1, "cup")) }
    let overflowing = try #require(pins.last)
    let preview = RecipeRevision(recipeID: .init(), revisionNumber: 1, title: "Meal", components: pins)
    let result = fixture.library.resolveComponents(in: preview)
    #expect(result.occurrences.count == numberOfUses)
    #expect(result.issues == [.expansionLimit(path: [overflowing.id])])
  }

  @Test func sourceMayBeReadNormallyEvenIfItsPayloadIsTooLargeToExpand() throws {
    let fixture = try Fixture()
    let oversized = String(repeating: "x", count: RecipeComponentResolver.maximumPayloadBytes)
    let sauce = try fixture.library.create(from: .init(title: "Sauce", summary: oversized))
    let pin = link(sauce, amount: amount(1, "cup"))
    let preview = RecipeRevision(recipeID: .init(), revisionNumber: 1, title: "Meal", components: [pin])
    let result = fixture.library.resolveComponents(in: preview)
    #expect(result.occurrences.isEmpty)
    #expect(result.issues == [.expansionLimit(path: [pin.id])])
    #expect(try fixture.repository.recipe(id: sauce.id)?.revision.summary == oversized)
  }

  @Test func explicitAmountsAcceptLocalizedExactNumbersWithoutGuessingWording() {
    #expect(RecipeComponentLink.explicitAmount("1,25", decimalSeparator: ",") == .init(numerator: 5, denominator: 4))
    #expect(RecipeComponentLink.explicitAmount("2/3", decimalSeparator: ".") == .init(numerator: 2, denominator: 3))
    for malformed in ["0", "-1", "1/0", "1 cup", "1 to 2", ""] {
      #expect(RecipeComponentLink.explicitAmount(malformed, decimalSeparator: ".") == nil)
    }
  }

  @Test func competingMaintainedSelectionsProtectAReferencedComponentWithoutSelectingOne() throws {
    let fixture = try Fixture()
    let sauce = try fixture.library.create(from: .init(title: "Sauce", recipeYield: amount(1, "cup")))
    let parent = try fixture.library.create(from: .init(title: "Meal"))
    let pin = link(sauce, amount: amount(1, "cup"))
    let frontier = try fixture.repository.selectionHeads(for: parent.id)
    let pinned = try fixture.library.prepareSave(from: .init(title: "With sauce", components: [pin]),
      original: parent, observedSelectionIDs: frontier)
    let plain = try fixture.library.prepareSave(from: .init(title: "No sauce"),
      original: parent, observedSelectionIDs: frontier)
    try fixture.library.save(pinned)
    try fixture.library.save(plain)

    #expect(try fixture.repository.currentComponentDependents(of: sauce.id, in: fixture.kitchen.id) == [parent.id])
    #expect(throws: RecipeComponentError.maintainedDependents([parent.id])) {
      try fixture.library.delete(fixture.library.prepareDeletion(of: sauce.id))
    }
    guard case .recovery(.competingSelections) = try fixture.repository.recipeAuthority(id: parent.id) else {
      Issue.record("Component protection should leave the parent’s competing selections unresolved")
      return
    }
  }

  @Test func deletedParentDoesNotBlockSourceDeletionButItsRetainedRevisionStillPinsPayload() throws {
    let fixture = try Fixture()
    let sauce = try fixture.library.create(from: .init(title: "Sauce", recipeYield: amount(1, "cup")))
    let pin = link(sauce, amount: amount(1, "cup"))
    let parent = try fixture.library.create(from: .init(title: "Meal", components: [pin]))
    try fixture.library.delete(fixture.library.prepareDeletion(of: parent.id))

    #expect(try fixture.repository.currentComponentDependents(of: sauce.id, in: fixture.kitchen.id).isEmpty)
    try fixture.library.delete(fixture.library.prepareDeletion(of: sauce.id))
    #expect(try fixture.repository.hasHistoricalComponentDependents(of: sauce.id, in: fixture.kitchen.id))
    #expect(fixture.library.resolveComponents(in: parent.revision).occurrences.map(\.revision) == [sauce.revision])
  }

  @Test func unavailableParentWithKnownUseKeepsItsComponentSafe() throws {
    let fixture = try Fixture()
    let sauce = try fixture.library.create(from: .init(title: "Sauce", recipeYield: amount(1, "cup")))
    let pin = link(sauce, amount: amount(1, "cup"))
    let parent = try fixture.library.create(from: .init(title: "Meal", components: [pin]))
    let edited = try fixture.library.revise(recipeID: parent.id, from: .init(title: "New meal"))
    let context = fixture.container.newSiblingContext()
    let id = edited.revision.id.rawValue
    let activePayload = try #require(context.fetch(RecipeRevisionRecord.request(
      predicate: NSPredicate(format: "id == %@", id as NSUUID))).first)
    context.delete(activePayload)
    try context.save()

    #expect(throws: RecipeComponentError.dependencyEvidenceUnavailable) {
      try fixture.library.delete(fixture.library.prepareDeletion(of: sauce.id))
    }
    #expect(try fixture.repository.recipe(id: sauce.id)?.revision == sauce.revision)
  }

  @Test func componentMembershipUndoPreservesOrderAndRejectsADuplicateOccurrence() async throws {
    let fixture = try Fixture()
    let sauce = try fixture.library.create(from: .init(title: "Sauce", recipeYield: amount(1, "cup")))
    let first = link(sauce, amount: amount(1, "cup"))
    let second = link(sauce, amount: amount(2, "cups"))
    let parent = try fixture.library.create(from: .init(title: "Meal", components: [first]))
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    let drafts = RecipeDrafts(library: fixture.library,
      store: FileRecipeEditingStore(url: directory.appendingPathComponent("Drafts.json")))
    let draft = try #require(drafts.begin(parent))
    let history = RecipeOrganizationHistory(
      repository: CoreDataRecipeOrganizationRepository(modelContainer: fixture.container), drafts: drafts)
    let scope = RecipeOrganizationHistoryScope(ownerID: .init(rawValue: "test-owner"), storeID: "local-test",
      kitchenID: fixture.kitchen.id, logicalSceneID: UUID())
    try await history.open(scope: scope, historyURL: directory.appendingPathComponent("History.sqlite"))
    expectAccepted(try await history.editDraft(draft.id, command: .addComponent(second)))
    _ = try await history.editDraft(draft.id, command: .addComponent(second))
    #expect(draft.session.components == [first, second])
    expectAccepted(try await history.editDraft(draft.id, command: .removeComponent(first.id)))
    #expect(draft.session.components == [second])
    expectAccepted(await history.undo())
    #expect(draft.session.components == [first, second])
    expectAccepted(await history.undo())
    #expect(draft.session.components == [first])
    expectAccepted(await history.redo())
    #expect(draft.session.components == [first, second])
    await history.close()
  }
}

@MainActor
private struct EmptyComponentSamples: SampleRecipeProviding {
  func recipes(in kitchenID: Kitchen.ID) throws -> [StoredRecipe] { [] }
}
