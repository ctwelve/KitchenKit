// Kitchen Memory
// Copyright © 2026 the Kitchen Memory contributors.
// SPDX-License-Identifier: MIT

/// Kitchen-scoped, append-only evidence storage. Reads do not assert remote completeness.
@MainActor
public protocol PlannedCookRepository: AnyObject {
  /// Appends evidence, coalescing exact retries and rejecting changed reuse of an operation ID.
  func append(_ operation: PlannedCookOperation, in kitchenID: Kitchen.ID) throws
  /// Atomically accepts a local Start and its Plan link without relying on remote delivery order.
  func appendStart(_ operation: PlannedCookOperation, root: CookingSessionRootEvidence, in kitchenID: Kitchen.ID) throws
  /// Reads retained evidence for one Plan, including evidence awaiting its dependencies.
  func operations(for planID: PlannedCook.ID, in kitchenID: Kitchen.ID) throws -> [PlannedCookOperation]
  /// Reads retained evidence grouped by stable Plan identity.
  func operations(in kitchenID: Kitchen.ID) throws -> [PlannedCook.ID: [PlannedCookOperation]]
}
