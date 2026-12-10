// Kitchen Memory
// Copyright © 2026 the Kitchen Memory contributors.
// SPDX-License-Identifier: MIT

/// Projects positions before native sections, using the next surviving section when one disappears.
struct RecipeComponentSectionPositions {
  private let positions: [Int?]

  init<ID: Hashable>(from previous: [ID], to current: [ID]) {
    var indices: [ID: Int] = [:]
    // Assign from the end so the first occurrence supplies the index.
    for index in current.indices.reversed() { indices[current[index]] = index }
    var next: Int?
    let sectionPositions = previous.reversed().map { id in
      next = indices[id] ?? next
      return next
    }
    positions = Array(sectionPositions.reversed()) + [current.count]
  }

  func projected(_ position: Int?) -> Int? {
    guard let position, positions.indices.contains(position) else { return position }
    return positions[position]
  }
}

struct RecipeDraftSectionEdit<Section>: Codable, Sendable
where Section: Codable & Equatable & Identifiable & Sendable, Section.ID: Codable & Sendable {
  let edit: RecipeDraftListEdit<Section>
  // Only a deleted anchor loses information that cannot be recovered from the section identities.
  private let displacedLinks: [RecipeComponentLink.ID]

  init(_ edit: RecipeDraftListEdit<Section>, sections: [Section], links: [RecipeComponentLink],
       position: KeyPath<RecipeComponentLink, Int?>) {
    self.edit = edit
    if case .membership(let section, _, false) = edit,
       let index = sections.firstIndex(where: { $0.id == section.id }) {
      displacedLinks = links.filter { $0[keyPath: position] == index }.map(\.id)
    } else {
      displacedLinks = []
    }
  }

  func apply(to session: inout RecipeEditSession, sections: WritableKeyPath<RecipeEditSession, [Section]>,
             position: WritableKeyPath<RecipeComponentLink, Int?>, forward: Bool) -> Bool {
    let previous = session[keyPath: sections]
    var updated = previous
    guard edit.apply(to: &updated, forward: forward) else { return false }
    let previousIDs = previous.map(\.id)
    let updatedIDs = updated.map(\.id)
    var links = session.components
    let displaced = Set(displacedLinks)
    var restoredIndex: Int?
    if case .membership(let section, _, let insertsForward) = edit {
      if forward == insertsForward {
        guard let inserted = updatedIDs.firstIndex(of: section.id) else { return false }
        let fallback = previous.indices.contains(inserted) ? inserted : nil
        guard displaced.isSubset(of: linkIDs(links, at: fallback, position: position)) else { return false }
        restoredIndex = inserted
      } else {
        guard let removed = previousIDs.firstIndex(of: section.id),
              displaced == linkIDs(links, at: removed, position: position) else { return false }
      }
    }
    let projection = RecipeComponentSectionPositions(from: previousIDs, to: updatedIDs)
    for index in links.indices {
      if let restoredIndex, displaced.contains(links[index].id) {
        links[index][keyPath: position] = restoredIndex
      } else {
        links[index][keyPath: position] = projection.projected(links[index][keyPath: position])
      }
    }
    session[keyPath: sections] = updated
    session.components = links
    return true
  }

  private func linkIDs(_ links: [RecipeComponentLink], at index: Int?, position: KeyPath<RecipeComponentLink, Int?>)
    -> Set<RecipeComponentLink.ID> {
    Set(links.lazy.filter { $0[keyPath: position] == index }.map(\.id))
  }
}
