// Kitchen Memory
// Copyright © 2026 the Kitchen Memory contributors.
// SPDX-License-Identifier: MIT

import CoreData
import Foundation

/// The independently synchronized private payload. Photo Facts carry its logical reference.
@objc(SessionPhotoPayloadRecord)
final class SessionPhotoPayloadRecord: NSManagedObject, KitchenManagedRecord {
  @NSManaged var kitchenID: UUID
  @NSManaged var sessionID: UUID
  @NSManaged var photoID: UUID
  @NSManaged var digest: Data
  @NSManaged var jpeg: Data?

  convenience init(_ evidence: SessionPhotoPayloadEvidence) {
    self.init(entity: Self.recordEntity, insertInto: nil)
    kitchenID = evidence.kitchenID.rawValue
    sessionID = evidence.sessionID.rawValue
    photoID = evidence.photoID.rawValue
    digest = evidence.digest
    jpeg = evidence.jpeg
  }
}
