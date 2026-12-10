// Kitchen Memory
// Copyright © 2026 the Kitchen Memory contributors.
// SPDX-License-Identifier: MIT

import Foundation

public extension RecipeDrafts {
  /// The retained scene identity needed to reconcile a tracked publication.
  func pendingPublicationScope(for id: UUID) -> RecipeOrganizationHistoryScope? {
    drafts.first { $0.id == id }?.pendingHistoryScope
  }

  /// Completes local cleanup of a receipt-proven Save from a scene the caller
  /// has durably retired. It does not submit a Save or transfer a history group.
  func finishSaveFromRetiredScene(_ id: UUID, history: RecipeOrganizationHistory,
                                  retiredScope: RecipeOrganizationHistoryScope) -> Publication? {
    guard let draft = publicationDraft(id), draft.pendingHistoryScope == retiredScope,
          let command = draft.pendingSave else { return nil }
    do {
      guard try history.proveSaveAcceptedInRetiredScope(command, retiredScope: retiredScope) else {
        throw RecipeOrganizationHistoryError.ineligible
      }
      return Publication(recipeID: command.recipe.id, removedDraft: remove(id))
    } catch {
      markPublicationFailure()
      return nil
    }
  }
}
