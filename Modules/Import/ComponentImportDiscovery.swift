// Kitchen Memory
// Copyright © 2026 the Kitchen Memory contributors.
// SPDX-License-Identifier: MIT

import Foundation

enum ComponentImportDiscovery {
  static func isRecipe(_ object: [String: Any]) -> Bool {
    let types = (object["@type"] as? String).map { [$0] } ?? (object["@type"] as? [String] ?? [])
    return types.prefix(16).contains {
      ["Recipe", "https://schema.org/Recipe", "http://schema.org/Recipe"].contains($0)
    }
  }

  static func proposals(in object: [String: Any], documentURL: URL) -> [RecipeComponentImportProposal] {
    let field = object["hasPart"] ?? object["https://schema.org/hasPart"] ?? object["http://schema.org/hasPart"]
    let entries = (field as? [Any]) ?? field.map { [$0] } ?? []
    let document = withoutFragment(documentURL)
    var seen: Set<URL> = []
    return entries.prefix(32).compactMap { entry in
      guard let child = entry as? [String: Any], isRecipe(child),
            let url = webURL(child["url"] as? String, relativeTo: documentURL)
              ?? webURL(child["@id"] as? String, relativeTo: documentURL),
            withoutFragment(url) != document, seen.insert(url).inserted
      else { return nil }
      let title = (child["name"] as? String).flatMap { name in
        name.utf8.count <= 1_024 ? SchemaOrgValue.cleanedNonemptyText(name) : nil
      }
      return RecipeComponentImportProposal(url: url, title: title)
    }
  }

  private static func webURL(_ raw: String?, relativeTo base: URL) -> URL? {
    guard let text = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty,
          text.utf8.count <= RecipeImportSession.maximumURLBytes,
          let url = URL(string: text, relativeTo: base)?.absoluteURL,
          url.absoluteString.utf8.count <= RecipeImportSession.maximumURLBytes,
          url.scheme?.lowercased() == "https", URLSessionRecipeDocumentLoader.isStructurallyAllowedSourceURL(url)
    else { return nil }
    return url
  }

  private static func withoutFragment(_ url: URL) -> URL? {
    var parts = URLComponents(url: url, resolvingAgainstBaseURL: true)
    parts?.fragment = nil
    return parts?.url
  }
}
