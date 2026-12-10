// Kitchen Memory
// Copyright © 2026 the Kitchen Memory contributors.
// SPDX-License-Identifier: MIT

import Foundation
@testable import KitchenKit
import XCTest

final class CompiledModelLoadingTests: XCTestCase {
  func testMissingFrameworkResourceFailsBeforeOpeningAStore() {
    XCTAssertThrowsError(try KitchenMemorySchema.loadModel(from: nil)) { error in
      XCTAssertEqual(error as? KitchenMemorySchemaError, .modelUnavailable)
    }
  }
}
