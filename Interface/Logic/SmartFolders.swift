// Kitchen Memory
// Copyright © 2026 the Kitchen Memory contributors.
// SPDX-License-Identifier: MIT

import Foundation

/// Smart Folder edits freeze the frontier the person actually inspected.
public struct SmartFolderCommand: Codable, Sendable {
  public enum Action: String, Codable, Sendable {
    case create, rename, update, delete
  }

  let id: SmartFolder.ID
  let frontier: [SmartFolderOperation.ID]
  let choice: SmartFolderOperation.Choice
  public let action: Action

  public static func create(_ id: SmartFolder.ID, _ definition: SmartFolderDefinition) -> Self {
    .init(id: id, frontier: [], choice: .definition(definition), action: .create)
  }

  public static func update(_ folder: SmartFolder, to definition: SmartFolderDefinition) -> Self {
    .init(id: folder.id, frontier: folder.frontier, choice: .definition(definition), action: .update)
  }

  public static func rename(_ folder: SmartFolder, to name: String) throws -> Self {
    guard let current = folder.definition else { throw SmartFolderError.notEditable }
    let definition = try SmartFolderDefinition(name: name, query: current.query)
    return .init(id: folder.id, frontier: folder.frontier, choice: .definition(definition), action: .rename)
  }

  public static func delete(_ folder: SmartFolder) -> Self {
    .init(id: folder.id, frontier: folder.frontier, choice: .deleted, action: .delete)
  }
}

/// Shared app and history boundary. It does not read or mutate Recipe membership.
@MainActor
public final class SmartFolders {
  let kitchenID: Kitchen.ID
  let repository: any SmartFolderRepository

  public init(kitchenID: Kitchen.ID, repository: any SmartFolderRepository) {
    self.kitchenID = kitchenID
    self.repository = repository
  }

  public func load() throws -> [SmartFolder] {
    try repository.operations(in: kitchenID).map { id, operations in
      try SmartFolderEvidence(id: id, operations: operations).folder
    }.filter { $0.variants != [.deleted] || $0.evidenceIncomplete }
      .sorted { $0.id.rawValue.uuidString < $1.id.rawValue.uuidString }
  }

  @discardableResult
  public func perform(_ command: SmartFolderCommand, operationID: SmartFolderOperation.ID = .init()) throws -> Bool {
    let values = try repository.operations(for: command.id, in: kitchenID)
    if let existing = values.first(where: { $0.id == operationID }) {
      let retry = SmartFolderOperation(id: operationID, folderID: command.id,
        parents: command.frontier, choice: command.choice)
      guard existing == retry else { throw SmartFolderError.operationCollision }
      return true
    }
    guard let change = try prepare(command, id: operationID, history: nil, retained: values) else {
      return false
    }
    try repository.append(change.operation, in: kitchenID)
    return true
  }

  /// Keep the operation and the exact projection it supersedes together through delivery.
  struct PreparedChange {
    let operation: SmartFolderOperation
    let prior: SmartFolder

    var before: [SmartFolderOperation.Choice] {
      if prior.frontier.isEmpty { return [.deleted] }
      return prior.variants
    }
  }

  func prepare(_ command: SmartFolderCommand, id: SmartFolderOperation.ID, history: SmartFolderOperation.History?,
               retained: [SmartFolderOperation]) throws -> PreparedChange? {
    let projection = try SmartFolderEvidence(id: command.id, operations: retained)
    let folder = projection.folder
    guard !folder.evidenceIncomplete, command.frontier == folder.frontier,
          (command.action == .create) == retained.isEmpty else { throw SmartFolderError.stale }
    guard folder.variants != [command.choice], folder.variants != [.deleted] else { return nil }
    let operation = SmartFolderOperation(id: id, folderID: command.id, parents: command.frontier,
                                         choices: [command.choice], history: history)
    return PreparedChange(operation: operation, prior: folder)
  }
}
