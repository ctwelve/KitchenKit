// Kitchen Memory
// Copyright © 2026 the Kitchen Memory contributors.
// SPDX-License-Identifier: MIT

import Foundation
import KitchenEvidence

/// Expands an already admitted, bounded graph while preserving authored section
/// positions. The admission resolver owns pin validation and compatibility.
struct CookingSessionComponentExpansion {
  private let sessionID: CookingSession.ID
  private let byParent: [[RecipeComponentLink.ID]: [ResolvedRecipeComponent]]
  let groups: [SessionComponentGroup]

  init(sessionID: CookingSession.ID, components: [ResolvedRecipeComponent]) throws {
    self.sessionID = sessionID
    byParent = Dictionary(grouping: components, by: { Array($0.path.dropLast()) })
    groups = try components.map { item in
      guard let ratio = item.ratio else {
        throw RecipeComponentError.invalidGraph([.workingScaleRequired(path: item.path)])
      }
      let parent = Array(item.path.dropLast())
      return SessionComponentGroup(
        id: Self.groupID(sessionID, path: item.path),
        parentID: parent.isEmpty ? nil : Self.groupID(sessionID, path: parent),
        component: item, relativeScale: ratio
      )
    }
  }

  func ingredients(
    of revision: RecipeRevision, path: [RecipeComponentLink.ID] = []
  ) throws -> [SessionIngredientSection] {
    let source = revision.ingredientSections
    let componentID = id(for: path)
    let sourceIDs = source.flatMap(\.ingredients).map(\.id)
    guard Set(sourceIDs).count == sourceIDs.count else {
      throw CookingSessionLogicError.insufficientSnapshot
    }
    return try interleave(
      native: source, children: byParent[path] ?? [], position: \.ingredientPosition
    ) { section in
      SessionIngredientSection(title: section.title, ingredients: section.ingredients.map {
        makeIngredient($0, componentID: componentID)
      }, componentID: componentID)
    } expand: { try ingredients(of: $0.revision, path: $0.path) }
  }

  func instructions(
    of revision: RecipeRevision, path: [RecipeComponentLink.ID] = []
  ) throws -> [SessionInstructionSection] {
    let source = revision.instructionSections
    let componentID = id(for: path)
    let namespace = componentID?.rawValue ?? sessionID.rawValue
    let sourceIDs = source.flatMap(\.steps).map(\.id)
    guard Set(sourceIDs).count == sourceIDs.count else {
      throw CookingSessionLogicError.insufficientSnapshot
    }
    return try interleave(
      native: source, children: byParent[path] ?? [], position: \.instructionPosition
    ) { section in
      SessionInstructionSection(title: section.title, steps: section.steps.map {
        SessionInstruction(
          id: .init(rawValue: derivedID(namespace: namespace, kind: "instruction", source: $0.id.rawValue)),
          sourceInstructionID: $0.id, value: $0
        )
      }, componentID: componentID)
    } expand: { try instructions(of: $0.revision, path: $0.path) }
  }

  private func makeIngredient(
    _ source: RecipeIngredient, componentID: SessionComponentGroup.ID?
  ) -> SessionIngredient {
    let namespace = componentID?.rawValue ?? sessionID.rawValue
    return SessionIngredient(
      id: .init(rawValue: derivedID(namespace: namespace, kind: "ingredient", source: source.id.rawValue)),
      sourceIngredientID: source.id,
      value: componentID.map { source.scopedForComponent($0) } ?? source,
      componentID: componentID
    )
  }

  private func id(for path: [RecipeComponentLink.ID]) -> SessionComponentGroup.ID? {
    path.isEmpty ? nil : Self.groupID(sessionID, path: path)
  }

  private static func groupID(
    _ sessionID: CookingSession.ID, path: [RecipeComponentLink.ID]
  ) -> SessionComponentGroup.ID {
    // Each fixed-size link ID extends the parent scope. Reusing a pinned source
    // under a different link can never intentionally share its target identities.
    .init(rawValue: path.reduce(sessionID.rawValue) {
      derivedID(namespace: $0, kind: "component-occurrence", source: $1.rawValue)
    })
  }

  private func interleave<Source, Result>(
    native: [Source],
    children: [ResolvedRecipeComponent],
    position: KeyPath<RecipeComponentLink, Int?>,
    map: (Source) -> Result,
    expand: (ResolvedRecipeComponent) throws -> [Result]
  ) throws -> [Result] {
    let grouped = Dictionary(grouping: children, by: { $0.link[keyPath: position] ?? native.count })
    var result: [Result] = []
    for offset in 0...native.count {
      for child in grouped[offset] ?? [] { result += try expand(child) }
      if offset < native.count { result.append(map(native[offset])) }
    }
    return result
  }
}

private extension RecipeIngredient {
  func scopedForComponent(_ componentID: SessionComponentGroup.ID) -> RecipeIngredient {
    let namespace = componentID.rawValue
    let optionID = derivedID(namespace: namespace, kind: "component-option", source: id.rawValue)
    let membership = alternative.map {
      IngredientAlternative(
        groupID: .init(rawValue: derivedID(
          namespace: namespace, kind: "component-alternative", source: $0.groupID.rawValue
        )),
        isDefault: $0.isDefault
      )
    }
    return RecipeIngredient(
      id: .init(rawValue: optionID), originalText: originalText, presentationMode: presentationMode,
      customDisplayText: customDisplayText, quantity: quantity, unitText: unitText, package: package,
      ingredientText: ingredientText, preparation: preparation, note: note, isOptional: isOptional,
      scalingBehavior: scalingBehavior, parseState: parseState, alternative: membership
    )
  }
}
