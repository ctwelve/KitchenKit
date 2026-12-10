// Kitchen Memory
// Copyright © 2026 the Kitchen Memory contributors.
// SPDX-License-Identifier: MIT

import Foundation

extension RecipeDrafts {
  /// Attempts first Save for one unambiguous, complete candidate. Nil means review is required.
  ///
  /// Captures the candidate phase and target together before submitting the ordinary Save.
  /// An exact retry cannot create another Recipe, even across relaunch or draft cleanup.
  public func publishDeliveredImport(
    _ request: RecipeURLImportRequest, destination: RecipeImportDestination? = nil
  ) throws -> Recipe.ID? {
    guard var receipt = try deliveredImport(request), request.automaticSave,
          receipt.draftIDs.count == 1, let draftID = receipt.draftIDs.first else { return nil }
    if let target = receipt.recipeID {
      if let draft = drafts.first(where: { $0.id == draftID }), draft.pendingSave?.recipe.id == target {
        guard save(draftID) != nil else { throw RecipeImportDelivery.Failure.publicationFailed }
        return target
      }
      // An already-cleaned-up draft is never recreated. Deletion or loss of the
      // target must not be interpreted as permission to publish it again.
      guard try library.load().recipes.contains(where: { $0.id == target }) else { return nil }
      return target
    }
    guard let draft = drafts.first(where: { $0.id == draftID }), draft.isImportCandidate,
          let content = try? draft.session.validatedDraft(),
          isCompleteDelivery(content, concerns: draft.concerns) else { return nil }
    let command = try library.prepareSave(from: content, original: nil, observedSelectionIDs: [])
    let batch: RecipeOrganizationCommand?
    if let destination {
      let placement: RecipeImportPlacement
      (batch, placement) = try library.prepareImportOrganization(destination, for: command)
      receipt.placement = placement
      if case .suggestedFolder = destination { receipt.usedSuggestedFolder = true }
    } else {
      batch = try library.prepareOrganization(request.organization, for: command)
    }
    receipt.recipeID = command.recipe.id
    draft.pendingOrganization = batch
    draft.phase = .saving(command)
    importDeliveries[request.id] = receipt
    guard persist() else {
      receipt.recipeID = nil
      receipt.placement = nil
      receipt.usedSuggestedFolder = nil
      importDeliveries[request.id] = receipt
      draft.pendingOrganization = nil
      draft.phase = .importCandidate
      throw RecipeImportDelivery.Failure.storageUnavailable
    }
    guard let publication = save(draftID) else { throw RecipeImportDelivery.Failure.publicationFailed }
    return publication.recipeID
  }

  private func isCompleteDelivery(_ content: RecipeDraft, concerns: [RecipeImportConcern]) -> Bool {
    let incomplete = concerns.contains {
      $0 == .missingTitle || $0 == .missingIngredients || $0 == .missingInstructions
    }
    return !incomplete
      && content.ingredientSections.flatMap(\.ingredients).contains {
        !$0.originalText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
      }
      && content.instructionSections.flatMap(\.steps).contains {
        !$0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
      }
  }

}
