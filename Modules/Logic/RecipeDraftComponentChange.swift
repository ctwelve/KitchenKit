// Kitchen Memory
// Copyright © 2026 the Kitchen Memory contributors.
// SPDX-License-Identifier: MIT

enum RecipeDraftComponentChange: Codable, Sendable {
  case membership(RecipeDraftListEdit<RecipeComponentLink>)
  case value(before: RecipeComponentLink, after: RecipeComponentLink)

  func apply(to session: inout RecipeEditSession, forward: Bool) -> Bool {
    switch self {
    case .membership(let change):
      return change.apply(to: &session.components, forward: forward)
    case .value(let before, let after):
      let expected = forward ? before : after
      let result = forward ? after : before
      guard let index = session.components.firstIndex(where: { $0.id == expected.id }),
            session.components[index] == expected else { return false }
      session.components[index] = result
      return true
    }
  }
}

extension RecipeDraftHistoryCommand {
  func prepareComponent(in session: RecipeEditSession) -> RecipeDraftHistoryChange.Edit? {
    switch self {
    case .addComponent(let link):
      guard !session.components.contains(where: { $0.id == link.id }) else { return nil }
      return .component(.membership(.adding(link, to: session.components)))
    case .removeComponent(let id):
      return RecipeDraftListEdit.removing(id, from: session.components).map { .component(.membership($0)) }
    case .editComponent(let before, let after):
      guard before.id == after.id, before != after, session.components.contains(before) else { return nil }
      return .component(.value(before: before, after: after))
    default:
      return nil
    }
  }
}
