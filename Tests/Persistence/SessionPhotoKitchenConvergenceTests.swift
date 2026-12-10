// Kitchen Memory
// Copyright © 2026 the Kitchen Memory contributors.
// SPDX-License-Identifier: MIT

import Foundation
import KitchenKit
import XCTest

@MainActor
final class SessionPhotoKitchenConvergenceTests: XCTestCase {
  func testAcceptedPhotoBytesFollowSameOwnerKitchenConvergence() throws {
    let fixture = try ProgressHistoryFixture()
    defer { fixture.base.removeFiles() }
    let owner = KitchenOwner.ID(rawValue: "convergence-fixture")
    let source = Kitchen(id: fixture.base.kitchenID, ownerID: owner, name: "Home")
    try fixture.base.recipes.convergeKitchens(into: source, ownedBy: owner)
    let input = try SessionPhotoInput(jpeg: makeSessionPhotoJPEGFixture(), caption: "The finished soup")
    _ = try fixture.sessions.attachPhotos([input],
      intention: .init(id: .init(), sessionID: fixture.id, authoredAt: Date()))
    let destination = Kitchen(id: KitchenBootstrapService.personalKitchenID, ownerID: owner, name: "Home")

    try fixture.base.recipes.convergeKitchens(into: destination, ownedBy: owner)
    let repository = CoreDataCookingSessionRepository(modelContainer: fixture.base.container)
    let sessions = CookingSessions(kitchenID: destination.id, recipeRepository: fixture.base.recipes,
      sessionRepository: repository)

    guard case let .session(restored)? = try sessions.session(id: fixture.id) else {
      XCTFail("The complete Session must follow its Kitchen")
      return
    }
    XCTAssertEqual(restored.photos, [input.photo])
    XCTAssertEqual(try sessions.photoBytes(input.photo, sessionID: fixture.id), input.jpeg)
  }
}
