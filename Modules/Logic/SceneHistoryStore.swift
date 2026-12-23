// Kitchen Memory
// Copyright © 2026 the Kitchen Memory contributors.
// SPDX-License-Identifier: MIT

import Foundation
import UndoKit

/// Only the SQLite store moves. Pending domain deliveries, draft media and
/// scene discovery keep using the original logical URL.
@MainActor
struct SceneHistoryStore {
  let source: URL
  let scope: RecipeOrganizationHistoryScope
  let admission: HistoryOwnerAdmission

  private var destination: URL { source.appendingPathExtension("v2.sqlite") }
  private var marker: URL { source.appendingPathExtension("v2-active") }
  private var binding: Data { Data(scope.workingIdentity.uuidString.utf8) }

  func open(existing: Bool, using openSession: (URL, HistoryOpenMode) async -> HistorySession)
    async throws -> HistorySession {
    let files = FileManager.default
    if files.fileExists(atPath: marker.path) {
      guard try Data(contentsOf: marker) == binding, !files.fileExists(atPath: source.path) else {
        throw RecipeOrganizationHistoryError.invalidEvidence
      }
      return await openSession(destination, .existing)
    }

    // Publication can precede retirement. Only UndoKit can verify the provenance
    // of a partly completed handoff, even if the original database is already gone.
    let archive = source.appendingPathExtension("retired")
    if !files.fileExists(atPath: destination.path), !files.fileExists(atPath: archive.path) {
      let session = await openSession(source, existing ? .existing : .create)
      guard session.status.issue?.cause == .migrationRequired else { return session }
      await session.close()
      guard session.status.phase == .closed else { return session }
    }

    try requireOwner()
    try await HistoryStore.migrate(from: source, to: destination, workingIdentity: scope.workingIdentity)
    try requireOwner()
    return await openSession(destination, .existing)
  }

  private func requireOwner() throws {
    guard admission.isAdmitted else { throw RecipeOrganizationHistoryError.invalidScope }
  }

  /// Publish the choice only after the session and domain evidence have reopened.
  func confirm(_ session: HistorySession) throws {
    if session.configuration?.historyURL == destination.standardizedFileURL.resolvingSymlinksInPath(),
       !FileManager.default.fileExists(atPath: marker.path) {
      try requireOwner()
      try binding.write(to: marker, options: .atomic)
    }
  }
}
