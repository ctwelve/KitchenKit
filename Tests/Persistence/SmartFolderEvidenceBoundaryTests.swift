// Kitchen Memory
// Copyright © 2026 the Kitchen Memory contributors.
// SPDX-License-Identifier: MIT

import CryptoKit
import Foundation
@testable import KitchenKit
import CoreData
import Testing

@MainActor
struct SmartFolderEvidenceBoundaryTests {
  @Test func smartFolderHistoryEffectsKeepTheirExistingWireFormat() throws {
    struct PreviousEffect: Codable {
      let folderID: SmartFolder.ID
      let group: UUID
      let anchor: SmartFolderOperation.ID
      let before: [SmartFolderOperation.Choice]
      let after: [SmartFolderOperation.Choice]
      var forward: Bool
    }
    let definition = try makeFixture().definition
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.sortedKeys]
    let old = PreviousEffect(folderID: .init(), group: UUID(), anchor: .init(),
                             before: [.deleted], after: [.definition(definition)], forward: true)
    let previous = try encoder.encode(old)
    let effect = try JSONDecoder().decode(SmartFolderHistoryEffect.self, from: previous)
    #expect(try encoder.encode(effect) == previous)
    let inverse = try JSONDecoder().decode(PreviousEffect.self, from: encoder.encode(effect.direction(false)))
    #expect(!inverse.forward && effect.forward)
    #expect(inverse.before == old.before && inverse.after == old.after)
  }

  @Test func retryCoalescesAnExactOperationAndRejectsIdentityReuse() throws {
    let fixture = try makeFixture()
    let operationID = SmartFolderOperation.ID()
    let command = SmartFolderCommand.create(fixture.id, fixture.definition)
    #expect(try fixture.service.perform(command, operationID: operationID))
    #expect(try fixture.service.perform(command, operationID: operationID))
    let other = try SmartFolderDefinition(name: "Other", query: fixture.definition.query)
    #expect(throws: SmartFolderError.operationCollision) {
      try fixture.service.perform(.create(fixture.id, other), operationID: operationID)
    }
    let retained = try fixture.repository.operation(id: operationID, in: fixture.kitchenID)
    let exact = try #require(retained)
    try fixture.repository.append(exact, in: fixture.kitchenID)
    #expect(throws: SmartFolderError.operationCollision) {
      try fixture.repository.append(.init(id: operationID, folderID: fixture.id, parents: [],
                                          choice: .definition(other)), in: fixture.kitchenID)
    }
    let projection = try #require(fixture.service.load().first)
    #expect(try !fixture.service.perform(.update(projection, to: fixture.definition)))
    #expect(try fixture.repository.operations(for: fixture.id, in: fixture.kitchenID).count == 1)
  }

  @Test func aCopiedQueryUsesTheNewCreationLocaleAndAnOldVersionCannotBecomeUnfiltered() throws {
    let fixture = try makeFixture()
    let original = fixture.definition.query
    let new = original.forNewFolder(locale: Locale(identifier: "de_DE"))
    #expect(original.localeIdentifier == "en-US")
    #expect(new.localeIdentifier == "de-DE")
    #expect(original.text == new.text)

    var old = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(original)) as? [String: Any])
    old["version"] = 0
    let unsupported = try JSONDecoder().decode(SmartFolderQuery.self, from: JSONSerialization.data(withJSONObject: old))
    let projection = try CoreDataRecipeOrganizationRepository(modelContainer: fixture.container)
      .load(in: fixture.kitchenID)
    #expect(unsupported.resolution(in: projection) == .unsupportedVersion)
    #expect(unsupported.matches([], organization: projection) == nil)
    var filter = RecipeOrganizationFilter()
    filter.location = .unfiled
    let unfiled = SmartFolderQuery(filter: filter, locale: Locale(identifier: "en_US"))
    #expect(unfiled.matches([], organization: projection)?.isEmpty == true)
  }

  @Test func partialDeliveryWithholdsItsDefinitionUntilTheRootArrives() throws {
    let fixture = try makeFixture()
    let root = SmartFolderOperation.ID()
    let futureRoot = SmartFolderOperation(id: root, folderID: fixture.id, parents: [],
                                          choice: .definition(fixture.definition))
    let revised = try SmartFolderDefinition(name: "Later", query: fixture.definition.query)
    let descendant = SmartFolderOperation(folderID: fixture.id, parents: [root], choice: .definition(revised))
    try fixture.repository.append(descendant, in: fixture.kitchenID)
    let pending = try #require(fixture.service.load().first)
    #expect(pending.evidenceIncomplete)
    #expect(pending.definition == nil)
    #expect(throws: SmartFolderError.notEditable) { try SmartFolderCommand.rename(pending, to: "Not visible") }
    try fixture.repository.append(futureRoot, in: fixture.kitchenID)
    #expect(try fixture.service.load().first?.definition == revised)
  }

  @Test func aFutureQueryWithAnUnfamiliarShapeWithholdsOnlyItsOwnResultsAndCanBeRepaired() throws {
    let fixture = try makeFixture()
    let availableID = SmartFolder.ID()
    #expect(try fixture.service.perform(.create(availableID, fixture.definition)))
    let root = SmartFolderOperation(folderID: fixture.id, parents: [], choice: .definition(fixture.definition))
    try fixture.repository.append(root, in: fixture.kitchenID)
    let update = SmartFolderOperation(folderID: fixture.id, parents: [root.id], choice: .definition(fixture.definition))
    try fixture.insert(update) { try Self.futureQuery(in: $0, scope: "north") }
    try fixture.insert(update) { try Self.futureQuery(in: $0, scope: "north") }

    let folders = try fixture.service.load()
    let organization = try CoreDataRecipeOrganizationRepository(modelContainer: fixture.container)
      .load(in: fixture.kitchenID)
    let available = try #require(folders.first { $0.id == availableID }?.definition?.query)
    #expect(available.resolution(in: organization) == .resolved)
    let blocked = try #require(folders.first { $0.id == fixture.id })
    #expect(blocked.frontier == [update.id])
    let unknown = try #require(blocked.definition?.query)
    #expect(unknown.version == 2)
    #expect(unknown.resolution(in: organization) == .unsupportedVersion)
    #expect(unknown.matches([], organization: organization) == nil)
    #expect(unknown.forNewFolder(locale: Locale(identifier: "fr_CA")) == unknown)
    let encoder = JSONEncoder()
    encoder.outputFormatting = .sortedKeys
    let encoded = try encoder.encode(unknown)
    let expected = try JSONSerialization.data(withJSONObject: Self.futureQuery(scope: "north"), options: .sortedKeys)
    #expect(encoded == expected)
    let roundTripped = try JSONDecoder().decode(SmartFolderQuery.self, from: encoded)
    #expect(roundTripped == unknown)

    #expect(try fixture.service.perform(.update(blocked, to: fixture.definition)))
    #expect(try fixture.service.load().first { $0.id == fixture.id }?.definition == fixture.definition)
    try fixture.insert(update) { try Self.futureQuery(in: $0, scope: "south") }
    #expect(throws: SmartFolderError.operationCollision) { try fixture.service.load() }
  }

  @Test func physicallyDuplicatedRowsCoalesceAndConflictIsNotAnAuthoritativeReceipt() throws {
    let fixture = try makeFixture()
    let operation = SmartFolderOperation(folderID: fixture.id, parents: [], choice: .definition(fixture.definition))
    try fixture.repository.append(operation, in: fixture.kitchenID)
    try fixture.insert(operation)
    #expect(try fixture.repository.operation(id: operation.id, in: fixture.kitchenID) == operation)
    #expect(try fixture.service.load().count == 1)
    try fixture.insert(.init(id: operation.id, folderID: fixture.id, parents: [], choice: .deleted))
    #expect(throws: SmartFolderError.operationCollision) {
      try fixture.repository.operation(id: operation.id, in: fixture.kitchenID)
    }
    #expect(throws: SmartFolderError.operationCollision) { try fixture.service.load() }
  }

  @Test func migratedOrImportedEvidenceMustBindTheIndexedIdentityAndVerifiedPayload() throws {
    let fixture = try makeFixture()
    let operation = SmartFolderOperation(folderID: fixture.id, parents: [], choice: .definition(fixture.definition))
    try fixture.insert(operation) { $0.digest = Data() }
    #expect(throws: SmartFolderError.invalidEvidence) { try fixture.service.load() }
    try CoreDataKitchenResetRepository(modelContainer: fixture.container).reset(kitchenID: fixture.kitchenID, to: [])
    try fixture.insert(operation) { $0.id = UUID() }
    #expect(throws: SmartFolderError.invalidEvidence) { try fixture.service.load() }
  }

  @Test func multipleSavedFoldersRetainIndependentIDsAndCandidatesUseStableOrdinals() throws {
    let fixture = try makeFixture()
    let earlier = try #require(UUID(uuidString: "00000000-0000-0000-0000-000000000001"))
    let later = try #require(UUID(uuidString: "00000000-0000-0000-0000-000000000002"))
    let second = SmartFolder.ID(rawValue: later)
    let first = SmartFolder.ID(rawValue: earlier)
    var filter = RecipeOrganizationFilter()
    filter.tagIDs = [Tag.ID(rawValue: later), Tag.ID(rawValue: earlier)]
    let query = SmartFolderQuery(filter: filter, locale: Locale(identifier: "en_US"))
    #expect(query.tagIDs.map(\.rawValue) == [earlier, later])
    let definition = try SmartFolderDefinition(name: "Second", query: query)
    #expect(try fixture.service.perform(.create(second, definition)))
    #expect(try fixture.service.perform(.create(first, fixture.definition)))
    #expect(try fixture.service.load().map(\.id) == [first, second])
  }

  @Test func aSecondRootOrACycleCannotProduceAVisibleDefinition() throws {
    let fixture = try makeFixture()
    let root = SmartFolderOperation(folderID: fixture.id, parents: [], choice: .definition(fixture.definition))
    try fixture.repository.append(root, in: fixture.kitchenID)
    let another = SmartFolderOperation(folderID: fixture.id, parents: [], choice: .deleted)
    try fixture.repository.append(another, in: fixture.kitchenID)
    #expect(throws: SmartFolderError.invalidEvidence) { try fixture.service.load() }
    try CoreDataKitchenResetRepository(modelContainer: fixture.container).reset(kitchenID: fixture.kitchenID, to: [])
    try fixture.repository.append(.init(id: root.id, folderID: fixture.id, parents: [root.id],
                                       choice: .definition(fixture.definition)), in: fixture.kitchenID)
    #expect(throws: SmartFolderError.invalidEvidence) { try fixture.service.load() }
  }

  private func makeFixture() throws -> Fixture {
    let container = try KitchenMemorySchema.makeContainer(inMemory: true)
    let kitchen = Kitchen(name: "Kitchen")
    try CoreDataRecipeRepository(modelContainer: container).save(kitchen)
    let query = SmartFolderQuery(locale: Locale(identifier: "en_US"))
    return .init(container: container, kitchenID: kitchen.id,
      definition: try SmartFolderDefinition(name: "Dinner", query: query))
  }

  private static func futureQuery(in record: SmartFolderEvidenceRecord, scope: String) throws {
    var payload = try #require(JSONSerialization.jsonObject(with: record.payload) as? [String: Any])
    let choices = try #require(payload["choices"] as? [[String: Any]])
    let first = try #require(choices.first?["definition"] as? [String: Any])
    var definition = try #require(first["_0"] as? [String: Any])
    definition["query"] = futureQuery(scope: scope)
    payload["choices"] = [["definition": ["_0": definition]]]
    record.payload = try JSONSerialization.data(withJSONObject: payload, options: .sortedKeys)
    record.digest = Data(SHA256.hash(data: record.payload))
  }

  private static func futureQuery(scope: String) -> [String: Any] {
    [
      "version": 2,
      "localeIdentifier": "fr-CA",
      "text": "Dinner",
      "tagIDs": [],
      "untagged": false,
      "location": ["futureRegion": ["scope": [scope], "radius": 1.5, "inclusive": true, "parent": NSNull()]],
    ]
  }

  private struct Fixture {
    let container: NSPersistentContainer
    let kitchenID: Kitchen.ID
    let definition: SmartFolderDefinition
    let id = SmartFolder.ID()

    @MainActor var repository: CoreDataSmartFolderRepository { .init(modelContainer: container) }
    @MainActor var service: SmartFolders { .init(kitchenID: kitchenID, repository: repository) }

    @MainActor func insert(_ operation: SmartFolderOperation,
                           change: (SmartFolderEvidenceRecord) throws -> Void = { _ in }) throws {
      let context = container.newSiblingContext()
      let record = try SmartFolderEvidenceRecord(operation, in: kitchenID)
      try change(record)
      context.insert(record)
      try context.save()
    }
  }
}
