// Kitchen Memory
// Copyright © 2026 the Kitchen Memory contributors.
// SPDX-License-Identifier: MIT

import Foundation
import KitchenKit
import XCTest

@MainActor
final class SessionScaleHydrationBoundaryTests: XCTestCase {
  func testIncomingScaleCannotChooseAnAlternativeOutsideTheCapturedRecipe() throws {
    let fixture = try ProgressHistoryFixture()
    defer { fixture.base.removeFiles() }
    let scale = try XCTUnwrap(fixture.session().workingScale)
      .replacingAlternativeSelections(with: [.init(groupID: .init(), optionID: nil)])
    let payload = try SessionFactPayloadCodec.encode(.workingScale(scale))
    let heads = CausalHeadsCodec.encode([fixture.id.rawValue])
    let incoming = SessionFactEvidence(id: .init(), sessionID: fixture.id, kitchenID: fixture.base.kitchenID,
      kind: SessionFact.Kind.workingScale.rawValue, targetSnapshotElementID: nil, authoredAt: Date(),
      causalHeadsFormatVersion: heads.formatVersion, causalHeadsData: heads.data,
      payloadFormatVersion: payload.formatVersion, payloadData: payload.data, payloadDigest: payload.digest)
    try fixture.repository.append(.activity(incoming))
    guard case let .recovery(recovery) = try fixture.repository.session(id: fixture.id) else {
      XCTFail("An unknown choice group cannot be silently converted to an undecided Session")
      return
    }
    XCTAssertEqual(recovery.reasons, [.invalidFact])
    XCTAssertEqual(try fixture.repository.evidence(id: fixture.id)?.facts, [incoming])
  }
}
