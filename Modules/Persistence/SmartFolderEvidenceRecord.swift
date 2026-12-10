// Kitchen Memory
// Copyright © 2026 the Kitchen Memory contributors.
// SPDX-License-Identifier: MIT

import CryptoKit
import CoreData
import Foundation

@objc(SmartFolderEvidenceRecord)
final class SmartFolderEvidenceRecord: NSManagedObject, KitchenManagedRecord {
  @NSManaged var id: UUID
  @NSManaged var folderID: UUID
  @NSManaged var kitchenID: UUID
  @NSManaged var formatVersion: Int
  @NSManaged var payload: Data
  @NSManaged var digest: Data

  convenience init(_ operation: SmartFolderOperation, in kitchenID: Kitchen.ID) throws {
    self.init(entity: Self.recordEntity, insertInto: nil)
    self.id = operation.id.rawValue
    self.folderID = operation.folderID.rawValue
    self.kitchenID = kitchenID.rawValue
    payload = try OrganizationCoding.encode(operation)
    digest = Data(SHA256.hash(data: payload))
  }

  func operation() throws -> SmartFolderOperation {
    guard formatVersion == 1, digest == Data(SHA256.hash(data: payload)) else {
      throw SmartFolderError.invalidEvidence
    }
    let result = try JSONDecoder().decode(SmartFolderOperation.self, from: payload)
    guard result.id.rawValue == id, result.folderID.rawValue == folderID else {
      throw SmartFolderError.invalidEvidence
    }
    return result
  }
}
