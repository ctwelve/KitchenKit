// Kitchen Memory
// Copyright © 2026 the Kitchen Memory contributors.
// SPDX-License-Identifier: MIT

import CryptoKit
import CoreData
import Foundation

/// A compact commitment to the immutable command evidence. Required payload
/// availability is established separately by the usual Recipe projector.
struct RecipeHistoryAuthorityWitness: Codable, Equatable {
  let revisionID: RecipeRevision.ID
  let saveIDs: [UUID]
  let selectionIDs: [UUID]
  let heads: [RecipeSelectionCommand.ID]
  let saveEvidence: [Data]
  let selectionEvidence: [Data]
  let disposition: RecipeHistoryDisposition

  func canExtendDeletionConsent(from previous: Self) -> Bool {
    revisionID == previous.revisionID && saveIDs == previous.saveIDs
      && selectionIDs == previous.selectionIDs && heads == previous.heads
      && saveEvidence == previous.saveEvidence && selectionEvidence == previous.selectionEvidence
      && disposition.restorations == previous.disposition.restorations
      && disposition.restorationEvidence == previous.disposition.restorationEvidence
      && Set(previous.disposition.deletionEvidence).isSubset(of: Set(disposition.deletionEvidence))
      && Set(previous.disposition.deletions).isSubset(of: Set(disposition.deletions))
      && Set(previous.disposition.active).isSubset(of: Set(disposition.active))
  }
}

@MainActor
struct RecipeHistoryAuthoritySnapshot {
  let authority: AvailableRecipeAuthority
  let witness: RecipeHistoryAuthorityWitness

  init?(recipeID: Recipe.ID, kitchenID: Kitchen.ID, context: NSManagedObjectContext) throws {
    let repository = CoreDataRecipeRepository(context: context)
    guard let authority = try repository.recipeAuthority(id: recipeID) else { return nil }
    let available: AvailableRecipeAuthority
    switch authority {
    case let .available(value), let .deleted(value): available = value
    case .pruned, .unavailable, .recovery: return nil
    }
    guard available.recipe.kitchenID == kitchenID else { return nil }
    let rawID = recipeID.rawValue
    let saves = try context.fetch(RecipeSaveRecord.request(
      predicate: NSPredicate(format: "recipeID == %@", rawID as NSUUID)))
    let selections = try context.fetch(RecipeSelectionRecord.request(
      predicate: NSPredicate(format: "recipeID == %@", rawID as NSUUID)))
    let deletions = try context.fetch(RecipeDeletionRecord.request(
      predicate: NSPredicate(format: "recipeID == %@", rawID as NSUUID)))
    let restorations = try context.fetch(RecipeDeletionResolutionRecord.request(
      predicate: NSPredicate(format: "recipeID == %@", rawID as NSUUID)))
    let deletionIDs = Set(deletions.map(\.id))
    let active = deletionIDs.subtracting(restorations.map(\.deletionID))
    let heads = Set(try repository.selectionHeads(for: recipeID))
    self.authority = available
    witness = try RecipeHistoryAuthorityWitness(
      revisionID: available.recipe.currentRevisionID,
      saveIDs: Self.sorted(Set(saves.map(\.id))),
      selectionIDs: Self.sorted(Set(selections.map(\.id))),
      heads: heads.sorted { $0.rawValue.uuidString < $1.rawValue.uuidString },
      saveEvidence: Self.commitments(saves.map {
        [$0.id.uuidString, $0.kitchenID.uuidString, $0.revisionID.uuidString, Self.stamp($0.savedAt),
         String($0.ancestryFormatVersion), $0.parentRevisionIDsData.base64EncodedString(),
         String($0.payloadManifestFormatVersion), $0.payloadManifestData.base64EncodedString(),
         String($0.revisionFormatVersion), $0.revisionDigest.base64EncodedString(),
        ]
      }),
      selectionEvidence: Self.commitments(selections.map {
        [$0.id.uuidString, $0.kitchenID.uuidString, $0.selectedRevisionID.uuidString, Self.stamp($0.selectedAt),
         String($0.frontierFormatVersion), $0.observedSelectionIDsData.base64EncodedString(),
        ]
      }),
      disposition: RecipeHistoryDisposition(
        deletions: Self.sorted(deletionIDs), restorations: Self.sorted(Set(restorations.map(\.id))),
        active: Self.sorted(active),
        deletionEvidence: Self.commitments(deletions.map {
          [$0.id.uuidString, $0.kitchenID.uuidString, $0.deletedAt.map(Self.stamp)]
        }),
        restorationEvidence: Self.commitments(restorations.map {
          [$0.id.uuidString, $0.kitchenID?.uuidString, $0.deletionID.uuidString, $0.restoredAt.map(Self.stamp)]
        })))
  }

  var isVisible: Bool { witness.disposition.active.isEmpty }

  var data: Data { get throws { try OrganizationCoding.encode(witness) } }

  static func sorted(_ ids: Set<UUID>) -> [UUID] { ids.sorted { $0.uuidString < $1.uuidString } }

  private static func stamp(_ date: Date) -> String {
    String(date.timeIntervalSinceReferenceDate.bitPattern, radix: 16)
  }

  private static func commitments(_ evidence: [[String?]]) throws -> [Data] {
    let digests = try evidence.map { Data(SHA256.hash(data: try OrganizationCoding.encode($0))) }
    return Set(digests).sorted { $0.lexicographicallyPrecedes($1) }
  }
}

func historySaveDigest(_ command: RecipeSaveCommand) throws -> Data {
  // Exclude local media byte availability. The canonical revision commitment
  // still binds all authored values and references, including media identities.
  let identity = try RecipeHistorySaveCommitment(
    recipe: command.recipe, id: command.id, savedAt: command.savedAt,
    parents: command.parentRevisionIDs, selection: command.selection,
    revisionDigest: RecipeRevisionCodec.encode(command.revision).digest)
  return Data(SHA256.hash(data: try OrganizationCoding.encode(identity)))
}

private struct RecipeHistorySaveCommitment: Encodable {
  let recipe: Recipe
  let id: RecipeSaveCommand.ID
  let savedAt: Date
  let parents: [RecipeRevision.ID]
  let selection: RecipeSelectionCommand
  let revisionDigest: Data
}

@MainActor
protocol RecipeEditingAuthorityWitnessing: RecipeRepository {
  func editingAuthorityWitness(for recipeID: Recipe.ID, in kitchenID: Kitchen.ID) throws -> Data?
}

extension CoreDataRecipeRepository: RecipeEditingAuthorityWitnessing {
  func editingAuthorityWitness(for recipeID: Recipe.ID, in kitchenID: Kitchen.ID) throws -> Data? {
    try RecipeHistoryAuthoritySnapshot(recipeID: recipeID, kitchenID: kitchenID,
                                       context: context.newSiblingContext())?.data
  }
}
