// Kitchen Memory
// Copyright © 2026 the Kitchen Memory contributors.
// SPDX-License-Identifier: MIT

import Foundation
import KitchenKit
import XCTest

final class RecipeEquipmentTemperatureImportTests: XCTestCase {
  @MainActor
  func testExplicitToolsPackagesAndTemperaturesSurviveImportSaveAndCookingCapture() async throws {
    let url = try XCTUnwrap(URL(string: "https://example.com/recipe"))
    let options = try RecipeImportService.documentOptions(from: explicitRecipe, sourceURL: url, format: .jsonLD)
    let option = try XCTUnwrap(options.first)
    let equipment = try XCTUnwrap(option.draft.equipment)
    XCTAssertEqual(equipment.map(\.originalText), ["a large pan, any size", "mixing bowls", "small cups"])
    XCTAssertNil(equipment.first?.quantity)
    XCTAssertEqual(equipment[1].quantity?.lowerBound, .init(numerator: 2))
    XCTAssertEqual(equipment[2].quantity, .init(kind: .text, text: "a few"))
    let steps = option.draft.instructionSections.flatMap(\.steps)
    XCTAssertEqual(steps.map(\.text), [
      "Keep the first wording.", "Keep the second wording.", "Use warm to the touch, or check at 40 °C.",
      "Keep mismatched metadata in the source.", "Keep this amount unstructured.",
    ])
    let temperatures: [RecipeTemperature?] = [
      .init(value: .init(numerator: -11, denominator: 2), unit: .celsius),
      .init(value: .init(numerator: 350), unit: .fahrenheit), nil, nil, nil,
    ]
    XCTAssertEqual(steps.map(\.temperature), temperatures)
    let ingredient = try XCTUnwrap(option.draft.ingredientSections.first?.ingredients.first)
    XCTAssertEqual(ingredient.originalText, "2 cans (6-8 oz.) tomatoes")
    XCTAssertEqual(ingredient.quantity?.lowerBound, .init(numerator: 2))
    XCTAssertEqual(ingredient.package?.quantity, .init(kind: .range, lowerBound: .init(numerator: 6),
                                                        upperBound: .init(numerator: 8)))
    XCTAssertEqual(ingredient.package?.unitText, "oz.")

    let container = try KitchenMemorySchema.makeContainer(inMemory: true)
    let repository = CoreDataRecipeRepository(modelContainer: container)
    let kitchen = Kitchen(name: "Synthetic import")
    try repository.save(kitchen)
    let saved = try RecipeEditor(repository: repository).create(in: kitchen.id, from: option.draft)
    let reopened = CoreDataRecipeRepository(modelContainer: container)
    let revision = try XCTUnwrap(reopened.recipe(id: saved.id)).revision
    XCTAssertEqual(revision.equipment, equipment)
    XCTAssertEqual(revision.instructionSections.flatMap(\.steps).map(\.temperature), temperatures)
    XCTAssertEqual(revision.ingredientSections.first?.ingredients.first, ingredient)
    XCTAssertEqual(revision.sourceCapture, option.draft.sourceCapture)

    let cooking = CookingSessions(kitchenID: kitchen.id, recipeRepository: reopened,
                                 sessionRepository: InMemoryCookingSessionRepository())
    let intention = StartCookingSessionIntention(
      sessionID: .init(), recipeID: saved.id, recipeRevisionID: revision.id, startedAt: Date()
    )
    guard case let .accepted(session) = try cooking.start(intention) else {
      XCTFail("Expected an accepted Session")
      return
    }
    XCTAssertEqual(session.snapshot.equipment, equipment)
    XCTAssertEqual(session.snapshot.instructionSections.flatMap(\.steps).map(\.value.temperature), temperatures)
    XCTAssertEqual(session.snapshot.ingredientSections.first?.ingredients.first?.value, ingredient)
  }

  @MainActor
  func testExplicitTemperatureSurvivesBlankInstructionTextAndSnapshotCapture() throws {
    let temperature = RecipeTemperature(value: .init(numerator: 180), unit: .celsius)
    let draft = RecipeDraft(title: "Baking", instructionSections: [.init(steps: [
      .init(text: "  ", temperature: temperature), .init(text: " "),
    ]),
    ])
    let fixture = try HistoryFixture(draft: draft)
    defer { fixture.removeFiles() }
    let saved = try XCTUnwrap(fixture.recipes.recipe(id: fixture.recipeID))
    XCTAssertEqual(saved.revision.instructionSections.flatMap(\.steps).map(\.temperature), [temperature])
    let sessions = CookingSessions(kitchenID: fixture.kitchenID, recipeRepository: fixture.recipes,
                                   sessionRepository: InMemoryCookingSessionRepository())
    let start = StartCookingSessionIntention(sessionID: .init(), recipeID: saved.id,
                                             recipeRevisionID: saved.revision.id, startedAt: Date())
    guard case let .accepted(session) = try sessions.start(start) else {
      XCTFail("Expected an accepted Session")
      return
    }
    XCTAssertEqual(session.snapshot.instructionSections.flatMap(\.steps).map(\.value.temperature), [temperature])
  }

  func testStandaloneHowToStepTemperatureIsRetainedWithoutInventingInstructions() throws {
    let source = Data("""
    {"@type":"Recipe","name":"Custard","recipeInstructions":[
      {"@type":"HowToStep","temperature":"180 °C"},
      {"@type":"HowToStep","temperature":"warm"}]}
    """.utf8)
    let url = try XCTUnwrap(URL(string: "https://example.com/recipe"))
    let option = try XCTUnwrap(RecipeImportService.documentOptions(from: source, sourceURL: url, format: .jsonLD).first)
    let steps = option.draft.instructionSections.flatMap(\.steps)
    XCTAssertEqual(steps.map(\.text), [""])
    XCTAssertEqual(steps.first?.temperature, .init(value: .init(numerator: 180), unit: .celsius))
  }

  func testSingularToolAndUnitTextAreAcceptedButBareNumbersAreNotTemperatures() throws {
    let url = try XCTUnwrap(URL(string: "https://example.com/recipe"))
    let document = Data("""
      {
        "@type":"Recipe", "name":"Example", "recipeIngredient":["water"],
        "tool":{"@type":["https://schema.org/HowToTool"], "description":"a wide pan"},
        "recipeInstructions":[
          {"@type":"HowToStep", "text":"Heat.", "temperature":350},
          {"@type":"HowToStep", "text":"Cool.", "temperature":{"value":20,"unitText":"Celsius"}}
        ]
      }
      """.utf8)
    let options = try RecipeImportService.documentOptions(from: document, sourceURL: url, format: .jsonLD)
    let draft = try XCTUnwrap(options.first?.draft)
    XCTAssertEqual(draft.equipment?.first?.originalText, "a wide pan")
    let steps = draft.instructionSections.flatMap(\.steps)
    XCTAssertEqual(steps.map(\.temperature), [nil, RecipeTemperature(value: .init(numerator: 20), unit: .celsius)])
  }

  func testAuthoredTemperatureUsesExactRegionalNumbersAndRejectsAmbiguousValues() {
    let french = Locale(identifier: "fr-FR")
    let input = RecipeTemperature(authoredAmount: "−1,25", unit: .celsius, locale: french)
    XCTAssertEqual(input?.value, .init(numerator: -5, denominator: 4))
    let fraction = RecipeTemperature(authoredAmount: "+30/4", unit: .fahrenheit, locale: french)
    XCTAssertEqual(fraction?.value, .init(numerator: 15, denominator: 2))
    XCTAssertEqual(fraction?.unit, .fahrenheit)
    for text in ["", "4/0", "1,2,3", "3.45", "115–120", "about 12", "10000000", "2,0000001"] {
      XCTAssertNil(RecipeTemperature(authoredAmount: text, unit: .celsius, locale: french), text)
    }
  }

  func testPackageRangesKeepVerbatimSpansAndNonContainerProseStaysUnstructured() {
    let locale = Locale(identifier: "en-US")
    for source in ["2 cans (6-8 oz.) tomatoes", "2 (6-8 oz.) cans tomatoes", "2 cans (6–8oz.) tomatoes"] {
      let result = IngredientLineParser.interpret(source, locale: locale)
      XCTAssertEqual(result.ingredient.originalText, source)
      XCTAssertEqual(result.ingredient.ingredientText, "tomatoes")
      XCTAssertEqual(result.ingredient.package?.quantity.kind, .range)
      let span = result.segments.first { $0.kind == .package }.map {
        (source as NSString).substring(with: NSRange($0.utf16Range))
      }
      XCTAssertEqual(span, source.contains("6-8") ? "(6-8 oz.)" : "(6–8oz.)")
    }
    for source in ["2 cups (400 g) tomatoes", "2 cans (about 400 g) tomatoes", "2 cans (8-6 oz.) tomatoes",
                   "2 cans (6 oz.) (8 oz.) tomatoes", "2 (400 g) tomatoes",
    ] {
      let result = IngredientLineParser.parse(source, locale: locale)
      XCTAssertEqual(result.originalText, source)
      XCTAssertNil(result.package, source)
    }
  }

  private let explicitRecipe = Data("""
    {
      "@context": "https://schema.org",
      "@type": "Recipe",
      "name": "Synthetic example",
      "tool": [
        "a large pan, any size",
        {"@type": "HowToTool", "name": "mixing bowls", "requiredQuantity": 2},
        {"@type": "HowToTool", "name": "small cups", "requiredQuantity": "a few"},
        {"@type": "HowToSupply", "name": "paper"}
      ],
      "recipeIngredient": ["2 cans (6-8 oz.) tomatoes"],
      "recipeInstructions": [
        {"@type":"HowToStep", "text":"Keep the first wording.", "temperature":"-5.5 °C"},
        {"@type":"HowToStep", "text":"Keep the second wording.",
          "temperature":{"@type":"QuantitativeValue","value":350,"unitCode":"FAH","unitText":"°F"}},
        {"@type":"HowToStep", "text":"Use warm to the touch, or check at 40 °C."},
        {"@type":"HowToStep", "text":"Keep mismatched metadata in the source.",
          "temperature":{"value":200,"unitCode":"CEL","unitText":"°F"}},
        {"@type":"HowToStep", "text":"Keep this amount unstructured.", "temperature":"350 degrees"}
      ]
    }
    """.utf8)
}
