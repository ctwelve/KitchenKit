// Kitchen Memory
// Copyright © 2026 the Kitchen Memory contributors.
// SPDX-License-Identifier: MIT

import Foundation
import KitchenKit
import Testing

@MainActor
struct RecipeComponentImportTests {
  @Test func onlyExplicitTypedLinksFromTheSelectedCandidateBecomeIdleProposals() throws {
    let page = try #require(URL(string: "https://example.com/recipes/pizza"))
    let expected = try #require(URL(string: "https://example.com/recipes/sauce"))
    let raw = #"""
    {"@graph":[
      {"@type":"Recipe","name":"Unselected","hasPart":{"@type":"Recipe","url":"https://other.example/sauce"}},
      {"@type":"Recipe","name":"Pizza","unknownField":{"original":"1  slight  pinch"},
       "recipeIngredient":["See https://other.example/not-a-component"],
       "hasPart":[
         {"@type":"Recipe","url":"sauce","name":"Sauce"},
         {"@type":"https://schema.org/Recipe","@id":"sauce"},
         {"@type":"WebPage","url":"https://example.net/related"},
         {"url":"https://example.net/untyped-object"},
         "https://example.net/untagged",
         {"@type":"Recipe","@id":"#embedded"},
         {"@type":"Recipe","url":"http://example.net/insecure"},
         {"@type":"Recipe","url":"https://password@example.net/credentials"},
         {"@type":"Recipe","url":"https://127.0.0.1/private"},
         {"@type":"Recipe","url":"file:///private/local"}
       ]}
    ]}
    """#
    let option = try #require(try RecipeImportService.documentOptions(
      from: Data(raw.utf8), sourceURL: page, format: .jsonLD).first { $0.draft.title == "Pizza" })

    let capture = try #require(option.draft.sourceCapture)
    let proposals = RecipeEditSession(draft: option.draft).importedComponentProposals
    #expect(proposals.map(\.id) == [expected])
    #expect(proposals.map(\.url) == [expected])
    #expect(proposals.map(\.title) == ["Sauce"])
    #expect(capture.payload == Data(raw.utf8))
    #expect(option.draft.components.isEmpty)

    let proposal = try #require(proposals.first)
    var review = RecipeImportSession(proposedURL: proposal.url)
    #expect(review.normalizedURL == expected)
    #expect(!review.isLoading)
    #expect(review.candidates.isEmpty)
    #expect(review.beginImport() == expected)
    #expect(review.isLoading)
  }

  @Test func acceptingAndReopeningTheParentDraftDoesNotWriteADependency() throws {
    let source = try #require(URL(string: "https://example.com/pizza"))
    let raw = Data(#"""
    {"@type":"Recipe","name":"Pizza","hasPart":{"@type":"Recipe","url":"/sauce","name":"Sauce"}}
    """#.utf8)
    let option = try #require(RecipeImportService.documentOptions(from: raw, sourceURL: source, format: .jsonLD).first)
    let container = try KitchenMemorySchema.makeContainer(inMemory: true)
    let repository = CoreDataRecipeRepository(modelContainer: container)
    let kitchen = Kitchen(name: "Home")
    try repository.save(kitchen)
    let library = RecipeLibrary(kitchenID: kitchen.id, repository: repository, samples: EmptyProposalSamples(),
      importer: RecipeImportService(), sampleFolderName: "Samples", sampleTagName: "Samples")
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    let store = FileRecipeEditingStore(url: directory.appendingPathComponent("Drafts.json"))
    let drafts = RecipeDrafts(library: library, store: store)
    try drafts.stage([option])
    let parent = try #require(drafts.review(option))
    #expect(drafts.accept(parent.id))

    let restored = RecipeDrafts(library: library, store: store)
    let reopened = try #require(restored.drafts.first)
    #expect(reopened.id == parent.id)
    #expect(reopened.session.importedComponentProposals.map(\.title) == ["Sauce"])
    #expect(reopened.session.components.isEmpty)
    #expect(try reopened.session.validatedDraft().sourceCapture?.payload == raw)
    #expect(try repository.recipes(in: kitchen.id).isEmpty)
  }

  @Test func proposalBoundsDoNotInventATitleOrImportLinksPastTheBudget() throws {
    let source = try #require(URL(string: "https://example.com/pizza"))
    let longTitle = String(repeating: "a", count: 1_025)
    let longURL = "/\(String(repeating: "a", count: RecipeImportSession.maximumURLBytes))"
    var references = [
      ["@type": ["Thing", "http://schema.org/Recipe"], "url": "/valid", "name": longTitle] as [String: Any],
      ["@type": "Recipe", "url": longURL],
    ]
    references += (2..<33).map { ["@type": "Recipe", "url": "/sauce-\($0)"] }
    let raw = try JSONSerialization.data(withJSONObject: [
      "@type": "Recipe",
      "name": "Pizza",
      "https://schema.org/hasPart": references,
    ])
    let options = try RecipeImportService.documentOptions(from: raw, sourceURL: source, format: .jsonLD)
    let proposal = try #require(options.first)
    let capture = try #require(proposal.draft.sourceCapture)
    let links = capture.componentImportProposals
    #expect(links.count == 31)
    #expect(links.first?.url.path == "/valid")
    #expect(links.first?.title == nil)
    #expect(links.last?.url.path == "/sauce-31")
    #expect(proposal.draft.components.isEmpty)
    #expect(capture.payload == raw)
  }

  @Test func aCaptureWithoutPartReferencesAndAManualDraftHaveNoProposals() throws {
    let source = try #require(URL(string: "https://example.com/pizza"))
    let raw = Data(#"{"@type":"Recipe","name":"Pizza","description":"See https://example.net/sauce"}"#.utf8)
    let options = try RecipeImportService.documentOptions(from: raw, sourceURL: source, format: .jsonLD)
    let option = try #require(options.first)
    #expect(RecipeEditSession(draft: option.draft).importedComponentProposals.isEmpty)
    #expect(RecipeEditSession(draft: .init(title: "Manual recipe")).importedComponentProposals.isEmpty)
  }

  @Test func aFullyQualifiedLegacyPropertyIsStillAnExplicitRecipeReference() throws {
    let source = try #require(URL(string: "https://example.com/pizza"))
    let raw = Data(#"""
    {"@type":"Recipe","name":"Pizza","http://schema.org/hasPart":{"@type":"Recipe","@id":"/sauce"}}
    """#.utf8)
    let options = try RecipeImportService.documentOptions(from: raw, sourceURL: source, format: .jsonLD)
    let option = try #require(options.first)
    let offers = RecipeEditSession(draft: option.draft).importedComponentProposals
    #expect(offers.map(\.id.path) == ["/sauce"])
    #expect(offers.first?.title == nil)
    #expect(option.draft.components.isEmpty)
  }

  @Test func oversizedOrUnrecognizedCaptureNeverOffersAProposal() throws {
    let page = try #require(URL(string: "https://example.com/recipes/pizza"))
    let large = Data(repeating: 0x20, count: RecipeImportLimits().maximumInputBytes + 1)
    let oversized = RecipeSourceCapture(kind: .schemaOrgJSONLD, sourceURL: page, capturedAt: Date(),
      mediaType: "application/ld+json", payload: large,
      blockIndex: 0, objectIndex: 0)
    #expect(oversized.componentImportProposals.isEmpty)
    let nonRecipe = Data(#"{"@type":"WebPage","hasPart":{"@type":"Recipe"}}"#.utf8)
    let unrecognized = RecipeSourceCapture(kind: .schemaOrgJSONLD, sourceURL: page, capturedAt: Date(),
      mediaType: "application/ld+json", payload: nonRecipe,
      blockIndex: 0, objectIndex: 0)
    #expect(unrecognized.componentImportProposals.isEmpty)
  }
}

@MainActor
private struct EmptyProposalSamples: SampleRecipeProviding {
  func recipes(in kitchenID: Kitchen.ID) throws -> [StoredRecipe] { [] }
}
