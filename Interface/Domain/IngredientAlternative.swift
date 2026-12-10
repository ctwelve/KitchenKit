// Kitchen Memory
// Copyright © 2026 the Kitchen Memory contributors.
// SPDX-License-Identifier: MIT

/// A choose-one group within a Recipe. The ingredient ID identifies the option.
/// No preferred member means the author leaves the choice to the cook.
public struct IngredientAlternative: Codable, Equatable, Sendable {
  public typealias ID = StableIdentifier<IngredientAlternative>
  public let groupID: ID
  public let isDefault: Bool

  public init(groupID: ID, isDefault: Bool = false) {
    self.groupID = groupID
    self.isDefault = isDefault
  }
}
