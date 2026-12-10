// Kitchen Memory
// Copyright © 2026 the Kitchen Memory contributors.
// SPDX-License-Identifier: MIT

import Foundation
@testable import KitchenKit
import XCTest

@MainActor
final class RecipeDeliveredImportIdentityTests: XCTestCase {
  func testLegacyReceiptsRecognizeTheirOriginalRequest() throws {
    let fixture = try DeliveredImportFixture.make()
    let directory = fixture.store.url.deletingLastPathComponent()
    defer { try? FileManager.default.removeItem(at: directory) }
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    // Version 1 receipts using the earlier app-owned fingerprint, after candidate disposal.
    try Data("""
      {"version":1,"drafts":[],"deliveries":[
        {"id":"EEEEEEEE-EEEE-EEEE-EEEE-EEEEEEEEEEEE","draftIDs":["11111111-1111-1111-1111-111111111111"],
         "fingerprint":"8c7b3fdccf36f2d07c8556839fd2f8dac89cab55f9750926a991585e22df65fa"},
        {"id":"FFFFFFFF-FFFF-FFFF-FFFF-FFFFFFFFFFFF","draftIDs":["22222222-2222-2222-2222-222222222222"],
         "fingerprint":"848c2b4473e5d8a73896d388dcb6b7c4a2ad2b0b46b7bc808b657f480bc9a3bb"}
      ]}
      """.utf8).write(to: fixture.store.url)
    let url = try XCTUnwrap(URL(string: "https://example.com/soup?portion=2"))
    let folder = Folder.ID(rawValue: try XCTUnwrap(UUID(uuidString: "AAAAAAAA-AAAA-AAAA-AAAA-AAAAAAAAAAAA")))
    let tagA = Tag.ID(rawValue: try XCTUnwrap(UUID(uuidString: "BBBBBBBB-BBBB-BBBB-BBBB-BBBBBBBBBBBB")))
    let tagB = Tag.ID(rawValue: try XCTUnwrap(UUID(uuidString: "CCCCCCCC-CCCC-CCCC-CCCC-CCCCCCCCCCCC")))
    let drafts = RecipeDrafts(library: fixture.library, store: fixture.store)
    let candidate = RecipeImportOption(id: .init(blockIndex: 0, objectIndex: 0),
      draft: RecipeDraft(title: "Soup"), concerns: [])
    for (uuid, origin) in [
      ("EEEEEEEE-EEEE-EEEE-EEEE-EEEEEEEEEEEE", RecipeURLImportRequest.Origin.shortcut),
      ("FFFFFFFF-FFFF-FFFF-FFFF-FFFFFFFFFFFF", .safari),
    ] {
      let id = try XCTUnwrap(UUID(uuidString: uuid))
      let request = RecipeURLImportRequest(id: id, url: url, automaticSave: true,
        organization: .init(folderID: folder, tagIDs: [tagB, tagA]), origin: origin)
      let existing = try XCTUnwrap(drafts.deliveredImport(request))
      XCTAssertEqual(existing.id, id)
      XCTAssertEqual(try drafts.retainDeliveredImport(request, options: [candidate]).draftIDs, existing.draftIDs)
    }
    XCTAssertTrue(drafts.drafts.isEmpty)
  }

  func testRequestRequiresTheSameInputsAndIgnoresTagOrderAcrossRelaunch() throws {
    let fixture = try DeliveredImportFixture.make()
    defer { try? FileManager.default.removeItem(at: fixture.store.url.deletingLastPathComponent()) }
    let id = UUID()
    let url = try XCTUnwrap(URL(string: "https://example.com/soup"))
    let folder = Folder.ID()
    let tagA = Tag.ID()
    let tagB = Tag.ID()
    let organization = PendingRecipeOrganization(folderID: folder, tagIDs: [tagA, tagB])
    let request = RecipeURLImportRequest(id: id, url: url, automaticSave: true, organization: organization)
    let same = RecipeURLImportRequest(id: id, url: url, automaticSave: true,
      organization: .init(folderID: folder, tagIDs: [tagB, tagA]))
    let differentURL = try XCTUnwrap(URL(string: "https://example.com/stew"))
    let changes = [
      RecipeURLImportRequest(id: id, url: differentURL, automaticSave: true, organization: organization),
      RecipeURLImportRequest(id: id, url: url, automaticSave: false, organization: organization),
      RecipeURLImportRequest(id: id, url: url, automaticSave: true,
        organization: .init(folderID: Folder.ID(), tagIDs: [tagA, tagB])),
      RecipeURLImportRequest(id: id, url: url, automaticSave: true,
        organization: .init(folderID: folder, tagIDs: [tagA])),
      RecipeURLImportRequest(id: id, url: url, automaticSave: true, organization: organization, origin: .safari),
    ]

    XCTAssertEqual(request, same)
    let candidate = RecipeImportOption(id: .init(blockIndex: 0, objectIndex: 0),
      draft: RecipeDraft(title: "Soup", ingredientLines: ["water"], instructionLines: ["Simmer"]), concerns: [])
    let first = RecipeDrafts(library: fixture.library, store: fixture.store)
    let retained = try first.retainDeliveredImport(request, options: [candidate])
    let reopened = RecipeDrafts(library: fixture.library, store: fixture.store)
    for drafts in [first, reopened] {
      XCTAssertEqual(try drafts.retainDeliveredImport(same, options: []).draftIDs, retained.draftIDs)
      for changed in changes {
        XCTAssertNotEqual(request, changed)
        XCTAssertThrowsError(try drafts.deliveredImport(changed)) {
          XCTAssertEqual($0 as? RecipeImportDelivery.Failure, .conflictingRequest)
        }
        XCTAssertThrowsError(try drafts.publishDeliveredImport(changed)) {
          XCTAssertEqual($0 as? RecipeImportDelivery.Failure, .conflictingRequest)
        }
      }
      XCTAssertEqual(drafts.drafts.map(\.id), retained.draftIDs)
    }
    XCTAssertTrue(try fixture.library.load().recipes.isEmpty)
  }
}
