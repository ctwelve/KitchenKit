// Kitchen Memory
// Copyright © 2026 the Kitchen Memory contributors.
// SPDX-License-Identifier: MIT

@MainActor
public protocol SmartFolderRepository: AnyObject {
  func append(_ operation: SmartFolderOperation, in kitchenID: Kitchen.ID) throws
  /// Reads one scoped immutable receipt, coalescing physically duplicated matching rows.
  func operation(id: SmartFolderOperation.ID, in kitchenID: Kitchen.ID) throws -> SmartFolderOperation?
  func operations(in kitchenID: Kitchen.ID) throws -> [SmartFolder.ID: [SmartFolderOperation]]
  func operations(for id: SmartFolder.ID, in kitchenID: Kitchen.ID) throws -> [SmartFolderOperation]
}
