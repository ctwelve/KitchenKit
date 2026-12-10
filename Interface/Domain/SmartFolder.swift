// Kitchen Memory
// Copyright © 2026 the Kitchen Memory contributors.
// SPDX-License-Identifier: MIT

import Foundation

/// A versioned live query. Persisted criteria never depend on local UI visibility.
public struct SmartFolderQuery: Codable, Equatable, Sendable {
  public enum Location: Codable, Hashable, Sendable {
    case all
    case unfiled
    case folder(Folder.ID)
  }

  public enum Resolution: Equatable, Sendable {
    case resolved
    case unsupportedVersion
    case missingFolder
    case missingTags
  }

  public private(set) var version: Int
  public private(set) var localeIdentifier: String
  public var text: String
  public var location: Location
  public var tagIDs: [Tag.ID]
  public var untagged: Bool
  private let unsupportedCriteria: [String: OpaqueCriterion]?

  public init(filter: RecipeOrganizationFilter = .init(), locale: Locale) {
    version = 1
    localeIdentifier = locale.identifier(.bcp47)
    text = filter.search
    location = switch filter.location {
    case .all: .all
    case .unfiled: .unfiled
    case let .folder(id): .folder(id)
    }
    tagIDs = filter.tagIDs.sorted { $0.rawValue.uuidString < $1.rawValue.uuidString }
    untagged = filter.untagged
    unsupportedCriteria = nil
  }

  /// Copies this query into a new search, whose locale belongs to its creation.
  public func forNewFolder(locale: Locale) -> Self {
    guard unsupportedCriteria == nil else { return self }
    var query = self
    query.localeIdentifier = locale.identifier(.bcp47)
    return query
  }

  public func resolution(in organization: RecipeOrganization) -> Resolution {
    guard version == 1, !localeIdentifier.isEmpty else { return .unsupportedVersion }
    if case let .folder(id) = location, organization.folders.canonicalFolderID(for: id) == nil {
      return .missingFolder
    }
    return tagIDs.allSatisfy { organization.tags.canonicalTagID(for: $0) != nil } ? .resolved : .missingTags
  }

  /// Nil is an unresolved query, distinct from an empty successful result.
  public func matches(_ recipes: [StoredRecipe], organization: RecipeOrganization) -> [StoredRecipe]? {
    guard resolution(in: organization) == .resolved else { return nil }
    var filter = RecipeOrganizationFilter()
    filter.location = switch location {
    case .all: .all
    case .unfiled: .unfiled
    case let .folder(id): .folder(id)
    }
    filter.search = text
    filter.tagIDs = Set(tagIDs)
    filter.untagged = untagged
    return filter.apply(to: recipes, organization: organization, foldersEnabled: true, tagsEnabled: true,
                        locale: Locale(identifier: localeIdentifier))
  }
}

extension SmartFolderQuery {
  private enum CodingKeys: String, CodingKey {
    case version, localeIdentifier, text, location, tagIDs, untagged
  }

  public init(from decoder: any Decoder) throws {
    let values = try decoder.container(keyedBy: CodingKeys.self)
    version = try values.decode(Int.self, forKey: .version)
    // Future criteria can change shape. Keep the operative choice at this causal head,
    // but never evaluate it or discard the criteria that distinguish competing choices.
    if version != 1 {
      unsupportedCriteria = try decoder.singleValueContainer().decode([String: OpaqueCriterion].self)
      localeIdentifier = ""
      text = ""
      location = .all
      tagIDs = []
      untagged = false
      return
    }
    unsupportedCriteria = nil
    localeIdentifier = try values.decode(String.self, forKey: .localeIdentifier)
    text = try values.decode(String.self, forKey: .text)
    location = try values.decode(Location.self, forKey: .location)
    tagIDs = try values.decode([Tag.ID].self, forKey: .tagIDs)
    untagged = try values.decode(Bool.self, forKey: .untagged)
  }

  public func encode(to encoder: any Encoder) throws {
    if let unsupportedCriteria {
      var container = encoder.singleValueContainer()
      try container.encode(unsupportedCriteria)
      return
    }
    var values = encoder.container(keyedBy: CodingKeys.self)
    try values.encode(version, forKey: .version)
    try values.encode(localeIdentifier, forKey: .localeIdentifier)
    try values.encode(text, forKey: .text)
    try values.encode(location, forKey: .location)
    try values.encode(tagIDs, forKey: .tagIDs)
    try values.encode(untagged, forKey: .untagged)
  }

  private enum OpaqueCriterion: Codable, Equatable, Sendable {
    case null
    case boolean(Bool)
    case number(Decimal)
    case string(String)
    case array([Self])
    case object([String: Self])

    init(from decoder: any Decoder) throws {
      let value = try decoder.singleValueContainer()
      if value.decodeNil() {
        self = .null
      } else if let boolean = try? value.decode(Bool.self) {
        self = .boolean(boolean)
      } else if let number = try? value.decode(Decimal.self) {
        self = .number(number)
      } else if let string = try? value.decode(String.self) {
        self = .string(string)
      } else if let array = try? value.decode([Self].self) {
        self = .array(array)
      } else {
        try self = .object(value.decode([String: Self].self))
      }
    }

    func encode(to encoder: any Encoder) throws {
      var container = encoder.singleValueContainer()
      switch self {
      case .null: try container.encodeNil()
      case let .boolean(value): try container.encode(value)
      case let .number(value): try container.encode(value)
      case let .string(value): try container.encode(value)
      case let .array(value): try container.encode(value)
      case let .object(value): try container.encode(value)
      }
    }
  }
}

/// A name and live query, without memberships or Recipe authority of its own.
public struct SmartFolderDefinition: Codable, Equatable, Sendable {
  public let name: String
  public let query: SmartFolderQuery

  public init(name: String, query: SmartFolderQuery) throws {
    self.name = try OrganizationName(name).value
    self.query = query
  }
}

/// One stable saved search with all distinct, currently observed competing definitions.
public struct SmartFolder: Equatable, Identifiable, Sendable {
  public typealias ID = StableIdentifier<SmartFolder>
  public let id: ID
  public let frontier: [SmartFolderOperation.ID]
  public let variants: [SmartFolderOperation.Choice]
  public let evidenceIncomplete: Bool

  public var definition: SmartFolderDefinition? {
    guard !evidenceIncomplete, variants.count == 1, case .definition(let result) = variants[0] else { return nil }
    return result
  }
}

/// One append-only definition choice with the precise observed causal frontier.
public struct SmartFolderOperation: Codable, Equatable, Sendable {
  public typealias ID = StableIdentifier<SmartFolderOperation>

  public enum Choice: Codable, Equatable, Sendable {
    case definition(SmartFolderDefinition)
    case deleted
  }

  struct History: Codable, Equatable, Sendable {
    let group: UUID
    let timeline: UUID
    let forward: Bool
    var member: UUID?
    var anchor: ID?
  }

  public let id: ID
  public let folderID: SmartFolder.ID
  public let parents: [ID]
  public let choices: [Choice]
  let history: History?

  public init(id: ID = ID(), folderID: SmartFolder.ID, parents: [ID], choice: Choice) {
    self.init(id: id, folderID: folderID, parents: parents, choices: [choice], history: nil)
  }

  init(id: ID, folderID: SmartFolder.ID, parents: [ID], choices: [Choice], history: History?) {
    self.id = id
    self.folderID = folderID
    self.parents = parents
    self.choices = choices
    self.history = history
  }
}

/// Failures validating Smart Folder evidence or applying an edit.
public enum SmartFolderError: Error, Equatable, Sendable {
  case invalidEvidence
  case operationCollision
  case notEditable
  case stale
}
