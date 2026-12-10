// Kitchen Memory
// Copyright © 2026 the Kitchen Memory contributors.
// SPDX-License-Identifier: MIT

import Foundation
import Observation
import UndoKit

/// Owns one Kitchen's device-local draft collection and durable lifetime.
@MainActor
@Observable
public final class RecipeDrafts {
  /// The result of accepted Recipe publication and the separate local cleanup attempt.
  public struct Publication: Equatable {
    /// Stable Recipe identity accepted by the repository.
    public let recipeID: Recipe.ID
    /// Whether the published draft was also removed from local storage.
    /// False preserves the frozen command for an exact retry after cleanup failure.
    public let removedDraft: Bool
  }

  /// Retained device-local drafts, including import candidates and frozen Save intentions.
  public internal(set) var drafts: [RecipeEditingDraft] = []
  /// Whether local draft evidence was successfully loaded; false blocks replacement writes.
  public private(set) var storageIsAvailable = true
  /// Whether a local read, write, or publication attempt needs presentation or retry.
  public private(set) var storageFailed = false
  let library: RecipeLibrary
  private let store: any RecipeEditingStoring
  private var publishing: Set<UUID> = []
  var importDeliveries: [UUID: RecipeImportDelivery] = [:]
  /// Changes when local authoring is purged, invalidating a fetch begun before reset.
  public private(set) var deliveryEpoch = UUID()

  /// Restores local drafts immediately and connects their change notifications to persistence.
  /// Retain this main-actor owner for the Kitchen lifetime; failed restoration preserves stored evidence.
  public init(library: RecipeLibrary, store: any RecipeEditingStoring) {
    self.library = library
    self.store = store
    restore()
  }

  /// Returns an existing draft for the Recipe or creates a local working copy.
  /// Returns nil when storage is unavailable or selection heads cannot be read. A returned
  /// draft may still have failed its initial persistence attempt; inspect ``storageFailed``.
  public func begin(_ original: StoredRecipe? = nil) -> RecipeEditingDraft? {
    guard storageIsAvailable else { storageFailed = true; return nil }
    if let original, let retained = drafts.first(where: { $0.original?.id == original.id }) { return retained }
    let draft = RecipeEditingDraft(original: original)
    if let original {
      do {
        let heads = try library.editingSelectionHeads(for: original.id)
        draft.observedSelectionIDs = Array(Set(heads)).sorted { $0.rawValue.uuidString < $1.rawValue.uuidString }
        draft.originalAuthorityWitness = try library.editingAuthorityWitness(for: original.id)
      } catch {
        storageFailed = true
        return nil
      }
    }
    drafts.append(draft)
    observe(draft)
    _ = persist()
    return draft
  }

  /// Copies an eligible retained revision into a new Recipe draft without repairing source authority.
  /// Throws if recovery content is unavailable or the local draft cannot be persisted.
  public func beginRecovery(recipeID: Recipe.ID, revisionID: RecipeRevision.ID) throws -> RecipeEditingDraft {
    guard storageIsAvailable else { throw FileRecipeEditingStore.Failure.invalidDocument }
    let content = try library.prepareRecoveryDraft(recipeID: recipeID, revisionID: revisionID)
    let draft = RecipeEditingDraft(original: nil, draft: content)
    drafts.append(draft)
    observe(draft)
    guard persist() else { throw CocoaError(.fileWriteUnknown) }
    return draft
  }

  /// Retains a comparison draft and its observed Selection frontier.
  /// Reuses an existing reconciliation draft, rejects a normal draft for the same Recipe,
  /// and throws on unavailable storage, invalid parents, or a failed local write.
  public func beginReconciliation(_ comparison: RecipeReconciliation) throws -> RecipeEditingDraft {
    guard storageIsAvailable else { throw FileRecipeEditingStore.Failure.invalidDocument }
    if let retained = drafts.first(where: { $0.original?.id == comparison.recipeID }) {
      guard retained.reconciliation != nil else { throw RecipeReconciliationError.existingDraft }
      return retained
    }
    guard let first = comparison.revisions.first else { throw RecipeReconciliationError.invalidParents }
    let original = StoredRecipe(
      recipe: Recipe(id: first.recipeID, kitchenID: comparison.kitchenID, currentRevisionID: first.id), revision: first
    )
    let draft = RecipeEditingDraft(original: original, draft: RecipeDraft(), reconciliation: comparison)
    draft.observedSelectionIDs = comparison.observedSelectionIDs
    drafts.append(draft)
    observe(draft)
    guard persist() else { throw CocoaError(.fileWriteUnknown) }
    return draft
  }

  private func restore() {
    do {
      if let deliveredImportStore = store as? any DeliveredRecipeImportStoring {
        let retained = try deliveredImportStore.loadAuthoring()
        drafts = retained.drafts.map(RecipeEditingDraft.init(record:))
        importDeliveries = Dictionary(uniqueKeysWithValues: retained.deliveries.map { ($0.id, $0) })
      } else {
        drafts = try store.load().map(RecipeEditingDraft.init(record:))
      }
      drafts.forEach(observe)
      storageIsAvailable = true
      storageFailed = false
    } catch {
      storageIsAvailable = false
      storageFailed = true
    }
  }

  /// Retries persistence when storage is readable, or retries restoration after a failed load.
  public func retryStorage() {
    if storageIsAvailable { _ = persist() } else { restore() }
  }

  /// Attempts to persist all local drafts; false lets presentation veto leaving the editor.
  public func prepareToLeave() -> Bool { persist() }

  /// Clears the presentation failure flag without retrying storage or discarding evidence.
  public func dismissStorageFailure() { storageFailed = false }

  /// Only explicit reset may replace unreadable local evidence with emptiness.
  public func purge() -> Bool {
    do {
      try write([], deliveries: [])
      drafts = []
      importDeliveries = [:]
      deliveryEpoch = UUID()
      storageIsAvailable = true
      storageFailed = false
      return true
    } catch {
      storageFailed = true
      return false
    }
  }

  /// Retains each delivered import candidate once using its encoded provenance identity.
  /// A failed encode or write restores prior collection membership and throws.
  public func stage(_ options: [RecipeImportOption]) throws {
    guard storageIsAvailable else { throw FileRecipeEditingStore.Failure.invalidDocument }
    let retained = drafts
    do {
      for option in options {
        let identifier = try option.retentionIdentifier()
        guard !drafts.contains(where: { $0.importIdentifier == identifier }) else { continue }
        let candidate = RecipeEditingDraft(draft: option.draft, concerns: option.concerns, phase: .importCandidate)
        candidate.importIdentifier = identifier
        observe(candidate)
        drafts.append(candidate)
      }
      guard persist() else { throw CocoaError(.fileWriteUnknown) }
    } catch {
      drafts = retained
      storageFailed = true
      throw error
    }
  }

  /// Stages one import candidate and returns its retained draft, or nil on failure.
  public func review(_ option: RecipeImportOption) -> RecipeEditingDraft? {
    do {
      try stage([option])
      let identifier = try option.retentionIdentifier()
      return drafts.first { $0.importIdentifier == identifier }
    } catch {
      storageFailed = true
      return nil
    }
  }

  /// Transitions an import candidate to editing only after local persistence succeeds.
  /// Repeated acceptance of an existing editing or saving draft succeeds without resetting it.
  public func accept(_ id: UUID) -> Bool {
    guard let candidate = drafts.first(where: { $0.id == id }) else { return false }
    guard candidate.isImportCandidate else { return true }
    let retainedPhase = candidate.phase
    candidate.phase = candidate.phase.acceptingImport()
    guard persist() else { candidate.phase = retainedPhase; return false }
    return true
  }

  /// Removes a retained local draft only if the new collection is persisted.
  /// Returns false for a missing draft or failed write; failed writes restore membership.
  @discardableResult
  public func discard(_ id: UUID) -> Bool {
    guard !publishing.contains(id), drafts.first(where: { $0.id == id })?.pendingHistoryScope == nil else {
      return false
    }
    return remove(id)
  }

  func remove(_ id: UUID) -> Bool {
    guard drafts.contains(where: { $0.id == id }) else { return false }
    let retained = drafts
    drafts.removeAll { $0.id == id }
    guard persist() else { drafts = retained; return false }
    return true
  }

  func markPublicationFailure() { storageFailed = true }
  func observe(_ draft: RecipeEditingDraft) {
    draft.changed = { [weak self] in _ = self?.persist() }
  }
  /// Writes the complete local collection and updates the storage failure flag.
  /// Returns false without writing when restoration has not established readable storage.
  @discardableResult
  public func persist() -> Bool {
    guard storageIsAvailable else { return false }
    do {
      try write(drafts.map(\.record), deliveries: Array(importDeliveries.values))
      storageFailed = false
      return true
    } catch {
      storageFailed = true
      return false
    }
  }
  private func write(_ records: [RecipeEditingRecord], deliveries: [RecipeImportDelivery]) throws {
    if let deliveredImportStore = store as? any DeliveredRecipeImportStoring {
      try deliveredImportStore.saveAuthoring(records, deliveries: deliveries)
    } else {
      try store.save(records)
    }
  }
}

extension RecipeDrafts {
  /// Resolves an opaque local review reference without re-admitting its source.
  public func importDeliveryReference(_ id: UUID) -> RecipeImportDelivery? {
    storageIsAvailable ? importDeliveries[id] : nil
  }

  /// Reads a retained external request before fetching or staging its source again.
  public func deliveredImport(_ request: RecipeURLImportRequest) throws -> RecipeImportDelivery? {
    guard storageIsAvailable, store is any DeliveredRecipeImportStoring else {
      throw RecipeImportDelivery.Failure.storageUnavailable
    }
    let existing = importDeliveries[request.id]
    guard existing == nil || existing?.fingerprint == request.fingerprint else {
      throw RecipeImportDelivery.Failure.conflictingRequest
    }
    return existing
  }

  /// Retains source candidates and the external request together in one atomic local write.
  /// Reusing an admitted request does not recreate candidates already saved or discarded.
  public func retainDeliveredImport(
    _ request: RecipeURLImportRequest, options: [RecipeImportOption]
  ) throws -> RecipeImportDelivery {
    if let existing = try deliveredImport(request) { return existing }
    guard !options.isEmpty else { throw RecipeImportServiceError.noRecipeCandidates }
    var seen: Set<RecipeImportOption.Identifier> = []
    let candidates = options.filter { seen.insert($0.id).inserted }.map {
      RecipeEditingDraft(draft: $0.draft, concerns: $0.concerns, phase: .importCandidate)
    }
    let receipt = RecipeImportDelivery(
      id: request.id, fingerprint: request.fingerprint, draftIDs: candidates.map(\.id))
    candidates.forEach(observe)
    drafts.append(contentsOf: candidates)
    importDeliveries[request.id] = receipt
    guard persist() else {
      drafts.removeLast(candidates.count)
      importDeliveries.removeValue(forKey: request.id)
      throw RecipeImportDelivery.Failure.storageUnavailable
    }
    return receipt
  }
}

extension RecipeDrafts {
  /// Returns the exact frozen command retained by this local draft owner.
  public func historySaveCommand(recipeID: Recipe.ID, commandID: RecipeSaveCommand.ID) -> RecipeSaveCommand? {
    guard storageIsAvailable else { return nil }
    return drafts.compactMap(\.pendingSave).first { $0.recipe.id == recipeID && $0.id == commandID }
  }

  /// Any retained draft or unreadable local draft document withholds selection compensation.
  public func permitsHistorySaveCompensation(for recipeID: Recipe.ID) -> Bool {
    guard storageIsAvailable, !drafts.contains(where: { $0.original?.id == recipeID }),
          let stored = try? store.load() else { return false }
    return !stored.contains { $0.original?.id == recipeID }
  }

  /// Saves without scene history, including first Save and reconciliation.
  public func save(_ id: UUID) -> Publication? {
    guard let draft = publicationDraft(id) else { return nil }
    do {
      guard draft.pendingHistoryScope == nil else { throw RecipeOrganizationHistoryError.ineligible }
      if let unchanged = try freezePublication(draft, historyScope: nil) {
        return Publication(recipeID: unchanged, removedDraft: remove(id))
      }
      guard persist(), let command = draft.pendingSave else { return nil }
      try library.save(command, organization: draft.pendingOrganization)
      return Publication(recipeID: command.recipe.id, removedDraft: remove(id))
    } catch {
      storageFailed = true
      return nil
    }
  }

  /// Publishes an existing visible Recipe and its history receipt together. Draft
  /// removal is separate and retry uses the receipt before resubmitting authority.
  public func save(_ id: UUID, history: RecipeOrganizationHistory) async -> Publication? {
    guard let draft = publicationDraft(id), publishing.insert(id).inserted else { return nil }
    defer { publishing.remove(id) }
    do {
      guard let scope = history.scope else { throw RecipeOrganizationHistoryError.notOpen }
      if let unchanged = try freezePublication(draft, historyScope: scope) {
        return Publication(recipeID: unchanged, removedDraft: remove(id))
      }
      guard persist(), let command = draft.pendingSave else { return nil }
      if let pendingScope = draft.pendingHistoryScope {
        guard scope == pendingScope else { throw RecipeOrganizationHistoryError.invalidScope }
        do {
          try await publishTracked(command, using: history)
        } catch RecipeOrganizationHistoryError.ineligible {
          try releaseRejectedPublication(draft, command: command, history: history)
          throw RecipeOrganizationHistoryError.ineligible
        }
      } else {
        try library.save(command, organization: draft.pendingOrganization)
        if draft.original != nil { _ = await history.reconcile() }
      }
      return Publication(recipeID: command.recipe.id, removedDraft: remove(id))
    } catch {
      storageFailed = true
      return nil
    }
  }
  private func publishTracked(_ command: RecipeSaveCommand, using history: RecipeOrganizationHistory) async throws {
    if history.pendingRecipeSaveCommandID == command.id { _ = try await history.retryPending() }
    if try history.saveWasAccepted(command) {
      _ = await history.reconcile()
    } else {
      guard case .accepted = try await history.save(command) else { throw RecipeOrganizationHistoryError.ineligible }
    }
    guard history.pendingRecipeSaveCommandID != command.id, history.session?.snapshot.hasPending == false,
          try history.saveWasAccepted(command) else { throw RecipeOrganizationHistoryError.ineligible }
  }
  private func releaseRejectedPublication(_ draft: RecipeEditingDraft, command: RecipeSaveCommand,
                                          history: RecipeOrganizationHistory) throws {
    guard let retainedScope = draft.pendingHistoryScope, history.scope == retainedScope,
          let original = draft.original, try history.saveIsConclusivelyUnaccepted(command),
          try library.editingBase(original, heads: draft.observedSelectionIDs,
            witness: draft.originalAuthorityWitness) != .current else { return }
    // No acceptance occurred. Keep the person's contents and observed base;
    // another deliberate Save or Discard is needed. Never auto-publish a branch.
    draft.ingredientTextEditing?.end()
    draft.phase = .editing
    draft.pendingHistoryScope = nil
    if !persist() {
      draft.phase = .saving(command)
      draft.pendingHistoryScope = retainedScope
    }
  }
  func publicationDraft(_ id: UUID) -> RecipeEditingDraft? {
    guard storageIsAvailable, !publishing.contains(id) else { return nil }
    return drafts.first { $0.id == id && !$0.isImportCandidate }
  }

  /// Returns the existing identity only for a validated unchanged draft. Otherwise
  /// retains precisely one Save envelope and its optional initiating history owner.
  private func freezePublication(_ draft: RecipeEditingDraft, historyScope: RecipeOrganizationHistoryScope?)
    throws -> Recipe.ID? {
    guard draft.pendingSave == nil else { return nil }
    if let comparison = draft.reconciliation {
      draft.phase = .saving(try library.prepareReconciliationSave(comparison, session: draft.session))
      return nil
    }
    let command: RecipeSaveCommand
    if let original = draft.original {
      let base = try library.editingBase(original, heads: draft.observedSelectionIDs,
        witness: draft.originalAuthorityWitness)
      let authored = RecipeDraft(revision: original.revision)
      let changed = try RecipeReconciliation.applyingEditorChanges(
        from: draft.session, to: authored, trimChangedText: true)
      if changed == nil {
        if base == .current { return original.id }
        if base == .changed { throw RecipeOrganizationHistoryError.ineligible }
      }
      command = try library.prepareEditingSave(from: changed ?? authored, original: original,
        observedSelectionIDs: draft.observedSelectionIDs)
      // Preserve a deliberately authored concurrent branch without undo
      // admission. Never rebase a stale draft onto a newly observed Selection.
      draft.pendingHistoryScope = base == .current ? historyScope : nil
    } else {
      command = try prepareFirstPublication(draft)
      draft.pendingOrganization = try library.prepareOrganization(draft.organization, for: command)
    }
    draft.phase = .saving(command)
    return nil
  }
}
