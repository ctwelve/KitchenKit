// Kitchen Memory
// Copyright © 2026 the Kitchen Memory contributors.
// SPDX-License-Identifier: MIT

import Foundation
import KitchenEvidence

@MainActor
struct RecipeComponentMergeAssembly {
  let repository: any RecipeRepository
  let kitchenID: Kitchen.ID

  struct Occurrence {
    let component: ResolvedRecipeComponent
    let scale: RecipeScale
  }

  func occurrences(for component: Recipe.ID, in revision: RecipeRevision) throws -> [Occurrence] {
    let direct = Set(revision.components.filter { $0.recipeID == component }.map(\.id))
    let resolved = RecipeComponentResolver(kitchenID: kitchenID, repository: repository).resolve(revision)
    let selected = resolved.occurrences.filter { $0.path.first.map(direct.contains) == true }
    guard !direct.isEmpty, selected.filter({ $0.path.count == 1 }).count == direct.count else {
      throw RecipeComponentMergeError.unavailable
    }
    let scaled = selected.compactMap { component in
      component.ratio.flatMap { ratio in
        RecipeScale(baseYield: RecipeScale.identity.baseYield, workingYield: ratio).map {
          Occurrence(component: component, scale: $0)
        }
      }
    }
    let hasSelectedIssues = resolved.issues.contains { issue in
      switch issue {
      case let .workingScaleRequired(path), let .expansionLimit(path), let .invalidLink(path),
           let .unavailable(path, _, _), let .cycle(path, _):
        path.first.map(direct.contains) == true
      }
    }
    guard scaled.count == selected.count, !hasSelectedIssues else {
      throw RecipeComponentMergeError.unresolvedScale(revision.recipeID)
    }
    return scaled
  }

  func sources(in occurrences: [Occurrence]) -> [RecipeComponentMergeSource] {
    occurrences.map { occurrence in
      let component = occurrence.component
      return RecipeComponentMergeSource(recipeID: component.link.recipeID, revisionID: component.link.revisionID,
        revisionNumber: component.revision.revisionNumber, title: component.revision.title,
        source: component.revision.source, quantity: component.link.quantity, multiplier: occurrence.scale.multiplier)
    }
  }

  func materialize(_ parent: RecipeRevision, component: Recipe.ID, revisionID: RecipeRevision.ID)
    throws -> RecipeRevision {
    let retained = try occurrences(for: component, in: parent)
    let inserts = try retained.filter { $0.component.path.count == 1 }.map {
      try copy($0, within: retained, seed: revisionID.rawValue)
    }
    let ingredients = parent.ingredientSections.enumerated().map { index, section in
      IngredientSection(id: .init(rawValue: derivedID(namespace: revisionID.rawValue,
        kind: "parent-ingredient-section/\(index)", source: section.id.rawValue)),
        title: section.title, ingredients: section.ingredients)
    }
    let instructions = parent.instructionSections.map { copySteps($0, seed: revisionID.rawValue) }
    let equipment = copyEquipment(parent.equipment, seed: revisionID.rawValue, kind: "parent-equipment")
    let remaining = parent.components.filter { $0.recipeID != component }.map { link in
      rebase(link, inserts: inserts, links: parent.components,
        ingredientCount: ingredients.count, instructionCount: instructions.count)
    }
    guard var output = parent.copyForNextRevision(id: revisionID) else {
      throw RecipeComponentMergeError.unavailable
    }
    output.ingredientSections = insertingIngredients(inserts, into: ingredients)
    output.instructionSections = insertingInstructions(inserts, into: instructions)
    output.equipment = equipment + inserts.flatMap(\.equipment)
    output.components = remaining
    let priorSources = try retained.flatMap { occurrence in
      let revision = occurrence.component.revision
      return try (revision.mergedComponentSources ?? []).map { source in
        guard let multiplier = source.multiplier.multiplied(by: occurrence.scale.multiplier) else {
          throw RecipeComponentMergeError.unresolvedScale(revision.recipeID)
        }
        return RecipeComponentMergeSource(recipeID: source.recipeID, revisionID: source.revisionID,
          revisionNumber: source.revisionNumber, title: source.title, source: source.source,
          quantity: source.quantity, multiplier: multiplier)
      }
    }
    output.mergedComponentSources = (parent.mergedComponentSources ?? []) + sources(in: retained) + priorSources
    return output
  }

  private func copy(_ occurrence: Occurrence, within retained: [Occurrence], seed: UUID)
    throws -> Insert {
    let root = occurrence.component
    let seed = derivedID(namespace: seed, kind: "component-occurrence", source: root.link.id.rawValue)
    let children = try retained.filter { $0.component.path.dropLast().elementsEqual(root.path) }
      .map { try copy($0, within: retained, seed: seed) }
    var ingredients = try root.revision.ingredientSections.map { section in
      try copyIngredients(section, seed: seed, scale: occurrence.scale, source: root.revision.recipeID)
    }
    var instructions = root.revision.instructionSections.map { copySteps($0, seed: seed) }
    if !ingredients.isEmpty { ingredients[0].title = ingredients[0].title ?? root.revision.title }
    if !instructions.isEmpty { instructions[0].title = instructions[0].title ?? root.revision.title }
    let equipment = copyEquipment(root.revision.equipment, seed: seed, kind: "component-equipment")
    return Insert(link: root.link, ingredients: insertingIngredients(children, into: ingredients),
      instructions: insertingInstructions(children, into: instructions),
      equipment: equipment + children.flatMap(\.equipment))
  }

  private func copyIngredients(_ section: IngredientSection, seed: UUID, scale: RecipeScale, source: Recipe.ID)
    throws -> IngredientSection {
    let rows = try section.ingredients.map { row in
      let result = row.scaled(using: scale)
      if result.status == .unchangedArithmeticFailure
        || (scale.multiplier != RationalQuantity(numerator: 1) && result.status == .unchangedPresentationOverride) {
        throw RecipeComponentMergeError.unresolvedScale(source)
      }
      let copy = result.ingredient
      var authored = RecipeIngredient(id: .init(rawValue: derivedID(namespace: seed, kind: "ingredient",
        source: copy.id.rawValue)), originalText: copy.originalText, presentationMode: copy.presentationMode,
        customDisplayText: copy.customDisplayText, quantity: copy.quantity, unitText: copy.unitText,
        package: copy.package, ingredientText: copy.ingredientText, preparation: copy.preparation, note: copy.note,
        isOptional: copy.isOptional, scalingBehavior: copy.scalingBehavior, parseState: copy.parseState)
      authored.alternative = copy.alternative.map {
        IngredientAlternative(groupID: .init(rawValue: derivedID(namespace: seed, kind: "alternative",
          source: $0.groupID.rawValue)), isDefault: $0.isDefault)
      }
      return authored
    }
    return IngredientSection(id: .init(rawValue: derivedID(namespace: seed, kind: "ingredient-section",
      source: section.id.rawValue)), title: section.title, ingredients: rows)
  }

  private func copyEquipment(_ equipment: [EquipmentItem], seed: UUID, kind: String) -> [EquipmentItem] {
    equipment.map {
      EquipmentItem(id: .init(rawValue: derivedID(namespace: seed, kind: kind, source: $0.id.rawValue)),
        originalText: $0.originalText, quantity: $0.quantity, name: $0.name, isOptional: $0.isOptional)
    }
  }

  private func copySteps(_ section: InstructionSection, seed: UUID) -> InstructionSection {
    InstructionSection(id: .init(rawValue: derivedID(namespace: seed, kind: "instruction-section",
      source: section.id.rawValue)), title: section.title, steps: section.steps.map {
        InstructionStep(id: .init(rawValue: derivedID(namespace: seed, kind: "instruction", source: $0.id.rawValue)),
                        name: $0.name, text: $0.text, duration: $0.duration, temperature: $0.temperature)
      })
  }

  private func rebase(
    _ link: RecipeComponentLink, inserts: [Insert], links: [RecipeComponentLink],
    ingredientCount: Int, instructionCount: Int
  ) -> RecipeComponentLink {
    let earlier = Set(links.prefix { $0.id != link.id }.map(\.id))
    func precedes(_ offset: Int, _ position: Int, _ inserted: Insert) -> Bool {
      offset < position || (offset == position && earlier.contains(inserted.link.id))
    }
    var updated = link
    let ingredients = link.ingredientPosition ?? ingredientCount
    let instructions = link.instructionPosition ?? instructionCount
    // An append at the same position still has an order relative to other
    // append links, so keep an explicit boundary after materializing sections.
    updated.ingredientPosition = ingredients + inserts.filter {
      precedes($0.link.ingredientPosition ?? ingredientCount, ingredients, $0)
    }.reduce(0) { $0 + $1.ingredients.count }
    updated.instructionPosition = instructions + inserts.filter {
      precedes($0.link.instructionPosition ?? instructionCount, instructions, $0)
    }.reduce(0) { $0 + $1.instructions.count }
    return updated
  }

  private func insertingIngredients(_ inserts: [Insert], into base: [IngredientSection]) -> [IngredientSection] {
    (0...base.count).flatMap { index in
      inserts.filter { ($0.link.ingredientPosition ?? base.count) == index }.flatMap(\.ingredients)
        + (index < base.count ? [base[index]] : [])
    }
  }

  private func insertingInstructions(_ inserts: [Insert], into base: [InstructionSection]) -> [InstructionSection] {
    (0...base.count).flatMap { index in
      inserts.filter { ($0.link.instructionPosition ?? base.count) == index }.flatMap(\.instructions)
        + (index < base.count ? [base[index]] : [])
    }
  }

  private struct Insert {
    let link: RecipeComponentLink
    let ingredients: [IngredientSection]
    let instructions: [InstructionSection]
    let equipment: [EquipmentItem]
  }
}
