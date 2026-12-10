// Kitchen Memory
// Copyright © 2026 the Kitchen Memory contributors.
// SPDX-License-Identifier: MIT

/// Admission to dispatch durable work for a logical Kitchen owner. Temporary
/// refusal waits for direct owner proof; retirement ends that wait.
@MainActor
public struct HistoryOwnerAdmission {
  private struct Scope {
    let check: @MainActor () -> Bool
    let wait: @MainActor () async -> Bool
  }

  private let scope: Scope?

  public init(isAdmitted: @escaping @MainActor () -> Bool,
              waitForAdmission: @escaping @MainActor () async -> Bool) {
    scope = Scope(check: isAdmitted, wait: waitForAdmission)
  }

  private init() { scope = nil }

  public var isAdmitted: Bool { scope?.check() ?? true }

  /// Returns false when the task is cancelled or its logical scope is retired.
  public func waitUntilAdmitted() async -> Bool {
    guard let scope else { return !Task.isCancelled }
    while !Task.isCancelled {
      if scope.check() { return true }
      guard await scope.wait() else { return false }
    }
    return false
  }

  static let unrestricted = Self()

  /// The final check and synchronous preparation/dispatch share one actor turn.
  func perform<Value>(_ operation: () throws -> Value) async rethrows -> Value? {
    while await waitUntilAdmitted() {
      if isAdmitted, !Task.isCancelled { return try operation() }
    }
    return nil
  }
}
