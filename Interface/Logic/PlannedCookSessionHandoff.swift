// Kitchen Memory
// Copyright © 2026 the Kitchen Memory contributors.
// SPDX-License-Identifier: MIT

import Foundation

extension PlannedCooks {
  /// Starts from pinned intent regardless of readiness or shopping.
  /// Existing links are ordinary opening targets; a device does not create a fresh
  /// Session after observing one. Independent offline Starts remain separate links.
  @discardableResult
  public func startCooking(
    _ id: PlannedCook.ID, sessionID: CookingSession.ID = .init(),
    operationID: PlannedCookOperation.ID = .init(), startedAt: Date = Date(),
    componentWorkingRatios: [RecipeComponentWorkingRatio]? = nil,
    expectedSelection: PlannedCookStartSelection? = nil
  ) throws -> PlannedCook {
    let retained = try repository.operations(for: id, in: kitchenID)
    let (projection, plan) = try requiredPlan(id: id, operations: retained)
    let link = PlannedCookSessionLink(
      id: sessionID, startedAt: startedAt, componentWorkingRatios: componentWorkingRatios,
      startSelection: expectedSelection
    )
    if let retry = retained.first(where: { $0.id == operationID }) {
      guard retry.value == .link(link) else { throw PlannedCookError.operationIdentityCollision }
      return plan
    }
    guard !plan.isDeleted else { throw PlannedCookError.planDeleted }
    if !plan.sessionLinks.isEmpty { return plan }
    guard !plan.isCanceled else { throw PlannedCookError.planCanceled }
    guard plan.competingRequirements.isEmpty else { throw PlannedCookError.competingRequirements }
    let current = PlannedCookStartSelection(plan: plan)
    if let expectedSelection, expectedSelection != current { throw PlannedCookError.startSelectionChanged }
    let selection = current.selection
    let alternatives = current.alternatives
    let intention = StartCookingSessionIntention(
      sessionID: sessionID, recipeID: selection.recipeID, recipeRevisionID: selection.revisionID,
      startedAt: startedAt, workingScale: selection.scale,
      alternativeSelections: alternatives.isEmpty ? nil : alternatives, componentWorkingRatios: componentWorkingRatios
    )
    let pinnedRevision = try revision(for: selection)
    let root = try CookingSessionSnapshotFactory(encoding: CanonicalCookingSessionEncoding())
      .admitRoot(for: intention, kitchenID: kitchenID, revision: pinnedRevision, repository: recipeRepository)
    let operation = PlannedCookOperation(
      id: operationID, planID: id, recipeID: selection.recipeID,
      parents: projection.heads.sorted(by: planOperationPrecedes), value: .link(link)
    )
    try repository.appendStart(operation, root: root, in: kitchenID)
    let evidence = try repository.operations(for: id, in: kitchenID)
    return try requiredPlan(id: id, operations: evidence).plan
  }

  /// Creates a new undated Plan from the same pinned requirements without copying
  /// earlier choices, purchase satisfaction, or Session links.
  @discardableResult
  public func planAgain(
    from sourceID: PlannedCook.ID, id: PlannedCook.ID,
    operationID: PlannedCookOperation.ID = .init()
  ) throws -> PlannedCook {
    guard sourceID != id else { throw PlannedCookError.operationIdentityCollision }
    let sourceEvidence = try repository.operations(for: sourceID, in: kitchenID)
    let source = try requiredPlan(id: sourceID, operations: sourceEvidence).plan
    let retained = try repository.operations(for: id, in: kitchenID)
    if let existing = retained.first(where: { $0.id == operationID }) {
      guard case let .create(_, nil, storedSource) = existing.value, storedSource == sourceID
      else { throw PlannedCookError.operationIdentityCollision }
      return try requiredPlan(id: id, operations: retained).plan
    }
    guard retained.isEmpty else { throw PlannedCookError.operationIdentityCollision }
    guard !source.isDeleted else { throw PlannedCookError.planDeleted }
    guard source.competingRequirements.isEmpty else { throw PlannedCookError.competingRequirements }
    return try append(.create(source.requirements, nil, source: sourceID), id: id,
                      recipeID: source.requirements.selection.recipeID, operationID: operationID)
  }
}
