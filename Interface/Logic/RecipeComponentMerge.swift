// Kitchen Memory
// Copyright © 2026 the Kitchen Memory contributors.
// SPDX-License-Identifier: MIT

import Foundation
import KitchenEvidence
import UndoKit

/// Every directly maintained parent and the exact authored component uses to be copied.
public struct RecipeComponentMergePreview: Identifiable, Sendable {
  public struct Parent: Identifiable, Sendable {
    public let id: Recipe.ID
    public let title: String
    public let sources: [RecipeComponentMergeSource]
  }

  public let id: UUID
  public let title: String
  public let parents: [Parent]
  let plan: RecipeComponentMergePlan
}

public enum RecipeComponentMergeError: Error, Equatable, Sendable {
  case noDependents
  case unavailable
  case unresolvedScale(Recipe.ID)
  case retainedDraft(Recipe.ID)
  case stalePreview
}

struct RecipeComponentMergePlan: Codable, Equatable, Sendable {
  struct Parent: Codable, Equatable, Sendable {
    let recipeID: Recipe.ID
    let original: RecipeRevision.ID
    let merged: RecipeRevision.ID
    let baseline: Data
  }

  let id: UUID
  let component: Recipe.ID
  let componentBaseline: Data
  let parents: [Parent]

  var affected: [Recipe.ID] { [component] + parents.map(\.recipeID) }

  func baseline(_ recipeID: Recipe.ID) -> Data? {
    recipeID == component ? componentBaseline : parents.first { $0.recipeID == recipeID }?.baseline
  }

}

struct RecipeComponentMergeChange: Codable, Equatable, Sendable {
  enum Step: String, Codable, Sendable { case publish, restore, reselect }
  let plan: RecipeComponentMergePlan
  let step: Step

  var inverse: Self { Self(plan: plan, step: step == .restore ? .reselect : .restore) }
  var replay: Self { step == .publish ? Self(plan: plan, step: .reselect) : self }
}

struct RecipeComponentMergeWitness: Codable, Equatable, Sendable {
  let recipeID: Recipe.ID
  let before: Data
  let after: Data
}

func mergeRevisionID(planID: UUID, recipeID: Recipe.ID) -> RecipeRevision.ID {
  .init(rawValue: derivedID(namespace: planID, kind: "merged-parent", source: recipeID.rawValue))
}

extension RecipeOrganizationHistoryChange {
  init(componentMerge: RecipeComponentMergeChange) {
    self.init(anchorID: componentMerge.plan.id, recipeID: componentMerge.plan.component, before: nil, after: nil,
      baseline: Data(), folderBaseline: Data(), componentMerge: componentMerge)
  }
}

public extension RecipeOrganizationHistory {
  /// Inspect the current parents, their pinned content, and the exact amounts before any writes.
  func previewComponentMerge(_ component: Recipe.ID) throws -> RecipeComponentMergePreview {
    guard let scope, let repository = repository as? any RecipeComponentMergeHistoryRepository else {
      throw RecipeOrganizationHistoryError.notOpen
    }
    let preview = try repository.previewComponentMerge(component, in: scope)
    try requireNoMergeDrafts(preview.plan)
    return preview
  }

  /// Accept the complete reviewed merge without replacing stale preview evidence.
  func mergeComponent(_ preview: RecipeComponentMergePreview) async throws -> HistorySubmissionResult {
    guard let session, let host, let operation, repository is any RecipeComponentMergeHistoryRepository else {
      throw RecipeOrganizationHistoryError.notOpen
    }
    _ = try await invalidateInterference()
    guard host.pending == nil, !sessionDeliveryIsBlocked else { throw RecipeOrganizationHistoryError.ineligible }
    try requireNoMergeDrafts(preview.plan)
    let change = RecipeOrganizationHistoryChange(componentMerge: .init(plan: preview.plan, step: .publish))
    return await (try session.commands(for: operation)).submit(change)
  }

  private func requireNoMergeDrafts(_ plan: RecipeComponentMergePlan) throws {
    for recipeID in plan.affected where drafts?.permitsHistorySaveCompensation(for: recipeID) == false {
      throw RecipeComponentMergeError.retainedDraft(recipeID)
    }
  }
}
