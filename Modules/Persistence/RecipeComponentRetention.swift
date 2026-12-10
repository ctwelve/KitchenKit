// Kitchen Memory
// Copyright © 2026 the Kitchen Memory contributors.
// SPDX-License-Identifier: MIT

import CoreData
import Foundation

extension CoreDataRecipeRepository: RecipeComponentDependencyReading {
  /// Admission uses current accepted authority. Retained historical pins do not block ordinary deletion.
  func requireNoCurrentComponentDependents(of recipeID: Recipe.ID, in kitchenID: Kitchen.ID) throws {
    let dependents = try currentComponentDependents(of: recipeID, in: kitchenID)
    if !dependents.isEmpty { throw RecipeComponentError.maintainedDependents(dependents) }
  }

  public func currentComponentDependents(of recipeID: Recipe.ID, in kitchenID: Kitchen.ID) throws -> [Recipe.ID] {
    let parents = try allComponentOwners(of: recipeID, in: kitchenID)
    var dependents: [Recipe.ID] = []
    for parent in parents {
      switch try recipeAuthority(id: parent) {
      case .available(let value):
        if value.current.components.contains(where: { $0.recipeID == recipeID }) { dependents.append(parent) }
      case .deleted, .pruned:
        continue
      case .recovery(.competingSelections):
        let comparisons = try reconciliations(in: kitchenID)
        let disputed = try requireComponentEvidence(comparisons.first(where: { $0.recipeID == parent }))
        if disputed.revisions.contains(where: { $0.components.contains { $0.recipeID == recipeID } }) {
          dependents.append(parent)
        }
      default:
        throw RecipeComponentError.dependencyEvidenceUnavailable
      }
    }
    return dependents.sorted { $0.rawValue.uuidString < $1.rawValue.uuidString }
  }

  /// Physical pruning must preserve the pinned payload and private media reachable from surviving Revisions.
  func hasHistoricalComponentDependents(of recipeID: Recipe.ID, in kitchenID: Kitchen.ID) throws -> Bool {
    let records = try componentPayloads(excluding: recipeID)
    guard !records.isEmpty else { return false }
    let roots = try context.fetch(RecipeRecord.request())
    let saves = try context.fetch(RecipeSaveRecord.request())
    let ownership = roots.map { (recipeID: $0.id, kitchenID: $0.kitchenID) }
      + saves.map { (recipeID: $0.recipeID, kitchenID: $0.kitchenID) }
    let kitchensByRecipe = Dictionary(grouping: ownership, by: { $0.recipeID })
      .mapValues { Set($0.map { $0.kitchenID }) }
    let decoder = JSONDecoder()
    return try records.contains { row in
      // The Revision may arrive first. Only proven foreign ownership can rule out its dependency.
      let owners = kitchensByRecipe[row.recipeID, default: []]
      if owners.count == 1, !owners.contains(kitchenID.rawValue) { return false }
      return try componentLinks(in: row, decoder: decoder).contains { $0.recipeID == recipeID }
    }
  }

  private func allComponentOwners(of recipeID: Recipe.ID, in kitchenID: Kitchen.ID) throws -> Set<Recipe.ID> {
    let kitchen = kitchenID.rawValue
    let records = try componentPayloads(excluding: recipeID)
    guard !records.isEmpty else { return [] }
    let roots = try context.fetch(RecipeRecord.request(
      predicate: NSPredicate(format: "kitchenID == %@", kitchen as NSUUID)
    ))
    let saves = try context.fetch(RecipeSaveRecord.request(
      predicate: NSPredicate(format: "kitchenID == %@", kitchen as NSUUID)
    ))
    let candidates = Set(roots.map(\.id)).union(saves.map(\.recipeID))
    var owners: Set<Recipe.ID> = []
    let decoder = JSONDecoder()
    for row in records where candidates.contains(row.recipeID) {
      let links = try componentLinks(in: row, decoder: decoder)
      if links.contains(where: { $0.recipeID == recipeID }) { owners.insert(.init(rawValue: row.recipeID)) }
    }
    return owners
  }

  private func componentPayloads(excluding recipeID: Recipe.ID) throws -> [RecipeRevisionRecord] {
    let excluded = recipeID.rawValue
    return try context.fetch(RecipeRevisionRecord.request(
      predicate: NSPredicate(format: "componentsData != nil AND recipeID != %@", excluded as NSUUID)
    ))
  }

  private func componentLinks(in row: RecipeRevisionRecord, decoder: JSONDecoder) throws -> [RecipeComponentLink] {
    try requireComponentEvidence(row.componentsData.flatMap {
      try? decoder.decode([RecipeComponentLink].self, from: $0)
    })
  }

  private func requireComponentEvidence<Evidence>(_ value: Evidence?) throws -> Evidence {
    guard let value else { throw RecipeComponentError.dependencyEvidenceUnavailable }
    return value
  }
}
