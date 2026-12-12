// Kitchen Memory
// Copyright © 2026 the Kitchen Memory contributors.
// SPDX-License-Identifier: MIT

import Foundation
import UndoKit

@MainActor
extension RecipeOrganizationHistory {
  /// Completes the cross-store handoff after UndoKit finalizes the first receipt.
  /// Both the domain receipt and the adopted outcome are checked on reopen.
  func finishSessionDispositionBoundary() async throws -> HistorySubmissionResult? {
    guard let session, let host, let operation, session.status.phase == .ready, host.pending == nil,
          let receipt = try host.sessionDispositionBoundary() else { return nil }
    guard let change = receipt.delivery.change.sessionDisposition,
          let repository = repository as? any SessionHistoryRepository,
          try repository.historyReceipt(for: receipt.delivery.token.value, in: host.scope) == receipt,
          var generation = session.snapshot.generation else { throw RecipeOrganizationHistoryError.invalidEvidence }
    if generation == receipt.delivery.token.generation {
      generation = try session.advanced.clearHistory(adopting: HistoryPayload(
        family: "kitchenmemory.recipe-organization.baseline", data: Data("session-disposition".utf8)))
    }
    if try repository.historyHasAdoptedDisposition(receipt, generation: generation, in: host.scope) {
      try host.clearSessionDispositionBoundary()
      return nil
    }
    let adoption = RecipeOrganizationHistoryChange(sessionDisposition: change.adopting(receipt))
    let result = await (try session.commands(for: operation)).submit(adoption)
    switch result {
    case .accepted, .rejected:
      try host.clearSessionDispositionBoundary()
    case .noChange, .unexecuted, .failed, .unresolved:
      break
    }
    return result
  }
}

@MainActor
extension OrganizationHistoryHost {
  static func sessionDispositionURL(for historyURL: URL) -> URL {
    historyURL.appendingPathExtension("session-disposition.json")
  }

  private var sessionDispositionURL: URL {
    Self.sessionDispositionURL(for: pendingURL.deletingPathExtension().deletingPathExtension())
  }

  static func readSessionDispositionBoundary(at url: URL, scope: RecipeOrganizationHistoryScope)
    throws -> RecipeOrganizationHistoryReceipt? {
    let data: Data
    do { data = try Data(contentsOf: url) } catch let error as CocoaError
      where [.fileReadNoSuchFile, .fileNoSuchFile].contains(error.code) { return nil }
    let marker = try JSONDecoder().decode(SessionDispositionBoundary.self, from: data)
    guard marker.version == 1, marker.receipt.delivery.scope == scope,
          marker.receipt.delivery.token.scope == scope.identity,
          marker.receipt.delivery.change.sessionDisposition?.stage == .boundary else {
      throw RecipeOrganizationHistoryError.invalidEvidence
    }
    return marker.receipt
  }

  func sessionDispositionBoundary() throws -> RecipeOrganizationHistoryReceipt? {
    try Self.readSessionDispositionBoundary(at: sessionDispositionURL, scope: scope)
  }

  func retainSessionDispositionBoundary(_ receipt: RecipeOrganizationHistoryReceipt) throws {
    guard receipt.delivery.change.sessionDisposition?.stage == .boundary else { return }
    if let existing = try sessionDispositionBoundary() {
      guard existing == receipt else { throw RecipeOrganizationHistoryError.invalidEvidence }
    } else {
      let marker = SessionDispositionBoundary(version: 1, receipt: receipt)
      try OrganizationCoding.encode(marker).write(to: sessionDispositionURL, options: .atomic)
    }
  }

  func clearSessionDispositionBoundary() throws {
    do { try FileManager.default.removeItem(at: sessionDispositionURL) } catch let error as CocoaError
      where [.fileReadNoSuchFile, .fileNoSuchFile].contains(error.code) { return }
  }
}

private struct SessionDispositionBoundary: Codable {
  let version: Int
  let receipt: RecipeOrganizationHistoryReceipt
}
