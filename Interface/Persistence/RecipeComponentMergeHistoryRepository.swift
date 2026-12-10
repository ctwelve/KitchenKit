// Kitchen Memory
// Copyright © 2026 the Kitchen Memory contributors.
// SPDX-License-Identifier: MIT

@MainActor
public protocol RecipeComponentMergeHistoryRepository: RecipeOrganizationHistoryRepository {
  func previewComponentMerge(_ component: Recipe.ID, in scope: RecipeOrganizationHistoryScope)
    throws -> RecipeComponentMergePreview
}
