// Kitchen Memory
// Copyright © 2026 the Kitchen Memory contributors.
// SPDX-License-Identifier: MIT

import CoreData
import Foundation

/// Revision-owned private bytes. No relationships or cascading deletion.
@objc(RecipeImagePayloadRecord)
final class RecipeImagePayloadRecord: NSManagedObject, KitchenManagedRecord {
  @NSManaged var revisionID: UUID
  @NSManaged var mediaID: UUID
  @NSManaged var imageData: Data?

  convenience init(revisionID: UUID, mediaID: UUID, imageData: Data) {
    self.init(entity: Self.recordEntity, insertInto: nil)
    self.revisionID = revisionID
    self.mediaID = mediaID
    self.imageData = imageData
  }
}
