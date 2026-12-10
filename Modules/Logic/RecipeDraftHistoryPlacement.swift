// Kitchen Memory
// Copyright © 2026 the Kitchen Memory contributors.
// SPDX-License-Identifier: MIT

/// A gap names both sides, including an explicit beginning or end.
/// A previous neighbor alone is not sufficient when another edit filled the gap.
struct RecipeDraftHistoryPlacement<ID: Codable & Hashable & Sendable>: Codable, Sendable {
  let before: ID?
  let after: ID?

  init(gapIn ids: [ID], at index: Int) {
    before = index > 0 ? ids[index - 1] : nil
    after = index < ids.count ? ids[index] : nil
  }

  init(around ids: [ID], at index: Int) {
    before = index > 0 ? ids[index - 1] : nil
    after = index + 1 < ids.count ? ids[index + 1] : nil
  }

  func index(in ids: [ID]) -> Int? {
    let index: Int
    if let before {
      guard let found = ids.firstIndex(of: before), ids.lastIndex(of: before) == found else { return nil }
      index = found + 1
    } else { index = 0 }
    if let after {
      guard ids.indices.contains(index), ids[index] == after, ids.lastIndex(of: after) == index else { return nil }
    } else if index != ids.count { return nil }
    return index
  }
}

/// An exact add/delete or an order-only move. Only remove checks recorded content.
enum RecipeDraftListEdit<Value>: Codable, Sendable
where Value: Codable & Equatable & Identifiable & Sendable, Value.ID: Codable & Sendable {
  typealias Gap = RecipeDraftHistoryPlacement<Value.ID>
  case membership(value: Value, gap: Gap, insertsForward: Bool)
  case move(id: Value.ID, from: Gap, destination: Gap)

  static func adding(_ value: Value, to values: [Value]) -> Self {
    .membership(value: value, gap: Gap(gapIn: values.map(\.id), at: values.count), insertsForward: true)
  }

  static func removing(_ id: Value.ID, from values: [Value]) -> Self? {
    guard let index = values.firstIndex(where: { $0.id == id }) else { return nil }
    return .membership(
      value: values[index], gap: Gap(around: values.map(\.id), at: index), insertsForward: false)
  }

  static func moving(_ id: Value.ID, by offset: Int, in values: [Value]) -> Self? {
    guard offset == 1 || offset == -1, let index = values.firstIndex(where: { $0.id == id }),
          values.indices.contains(index + offset) else { return nil }
    let before = Gap(around: values.map(\.id), at: index)
    var ids = values.map(\.id)
    ids.remove(at: index)
    return .move(id: id, from: before, destination: Gap(gapIn: ids, at: index + offset))
  }

  func apply(to values: inout [Value], forward: Bool) -> Bool {
    switch self {
    case .membership(let value, let gap, let insertsForward):
      if forward == insertsForward {
        guard !values.contains(where: { $0.id == value.id }), let index = gap.index(in: values.map(\.id))
        else { return false }
        values.insert(value, at: index)
      } else {
        guard let index = values.firstIndex(where: { $0.id == value.id }), values[index] == value else { return false }
        var ids = values.map(\.id)
        ids.remove(at: index)
        guard insertsForward || gap.index(in: ids) == index else { return false }
        values.remove(at: index)
      }
    case .move(let id, let before, let after):
      guard let index = values.firstIndex(where: { $0.id == id }),
            values.lastIndex(where: { $0.id == id }) == index else { return false }
      let source = forward ? before : after
      let destination = forward ? after : before
      var ids = values.map(\.id)
      ids.remove(at: index)
      guard source.index(in: ids) == index, let target = destination.index(in: ids) else { return false }
      let value = values.remove(at: index)
      values.insert(value, at: target)
    }
    return true
  }
}
