// Kitchen Memory
// Copyright © 2026 the Kitchen Memory contributors.
// SPDX-License-Identifier: MIT

import Foundation
import UndoKit

/// Durable organization history for one initiating logical scene. KitchenKit owns
/// meaning and recovery; the application attaches native presentation to `session`.
@MainActor
public final class RecipeOrganizationHistory {
  public static let actionPresentationFamily = "kitchenmemory.recipe-organization.action"
  public private(set) var session: HistorySession?
  public var hasPendingCompensation: Bool { host?.pending?.inverse == true }
  /// Only a durably proved rejection can be discarded; ambiguous effects require recovery.
  public var canDiscardRejectedCompensation: Bool {
    host?.pending?.inverse == true && host?.pending?.terminalRejected == true
  }

  let repository: any RecipeOrganizationHistoryRepository
  private let sessions: HistorySessions
  let sessionAdmission: (CookingSession.ID) -> Bool
  private let ownerAdmission: HistoryOwnerAdmission
  var host: OrganizationHistoryHost?
  var operation: HistoryOperation<RecipeOrganizationHistoryChange>?

  let drafts: RecipeDrafts?
  let photoStaging: SessionPhotoStagingStore?
  var draftOperation: HistoryOperation<RecipeDraftHistoryRequest>?
  var draftHost: RecipeDraftHistoryHost?
  let plannedCooks: PlannedCooks?
  var planningOperation: HistoryOperation<PlannedCookHistoryRequest>?
  var planningHost: PlannedCookHistoryHost?
  let smartFolders: SmartFolders?
  var smartFolderOperation: HistoryOperation<SmartFolderHistoryRequest>?
  var smartFolderHost: SmartFolderHistoryHost?

  public init(repository: any RecipeOrganizationHistoryRepository, sessions: HistorySessions = HistorySessions(),
              drafts: RecipeDrafts? = nil, plannedCooks: PlannedCooks? = nil, smartFolders: SmartFolders? = nil,
              photoStaging: SessionPhotoStagingStore? = nil,
              sessionAdmission: @escaping (CookingSession.ID) -> Bool = { _ in true },
              ownerAdmission: HistoryOwnerAdmission? = nil) {
    self.repository = repository
    self.drafts = drafts
    self.plannedCooks = plannedCooks
    self.smartFolders = smartFolders
    self.photoStaging = photoStaging
    self.sessions = sessions
    self.sessionAdmission = sessionAdmission
    self.ownerAdmission = ownerAdmission ?? .unrestricted
  }

  /// Session whose frozen change is still awaiting a conclusive result.
  public var pendingSessionID: CookingSession.ID? {
    host?.pending?.delivery.change.sessionID ?? (try? host?.sessionDispositionBoundary()?.delivery.change.sessionID)
  }

  /// Discovers unresolved Session delivery before opening any scene. Unreadable
  /// recovery evidence throws and must continue to block ordinary delivery.
  public static func pendingSessionID(in scope: RecipeOrganizationHistoryScope, historyURL: URL)
    throws -> CookingSession.ID? {
    try OrganizationHistoryHost.readPending(at: historyURL.appendingPathExtension("organization-pending.json"),
      scope: scope)?.delivery.change.sessionID ?? OrganizationHistoryHost.readSessionDispositionBoundary(
        at: OrganizationHistoryHost.sessionDispositionURL(for: historyURL), scope: scope)?.delivery.change.sessionID
  }

  /// Pending domain work temporarily withholds this scene's app history without deleting it.
  public var sessionDeliveryIsBlocked: Bool {
    guard let host, let generation = session?.snapshot.generation else { return false }
    do {
      if try host.sessionDispositionBoundary() != nil { return true }
    } catch { return true }
    guard let ids = try? repository.historySessionIDs(in: host.scope, generation: generation) else { return true }
    return ids.contains { !sessionAdmission($0) }
  }

  /// Opens existing history without replay; missing existing local evidence is never replaced.
  public func open(scope: RecipeOrganizationHistoryScope, historyURL: URL) async throws {
    guard session == nil else { throw RecipeOrganizationHistoryError.invalidScope }
    let host = OrganizationHistoryHost(repository: repository, scope: scope,
      pendingURL: historyURL.appendingPathExtension("organization-pending.json"), sessionAdmission: sessionAdmission,
      drafts: drafts, photoStaging: photoStaging, ownerAdmission: ownerAdmission)
    let operation = try HistoryOperation(operation: "kitchenmemory.recipe-organization", commandCodec: .json(),
      effectCodec: .json(), handler: host, fingerprint: { try OrganizationCoding.digest($0) }, metadata: { changes in
        let name = RecipeOrganizationHistoryChange.actionName(for: changes)
        return HistoryOperationMetadata(presentation: HistoryPayload(
          family: "kitchenmemory.recipe-organization.action", data: Data(name.utf8)))
      })
    let draftURL = historyURL.appendingPathExtension("draft-pending.json")
    let draftHost = drafts.map { RecipeDraftHistoryHost(drafts: $0, scope: scope, pendingURL: draftURL,
      ownerAdmission: ownerAdmission) }
    let draftOperation = try draftHost?.operation()
    let planningURL = historyURL.appendingPathExtension("planning-pending.json")
    let planningHost = plannedCooks.map { PlannedCookHistoryHost(service: $0, scope: scope, pendingURL: planningURL,
      ownerAdmission: ownerAdmission) }
    let planningOperation = try planningHost?.operation()
    let smartURL = historyURL.appendingPathExtension("smart-folder-pending.json")
    let smartHost = smartFolders.map { SmartFolderHistoryHost(service: $0, scope: scope, url: smartURL,
      ownerAdmission: ownerAdmission) }
    let smartOperation = try smartHost?.operation()
    host.otherFamilyOwnsOutcome = { [weak draftHost, weak planningHost, weak smartHost] token in
      draftHost?.ownsPendingOutcome(for: token) == true || planningHost?.ownsPendingOutcome(for: token) == true
        || smartHost?.ownsPendingOutcome(for: token) == true
    }
    var operations = [operation.erased]
    if let draftOperation { operations.append(draftOperation.erased) }
    if let planningOperation { operations.append(planningOperation.erased) }
    if let smartOperation { operations.append(smartOperation.erased) }
    let existing = hasRetainedHistory(at: historyURL, pending: [draftURL, smartURL, planningURL, host.pendingURL])
    let store = SceneHistoryStore(source: historyURL, scope: scope, admission: ownerAdmission)
    let session = try await store.open(existing: existing) { url, mode in
      await sessions.open(configuration: HistorySessionConfiguration(historyURL: url,
        scope: scope.identity, workingIdentity: scope.workingIdentity, mode: mode,
        limits: HistoryLimits(maxUndoGroups: 100)), lease: host, operations: operations)
    }
    self.draftOperation = draftOperation
    self.draftHost = draftHost
    self.planningHost = planningHost
    self.planningOperation = planningOperation
    smartFolderHost = smartHost
    smartFolderOperation = smartOperation
    self.host = host
    self.operation = operation
    self.session = session
    if session.status.phase == .ready {
      do {
        _ = try await finishSessionDispositionBoundary()
        _ = try await invalidateInterference()
        try store.confirm(session)
        await draftHost?.maintainMedia(in: session)
      } catch {
        await close()
        throw error
      }
    }
  }

  private func hasRetainedHistory(at historyURL: URL, pending: [URL]) -> Bool {
    (pending + [OrganizationHistoryHost.sessionDispositionURL(for: historyURL), historyURL])
      .contains { FileManager.default.fileExists(atPath: $0.path) }
  }

  /// Submits a structured editor gesture to this scene's shared timeline.
  public func editDraft(_ draftID: UUID, command: RecipeDraftHistoryCommand) async throws -> HistorySubmissionResult {
    guard let session, let host, let draftOperation else { throw RecipeOrganizationHistoryError.notOpen }
    _ = try await invalidateInterference()
    guard host.pending == nil, !sessionDeliveryIsBlocked else { throw RecipeOrganizationHistoryError.ineligible }
    let request = RecipeDraftHistoryRequest(draftID: draftID, command: command)
    let result = await (try session.commands(for: draftOperation)).submit(request)
    if case .accepted = result { await draftHost?.maintainMedia(in: session) }
    return result
  }

  /// Moves the selected saved Recipes as one atomic, undoable history group.
  public func move(_ recipeIDs: Set<Recipe.ID>, to folderID: Folder.ID?) async throws -> HistorySubmissionResult {
    guard let session, let host, let operation else { throw RecipeOrganizationHistoryError.notOpen }
    _ = try await invalidateInterference()
    guard host.pending == nil, !sessionDeliveryIsBlocked else { throw RecipeOrganizationHistoryError.ineligible }
    guard let change = try repository.prepareHistoryMove(recipeIDs, to: folderID, in: host.scope)
    else { return .rejected }
    return await (try session.commands(for: operation)).submit(change)
  }

  /// Adds or removes one Tag for the changed selected Recipes as one accepted group.
  public func classify(_ recipeIDs: Set<Recipe.ID>, tagID: Tag.ID, adding: Bool)
    async throws -> HistorySubmissionResult {
    guard let session, let host, let operation else { throw RecipeOrganizationHistoryError.notOpen }
    _ = try await invalidateInterference()
    guard host.pending == nil, !sessionDeliveryIsBlocked else { throw RecipeOrganizationHistoryError.ineligible }
    guard let change = try repository.prepareHistoryTags(recipeIDs, tagID: tagID, adding: adding, in: host.scope)
    else { return .rejected }
    return await (try session.commands(for: operation)).submit(change)
  }

  /// Records one accepted resulting progress state in the initiating scene's timeline.
  public func progress(_ sessionID: CookingSession.ID, to progress: SessionProgress)
    async throws -> HistorySubmissionResult {
    guard let session, let host, let operation else { throw RecipeOrganizationHistoryError.notOpen }
    _ = try await invalidateInterference()
    guard host.pending == nil, !sessionDeliveryIsBlocked else { throw RecipeOrganizationHistoryError.ineligible }
    guard sessionAdmission(sessionID) else { throw RecipeOrganizationHistoryError.ineligible }
    guard let change = try repository.prepareHistoryProgress(sessionID, to: progress, in: host.scope)
    else { return .rejected }
    return await (try session.commands(for: operation)).submit(change)
  }

  /// Records one complete accepted scale replacement in the initiating scene's timeline.
  public func scale(_ sessionID: CookingSession.ID, to scale: SessionWorkingScale)
    async throws -> HistorySubmissionResult {
    guard let session, let host, let operation else { throw RecipeOrganizationHistoryError.notOpen }
    _ = try await invalidateInterference()
    guard host.pending == nil, !sessionDeliveryIsBlocked else { throw RecipeOrganizationHistoryError.ineligible }
    guard sessionAdmission(sessionID) else { throw RecipeOrganizationHistoryError.ineligible }
    guard let change = try repository.prepareHistoryScale(sessionID, to: scale, in: host.scope)
    else { return .rejected }
    return await (try session.commands(for: operation)).submit(change)
  }

  /// Records one accepted assessment choice, including removal of the assessment.
  public func outcome(_ sessionID: CookingSession.ID, to outcome: SessionOutcome?)
    async throws -> HistorySubmissionResult {
    guard let session, let host, let operation else { throw RecipeOrganizationHistoryError.notOpen }
    _ = try await invalidateInterference()
    guard host.pending == nil, !sessionDeliveryIsBlocked else { throw RecipeOrganizationHistoryError.ineligible }
    guard sessionAdmission(sessionID) else { throw RecipeOrganizationHistoryError.ineligible }
    guard let change = try repository.prepareHistoryOutcome(sessionID, to: outcome, in: host.scope)
    else { return .rejected }
    return await (try session.commands(for: operation)).submit(change)
  }

  public func undo() async -> HistorySubmissionResult {
    guard let session, !sessionDeliveryIsBlocked, !withheldActions().undo else { return .rejected }
    return await session.undo()
  }

  public func redo() async -> HistorySubmissionResult {
    guard let session, !sessionDeliveryIsBlocked, !withheldActions().redo else { return .rejected }
    return await session.redo()
  }

  /// Resolves accepted domain receipts and retires history affected by external evidence.
  public func reconcile() async -> HistorySubmissionResult? {
    guard let session else { return nil }
    let result = await session.reconcile()
    do {
      if let boundary = try await finishSessionDispositionBoundary() { return boundary }
      _ = try await invalidateInterference()
      await draftHost?.maintainMedia(in: session)
    } catch {
      await close()
      return .unresolved(historyFailure(error))
    }
    return result
  }

  /// Retries the exact frozen domain transaction and token. A previously rejected
  /// inverse stays retired; completing its retry never invents a Redo registration.
  public func retryPending() async throws -> HistorySubmissionResult? {
    guard let host, let session else { throw RecipeOrganizationHistoryError.notOpen }
    guard let pending = host.pending else { return try await finishSessionDispositionBoundary() }
    let outcome = await host.retryPending()
    if pending.terminalRejected {
      guard case .rejected = outcome else { throw RecipeOrganizationHistoryError.ineligible }
      let recovered = try await ownerAdmission.perform {
        guard host.pending?.delivery == pending.delivery,
              host.admitsRecipeCompensation(pending.delivery.change),
              try host.admitsSessionDelivery(pending.delivery.change, token: pending.delivery.token.value) else {
          throw RecipeOrganizationHistoryError.ineligible
        }
        _ = try repository.recoverHistory(pending.delivery)
        _ = try session.advanced.clearHistory(adopting: HistoryPayload(
          family: "kitchenmemory.recipe-organization.baseline", data: Data("recovered-compensation".utf8)))
        try host.clearPending()
        return true
      }
      return recovered == true ? nil : .rejected
    }
    let result = await session.reconcile()
    if case .rejected = result, host.pending?.inverse == false { try host.clearPending() }
    return try await finishSessionDispositionBoundary() ?? result
  }

  /// Explicitly retires a proved failed inverse. Current Recipe organization is retained.
  public func discardRejectedCompensation() async throws {
    guard let session, let host else { throw RecipeOrganizationHistoryError.notOpen }
    guard canDiscardRejectedCompensation, let pending = host.pending,
          case .rejected = await host.outcome(for: pending.delivery.token.value) else {
      throw RecipeOrganizationHistoryError.ineligible
    }
    try validateDiscard(of: pending)
    _ = await session.reconcile()
    try validateDiscard(of: pending)
    _ = try session.advanced.clearHistory(adopting: HistoryPayload(
      family: "kitchenmemory.recipe-organization.baseline", data: Data("discarded-compensation".utf8)))
    try host.clearPending()
  }

  private func validateDiscard(of pending: OrganizationHistoryHost.Pending) throws {
    guard ownerAdmission.isAdmitted, canDiscardRejectedCompensation,
          host?.pending?.delivery.token == pending.delivery.token,
          pending.delivery.change.sessionID.map(sessionAdmission) != false else {
      throw RecipeOrganizationHistoryError.ineligible
    }
  }

  public func close() async {
    await session?.close()
    session = nil
    operation = nil
    draftHost = nil
    draftOperation = nil
    planningHost = nil
    planningOperation = nil
    smartFolderHost = nil
    smartFolderOperation = nil
    host = nil
  }

  func invalidateInterference() async throws -> Bool {
    guard let session, let host, session.status.phase == .ready, let generation = session.snapshot.generation,
          !(try repository.historyIsEligible(in: host.scope, generation: generation)) else { return false }
    _ = try session.advanced.clearHistory(adopting: HistoryPayload(
      family: "kitchenmemory.recipe-organization.baseline", data: Data("external-evidence".utf8)))
    return true
  }
}

private func historyFailure(_ error: Error) -> HistoryFailure {
  HistoryFailure(.storage, stage: .delivery, disposition: .suspended, underlyingDescription: String(describing: error))
}

extension RecipeOrganizationHistoryChange {
  static func actionName(for changes: [Self]) -> String {
    let name: String
    if let authority = changes.first?.recipeAuthority {
      name = authority.actionName + "|" + authority.recipeID.rawValue.uuidString
    } else if let merge = changes.first?.componentMerge {
      name = (["merge-component"] + merge.plan.affected.map { $0.rawValue.uuidString }).joined(separator: "|")
    } else if let disposition = changes.first?.sessionDisposition {
      name = disposition.presentationName
    } else if let entry = changes.first?.sessionEntry {
      name = [entry.presentationName, entry.sessionID.rawValue.uuidString, entry.entryID.rawValue.uuidString]
        .joined(separator: "|")
    } else if let photo = changes.first?.sessionPhoto {
      let ids = photo.after.map(\.id.rawValue.uuidString).joined(separator: ",")
      name = [photo.name, photo.sessionID.rawValue.uuidString, ids].joined(separator: "|")
    } else if changes.first?.sessionProgress != nil {
      name = "session-progress"
    } else if let scale = changes.first?.sessionScale {
      name = scale.before.alternativeSelections != scale.after.alternativeSelections
        ? "session-alternative" : "session-scale"
    } else if let outcome = changes.first?.sessionOutcome {
      name = outcome.after == nil ? "session-clear-outcome" : "session-set-outcome"
    } else if let tag = changes.first?.tagChange {
      name = tag.adding ? "add-tag" : "remove-tag"
    } else {
      let changedRecipeCount = changes.reduce(0) { $0 + $1.changedMembers.count }
      name = changedRecipeCount == 1 ? "move-recipe" : "move-recipes"
    }
    return name
  }
}
