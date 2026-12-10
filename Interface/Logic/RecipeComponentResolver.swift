// Kitchen Memory
// Copyright © 2026 the Kitchen Memory contributors.
// SPDX-License-Identifier: MIT

import Foundation

/// Resolves pinned content locally. Never reads a page, fetches media, substitutes a current
/// Revision, or infers a numeric yield from original wording.
@MainActor
public struct RecipeComponentResolver {
  public static let maximumDepth = 16
  public static let maximumOccurrences = 128
  public static let maximumAuthoredRows = 8_192
  public static let maximumPayloadBytes = 16 * 1_024 * 1_024

  private let kitchenID: Kitchen.ID
  private let repository: any RecipeRepository

  public init(kitchenID: Kitchen.ID, repository: any RecipeRepository) {
    self.kitchenID = kitchenID
    self.repository = repository
  }

  /// Root ratio is the exact working multiplier for the parent Recipe.
  public func resolve(
    _ revision: RecipeRevision, rootRatio: RationalQuantity = .init(numerator: 1),
    workingRatios: [[RecipeComponentLink.ID]: RationalQuantity] = [:]
  ) -> RecipeComponentResolution {
    var traversal = Traversal(repository: repository, kitchenID: kitchenID, workingRatios: workingRatios)
    let root = rootRatio.normalized.flatMap { $0.numerator > 0 ? $0 : nil }
    if root == nil, !revision.components.isEmpty { traversal.issues.append(.workingScaleRequired(path: [])) }
    traversal.visit(contentsOf: revision, parent: [], chain: [revision.recipeID], parentRatio: root)
    return RecipeComponentResolution(occurrences: traversal.occurrences, issues: traversal.issues)
  }

  /// Local Save requires readable, valid component pins, but ambiguous amounts are authored facts.
  func validateSave(_ revision: RecipeRevision) throws {
    let issues = resolve(revision).issues.filter {
      if case .workingScaleRequired = $0 { return false }
      return true
    }
    if !issues.isEmpty { throw RecipeComponentError.invalidGraph(issues) }
  }

  /// Shared Start admission seam for ordinary and planned cooking.
  public func resolveForStart(
    _ revision: RecipeRevision, rootRatio: RationalQuantity = .init(numerator: 1),
    workingRatios: [[RecipeComponentLink.ID]: RationalQuantity] = [:]
  ) throws -> [ResolvedRecipeComponent] {
    let result = resolve(revision, rootRatio: rootRatio, workingRatios: workingRatios)
    guard result.issues.isEmpty else { throw RecipeComponentError.invalidGraph(result.issues) }
    return result.occurrences
  }

  private struct Pin: Hashable {
    let recipe: Recipe.ID
    let revision: RecipeRevision.ID
  }

  private enum LocalContent {
    case retained(RecipeRevision, bytes: Int)
    case unavailable
    case exceedsBudget
  }

  @MainActor
  private struct Traversal {
    let repository: any RecipeRepository
    let kitchenID: Kitchen.ID
    let workingRatios: [[RecipeComponentLink.ID]: RationalQuantity]
    var occurrences: [ResolvedRecipeComponent] = []
    var issues: [RecipeComponentIssue] = []
    private var cached: [Pin: LocalContent] = [:]
    private var visited = 0
    private var rows = 0
    private var bytes = 0
    private var exhausted = false

    init(repository: any RecipeRepository, kitchenID: Kitchen.ID,
         workingRatios: [[RecipeComponentLink.ID]: RationalQuantity]) {
      self.repository = repository
      self.kitchenID = kitchenID
      self.workingRatios = workingRatios
    }

    mutating func visit(contentsOf revision: RecipeRevision, parent: [RecipeComponentLink.ID],
                        chain: [Recipe.ID], parentRatio: RationalQuantity?) {
      var identities: Set<RecipeComponentLink.ID> = []
      for link in revision.components {
        guard !exhausted else { return }
        let path = parent + [link.id]
        guard path.count <= maximumDepth, visited < maximumOccurrences else {
          exhaust(at: path)
          return
        }
        visited += 1
        guard identities.insert(link.id).inserted, link.isValid(in: revision) else {
          issues.append(.invalidLink(path: path))
          continue
        }
        if chain.contains(link.recipeID) {
          issues.append(.cycle(path: path, recipes: chain + [link.recipeID]))
          continue
        }
        let lookup = retained(link)
        switch lookup {
        case .unavailable:
          issues.append(.unavailable(path: path, recipe: link.recipeID, revision: link.revisionID))
        case .exceedsBudget:
          exhaust(at: path)
        case let .retained(content, cost):
          add((content, cost), link: link, path: path, chain: chain, parentRatio: parentRatio)
        }
      }
    }

    private mutating func add(_ content: (revision: RecipeRevision, bytes: Int), link: RecipeComponentLink,
                              path: [RecipeComponentLink.ID], chain: [Recipe.ID], parentRatio: RationalQuantity?) {
      let (revision, size) = content
      let count = revision.componentAuthoredRows
      guard count <= maximumAuthoredRows - rows, size <= maximumPayloadBytes - bytes else {
        exhaust(at: path)
        return
      }
      rows += count
      bytes += size
      let local: RationalQuantity?
      if let selected = workingRatios[path] {
        local = selected.normalized.flatMap { $0.numerator > 0 ? $0 : nil }
      } else { local = link.ratio(against: revision.recipeYield) }
      let ratio = parentRatio.flatMap { parent in local.flatMap { $0.multiplied(by: parent) } }
      if local == nil || (parentRatio != nil && ratio == nil) {
        issues.append(.workingScaleRequired(path: path))
      }
      occurrences.append(.init(path: path, link: link, revision: revision, ratio: ratio))
      visit(contentsOf: revision, parent: path, chain: chain + [link.recipeID], parentRatio: ratio)
    }

    private mutating func exhaust(at path: [RecipeComponentLink.ID]) {
      issues.append(.expansionLimit(path: path))
      exhausted = true
    }

    private mutating func retained(_ link: RecipeComponentLink) -> LocalContent {
      let pin = Pin(recipe: link.recipeID, revision: link.revisionID)
      if let match = cached[pin] { return match }
      let match = read(pin)
      cached[pin] = match
      return match
    }

    private func read(_ pin: Pin) -> LocalContent {
      guard let authority = try? repository.recipeAuthority(id: pin.recipe) else { return .unavailable }
      guard let value = authority.retainedAvailableAuthority, value.recipe.kitchenID == kitchenID,
            let revision = value.revisions.first(where: { $0.revision.id == pin.revision })?.revision,
            revision.recipeID == pin.recipe else { return .unavailable }
      guard revision.componentAuthoredRows <= maximumAuthoredRows,
            let encoded = try? RecipeRevisionCodec.encode(revision),
            encoded.data.count <= maximumPayloadBytes else { return .exceedsBudget }
      return .retained(revision, bytes: encoded.data.count)
    }
  }
}

private extension RecipeRevision {
  var componentAuthoredRows: Int {
    ingredientSections.reduce(into: equipment.count + media.count) { $0 += $1.ingredients.count }
      + instructionSections.reduce(into: 0) { $0 += $1.steps.count }
  }
}

private extension RecipeAuthorityProjection {
  var retainedAvailableAuthority: AvailableRecipeAuthority? {
    switch self {
    case .available(let value), .deleted(let value): value
    default: nil
    }
  }
}

private extension RecipeComponentLink {
  func isValid(in revision: RecipeRevision) -> Bool {
    func position(_ value: Int?, within count: Int) -> Bool { value.map { (0...count).contains($0) } ?? true }
    return position(ingredientPosition, within: revision.ingredientSections.count)
      && position(instructionPosition, within: revision.instructionSections.count)
      && (chosenRatio == nil || (chosenRatio?.normalized?.numerator ?? 0) > 0)
      && !quantity.originalText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
  }

  func ratio(against yield: RecipeYield?) -> RationalQuantity? {
    if let chosenRatio { return chosenRatio.normalized }
    guard let yield, let required = quantity.quantity, let produced = yield.quantity,
          required.kind == .exact, produced.kind == .exact,
          let amount = required.lowerBound, let base = produced.lowerBound,
          let requiredUnit = unitKey(quantity.unitText), let baseUnit = unitKey(yield.unitText),
          requiredUnit == baseUnit else { return nil }
    return RecipeScale(baseYield: base, workingYield: amount)?.multiplier
  }

  private func unitKey(_ original: String?) -> String? {
    guard let original else { return nil }
    let trimmed = original.trimmingCharacters(in: .whitespacesAndNewlines)
    return trimmed.isEmpty ? nil : trimmed.folding(options: .caseInsensitive, locale: Locale(identifier: "en_US_POSIX"))
  }
}
