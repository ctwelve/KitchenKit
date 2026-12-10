// Kitchen Memory
// Copyright © 2026 the Kitchen Memory contributors.
// SPDX-License-Identifier: MIT

import Foundation

/// Encodes only the authored material and placement relevant to one accepted action.
struct RecipeDraftHistoryChange: Codable, Sendable {
  enum Edit: Codable, Sendable {
    case alternatives(IngredientAlternativeEdit)
    case ingredientRow(IngredientRow)
    case ingredientSection(IngredientSectionEdit)
    case ingredientFields(IngredientFields)
    case instructionSection(RecipeDraftSectionEdit<InstructionSection>)
    case instructionStep(InstructionSection.ID, RecipeDraftListEdit<InstructionStep>)
    case instructionTemperature(InstructionStep.ID, before: RecipeTemperature?, after: RecipeTemperature?)
    case equipment(RecipeDraftListEdit<EquipmentItem>)
    case equipmentOptional(EquipmentItem.ID, before: Bool, after: Bool)
    case equipmentQuantity(EquipmentItem.ID, QuantityEdit)
    case yieldScaling(YieldScaling)
    case yieldQuantity(QuantityEdit)
    case claims(ClaimEdit)
    case photo(RecipeDraftPhotoChange)
    case component(RecipeDraftComponentChange)
  }

  let id: UUID
  let draftID: UUID
  var isForward: Bool
  let edit: Edit

  var mediaKeys: Set<String> {
    if case .photo(let change) = edit { return change.retainedKeys }
    return []
  }

  var inverse: Self {
    var copy = self
    copy.isForward.toggle()
    return copy
  }

  @MainActor
  static func prepare(_ command: RecipeDraftHistoryCommand, for draft: RecipeEditingDraft,
                      id: UUID = UUID()) -> Self? {
    guard let edit = command.prepare(in: draft.session) else { return nil }
    return Self(id: id, draftID: draft.id, isForward: true, edit: edit)
  }

  func apply(to session: inout RecipeEditSession, media: RecipeDraftPhotoStore? = nil) -> Bool {
    switch edit {
    case .alternatives, .ingredientRow, .ingredientSection, .ingredientFields:
      return applyIngredient(to: &session)
    case .instructionSection(let section):
      return section.apply(to: &session, sections: \.instructionSections,
        position: \.instructionPosition, forward: isForward)
    case .instructionStep(let sectionID, let step):
      guard let index = session.instructionSections.firstIndex(where: { $0.id == sectionID }) else { return false }
      return step.apply(to: &session.instructionSections[index].steps, forward: isForward)
    case .instructionTemperature(let id, let before, let after):
      return Self.applyTemperature(id, from: isForward ? before : after, to: isForward ? after : before, in: &session)
    case .equipment(let edit):
      return applyEquipment(edit, to: &session)
    case .equipmentOptional(let id, let before, let after):
      return Self.applyEquipmentOptional(id, from: isForward ? before : after,
        to: isForward ? after : before, in: &session)
    case .equipmentQuantity(let id, let quantity):
      return applyEquipmentQuantity(quantity, to: id, in: &session)
    case .yieldScaling(let scaling):
      return scaling.apply(to: &session.recipeYield, forward: isForward)
    case .yieldQuantity(let quantity):
      return applyYieldQuantity(quantity, to: &session)
    case .claims(let change): return change.apply(to: &session, forward: isForward)
    case .component(let change):
      return change.apply(to: &session, forward: isForward)
    case .photo(let change):
      guard let media else { return false }
      return change.apply(to: &session, forward: isForward, store: media)
    }
  }

  private func applyIngredient(to session: inout RecipeEditSession) -> Bool {
    switch edit {
    case .alternatives(let edit): return edit.apply(to: &session, forward: isForward)
    case .ingredientRow(let row): return row.apply(to: &session, forward: isForward)
    case .ingredientSection(let section): return section.apply(to: &session, forward: isForward)
    case .ingredientFields(let fields): return fields.apply(to: &session, forward: isForward)
    default: return false
    }
  }

  private static func applyTemperature(
    _ id: InstructionStep.ID, from expected: RecipeTemperature?, to value: RecipeTemperature?,
    in session: inout RecipeEditSession
  ) -> Bool {
    guard let section = session.instructionSections.firstIndex(where: { $0.steps.contains { $0.id == id } }),
          let step = session.instructionSections[section].steps.firstIndex(where: { $0.id == id }),
          session.instructionSections[section].steps[step].temperature == expected else { return false }
    session.instructionSections[section].steps[step].temperature = value
    return true
  }

  private func applyEquipment(_ edit: RecipeDraftListEdit<EquipmentItem>, to session: inout RecipeEditSession) -> Bool {
    var items = session.equipment ?? []
    guard edit.apply(to: &items, forward: isForward) else { return false }
    session.equipment = items
    return true
  }

  private static func applyEquipmentOptional(
    _ id: EquipmentItem.ID, from expected: Bool, to value: Bool, in session: inout RecipeEditSession
  ) -> Bool {
    guard let index = session.equipment?.firstIndex(where: { $0.id == id }),
          session.equipment?[index].isOptional == expected else { return false }
    session.equipment?[index].isOptional = value
    return true
  }

  private func applyEquipmentQuantity(
    _ quantity: QuantityEdit, to id: EquipmentItem.ID, in session: inout RecipeEditSession
  ) -> Bool {
    guard let index = session.equipment?.firstIndex(where: { $0.id == id }),
          var items = session.equipment, quantity.apply(to: &items[index].quantity, forward: isForward) else {
      return false
    }
    session.equipment = items
    return true
  }

  private func applyYieldQuantity(_ quantity: QuantityEdit, to session: inout RecipeEditSession) -> Bool {
    guard var yield = session.recipeYield, quantity.apply(to: &yield.quantity, forward: isForward) else { return false }
    session.recipeYield = yield
    return true
  }
}

extension RecipeDraftHistoryCommand {
  fileprivate func prepare(in session: RecipeEditSession) -> RecipeDraftHistoryChange.Edit? {
    prepareIngredient(in: session)
      ?? prepareInstruction(in: session)
      ?? prepareDetails(in: session)
      ?? prepareYield(in: session)
      ?? prepareClaim(in: session)
      ?? prepareComponent(in: session)
  }

  private func prepareIngredient(in session: RecipeEditSession) -> RecipeDraftHistoryChange.Edit? {
    switch self {
    case .removeIngredient(let id):
      return ingredientRow(id, in: session) { .removing(id, from: $0) }
    case .addIngredient(let sectionID):
      guard let section = session.ingredientSections.first(where: { $0.id == sectionID }) else { return nil }
      let row = RecipeIngredient(parseState: .edited)
      return .ingredientRow(.init(section: sectionID, edit: .adding(row, to: section.ingredients),
        line: RecipeIngredientTextDraft.Line(source: "", ingredient: row)))
    case .moveIngredient(let id, let offset):
      return ingredientRow(id, in: session) { .moving(id, by: offset, in: $0) }
    case .addIngredientSection:
      return ingredientSection(.adding(IngredientSection(ingredients: []),
        to: session.ingredientSections), in: session)
    case .removeIngredientSection(let id):
      guard let section = RecipeDraftListEdit.removing(id, from: session.ingredientSections),
            let item = session.ingredientSections.first(where: { $0.id == id }) else { return nil }
      return ingredientSection(section, in: session, lines: session.ingredientText?.historyLines(for: item) ?? [])
    case .moveIngredientSection(let id, let offset):
      return RecipeDraftListEdit.moving(id, by: offset, in: session.ingredientSections)
        .map { ingredientSection($0, in: session) }
    case .resolveInterpretation, .ingredientPrecision, .setAlternatives:
      return prepareIngredientFields(in: session)
    default: return nil
    }
  }

  private func prepareDetails(in session: RecipeEditSession) -> RecipeDraftHistoryChange.Edit? {
    typealias Edit = RecipeDraftHistoryChange.Edit
    switch self {
    case .addEquipment:
      return .equipment(.adding(EquipmentItem(originalText: "", name: ""), to: session.equipment ?? []))
    case .removeEquipment(let id):
      return RecipeDraftListEdit.removing(id, from: session.equipment ?? []).map(Edit.equipment)
    case .moveEquipment(let id, let offset):
      return RecipeDraftListEdit.moving(id, by: offset, in: session.equipment ?? []).map(Edit.equipment)
    case .setEquipmentOptional(let id, let value):
      guard let found = session.equipment?.first(where: { $0.id == id }), found.isOptional != value else { return nil }
      return .equipmentOptional(id, before: found.isOptional, after: value)
    case .changeEquipmentQuantity(let id, let choice):
      guard let found = session.equipment?.first(where: { $0.id == id }),
            let quantity = choice.prepare(from: found.quantity) else { return nil }
      return .equipmentQuantity(id, quantity)
    default: return nil
    }
  }

  private func prepareYield(in session: RecipeEditSession) -> RecipeDraftHistoryChange.Edit? {
    typealias Edit = RecipeDraftHistoryChange.Edit
    switch self {
    case .setYieldScaling(let value):
      return RecipeDraftHistoryChange.YieldScaling.preparing(value, from: session.recipeYield).map(Edit.yieldScaling)
    case .changeYieldQuantity(let choice):
      guard let quantity = session.recipeYield?.quantity else { return nil }
      return choice.prepare(from: quantity, allowsNone: false, allowsText: false).map(Edit.yieldQuantity)
    default: return nil
    }
  }

  private func prepareIngredientFields(in session: RecipeEditSession) -> RecipeDraftHistoryChange.Edit? {
    typealias Edit = RecipeDraftHistoryChange.Edit
    typealias Fields = RecipeDraftHistoryChange.IngredientFields
    switch self {
    case .setAlternatives(let id, let options, let preferred):
      return IngredientAlternativeEdit(id, options: Set(options), preferred: preferred, in: session)
        .map(RecipeDraftHistoryChange.Edit.alternatives)
    case .resolveInterpretation(let observed, let prior, let accepting):
      return Fields.interpretation(observed, prior: prior, accepting: accepting, in: session).map(Edit.ingredientFields)
    case .ingredientPrecision(let id, let choice):
      return Fields.precision(id, choice: choice, in: session).map(Edit.ingredientFields)
    default: return nil
    }
  }

  private func ingredientRow(
    _ id: RecipeIngredient.ID, in session: RecipeEditSession,
    prepare: ([RecipeIngredient]) -> RecipeDraftListEdit<RecipeIngredient>?
  ) -> RecipeDraftHistoryChange.Edit? {
    guard let section = session.ingredientSections.first(where: { $0.ingredients.contains { $0.id == id } }),
          let edit = prepare(section.ingredients) else { return nil }
    return .ingredientRow(.init(section: section.id, edit: edit, line: session.ingredientText?.ingredientLine(id)))
  }

  private func ingredientSection(_ edit: RecipeDraftListEdit<IngredientSection>, in session: RecipeEditSession,
                                 lines: [RecipeIngredientTextDraft.Line] = []) -> RecipeDraftHistoryChange.Edit {
    .ingredientSection(.init(section: .init(edit, sections: session.ingredientSections, links: session.components,
      position: \.ingredientPosition), lines: lines))
  }

  private func prepareInstruction(in session: RecipeEditSession) -> RecipeDraftHistoryChange.Edit? {
    let sections = session.instructionSections
    switch self {
    case .addInstructionSection:
      return instructionSection(.adding(InstructionSection(steps: []), to: sections), in: session)
    case .removeInstructionSection(let id):
      return RecipeDraftListEdit.removing(id, from: sections).map { instructionSection($0, in: session) }
    case .moveInstructionSection(let id, let offset):
      return RecipeDraftListEdit.moving(id, by: offset, in: sections).map { instructionSection($0, in: session) }
    case .addInstructionStep(let id):
      return addStep(to: id, in: session)
    case .removeInstructionStep(let id):
      guard let section = sections.first(where: { $0.steps.contains { $0.id == id } }),
            let edit = RecipeDraftListEdit.removing(id, from: section.steps) else { return nil }
      return .instructionStep(section.id, edit)
    case .setInstructionTemperature(let id, let before, let after):
      return prepareTemperature(id, from: before, to: after, in: sections)
    case .moveInstructionStep(let id, let offset):
      guard let section = sections.first(where: { $0.steps.contains { $0.id == id } }),
            let edit = RecipeDraftListEdit.moving(id, by: offset, in: section.steps) else { return nil }
      return .instructionStep(section.id, edit)
    default: return nil
    }
  }

  private func prepareTemperature(
    _ id: InstructionStep.ID, from before: RecipeTemperature?, to after: RecipeTemperature?,
    in sections: [InstructionSection]
  ) -> RecipeDraftHistoryChange.Edit? {
    guard before != after, after.map({ $0.value.denominator > 0 }) ?? true,
          let step = sections.lazy.flatMap(\.steps).first(where: { $0.id == id }),
          step.temperature == before else { return nil }
    return .instructionTemperature(id, before: before, after: after)
  }

  private func instructionSection(_ edit: RecipeDraftListEdit<InstructionSection>, in session: RecipeEditSession)
    -> RecipeDraftHistoryChange.Edit {
    .instructionSection(.init(edit, sections: session.instructionSections, links: session.components,
      position: \.instructionPosition))
  }

  private func addStep(to id: InstructionSection.ID?, in session: RecipeEditSession) -> RecipeDraftHistoryChange.Edit? {
    let sections = session.instructionSections
    let step = InstructionStep(text: "")
    if sections.isEmpty, id == nil {
      return instructionSection(.adding(InstructionSection(steps: [step]), to: sections), in: session)
    }
    let selected = id.map { id in sections.first { $0.id == id } } ?? sections.last
    guard let selected else { return nil }
    return .instructionStep(selected.id, .adding(step, to: selected.steps))
  }

}

extension RecipeDraftHistoryChange {
  struct IngredientRow: Codable, Sendable {
    let section: IngredientSection.ID
    let edit: RecipeDraftListEdit<RecipeIngredient>
    let line: RecipeIngredientTextDraft.Line?

    func apply(to session: inout RecipeEditSession, forward: Bool) -> Bool {
      guard let index = session.ingredientSections.firstIndex(where: { $0.id == section }) else { return false }
      if case .membership(let value, _, let insertsForward) = edit {
        if forward == insertsForward {
          guard !session.ingredientSections.contains(where: { $0.ingredients.contains { $0.id == value.id } })
          else { return false }
        } else {
          let current = session.ingredientText?.ingredientLine(value.id)
          // A document may have been opened since an advanced-editor removal was recorded.
          guard line.map({ $0 == current }) ?? (current?.conflict == nil) else { return false }
        }
      }
      guard edit.apply(to: &session.ingredientSections[index].ingredients, forward: forward) else { return false }
      session.prepareIngredientText()
      if let line, case .membership(_, _, let insertsForward) = edit, forward == insertsForward {
        session.ingredientText?.restoreHistoryLines([line])
      }
      return true
    }
  }

  struct IngredientSectionEdit: Codable, Sendable {
    let section: RecipeDraftSectionEdit<IngredientSection>
    let lines: [RecipeIngredientTextDraft.Line]

    func apply(to session: inout RecipeEditSession, forward: Bool) -> Bool {
      let edit = section.edit
      if case .membership(let value, _, let insertsForward) = edit, forward != insertsForward,
         let text = session.ingredientText {
        let retainedRows = lines.filter { $0.ingredient != nil && $0.sectionID == nil }
        let currentRows = text.historyLines(for: value).filter { $0.ingredient != nil && $0.sectionID == nil }
        guard retainedRows.isEmpty ? currentRows.allSatisfy({ $0.conflict == nil }) : currentRows == retainedRows
        else { return false }
      }
      guard section.apply(to: &session, sections: \.ingredientSections,
        position: \.ingredientPosition, forward: forward) else { return false }
      session.prepareIngredientText()
      if case .membership(_, _, let insertsForward) = edit, forward == insertsForward {
        session.ingredientText?.restoreHistoryLines(lines)
      }
      return true
    }
  }
}
