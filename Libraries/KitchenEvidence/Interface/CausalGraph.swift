// Kitchen Memory
// Copyright © 2026 the Kitchen Memory contributors.
// SPDX-License-Identifier: MIT

import Collections

/// Iterative traversal mechanics shared by Kitchen Memory evidence families.
///
/// Construction canonicalizes nodes and parent lists using the caller's stable
/// total order. Graph policy—whether a missing dependency, cycle, or competing
/// head is valid—belongs to the Domain caller rather than this module.
package struct CausalGraph<Node: Hashable> {
  private let parentsByNode: OrderedDictionary<Node, [Node]>
  private let areInIncreasingOrder: (Node, Node) -> Bool

  package init(
    parentsByNode: [Node: [Node]],
    orderedBy areInIncreasingOrder: @escaping (Node, Node) -> Bool
  ) {
    var orderedParents: OrderedDictionary<Node, [Node]> = [:]
    for (node, parents) in parentsByNode.sorted(by: {
      areInIncreasingOrder($0.key, $1.key)
    }) {
      orderedParents[node] = IdentityCollection.stableUnique(
        parents.sorted(by: areInIncreasingOrder),
        id: \.self
      )
    }
    self.parentsByNode = orderedParents
    self.areInIncreasingOrder = areInIncreasingOrder
  }

  package var containsCycle: Bool {
    var visiting = Set<Node>()
    var visited = Set<Node>()

    for node in parentsByNode.keys where !visited.contains(node) {
      var workQueue: Deque<CausalGraphVisit<Node>> = [.enter(node)]
      while let visit = workQueue.popLast() {
        switch visit {
        case let .enter(candidate):
          if visited.contains(candidate) { continue }
          _ = visiting.insert(candidate)
          workQueue.append(.exit(candidate))
          // Every entered candidate is either a retained key or was admitted by
          // the retained-key check below, so this lookup is structurally total.
          // swiftlint:disable:next force_unwrapping
          for parent in parentsByNode[candidate]!.reversed()
          where parentsByNode[parent] != nil {
            if visiting.contains(parent) { return true }
            if !visited.contains(parent) { workQueue.append(.enter(parent)) }
          }
        case let .exit(candidate):
          visiting.remove(candidate)
          visited.insert(candidate)
        }
      }
    }
    return false
  }

  package func isAncestor(_ ancestor: Node, of descendant: Node) -> Bool {
    var visited: Set<Node> = [descendant]
    var workQueue = Deque(parentsByNode[descendant] ?? [])
    while let candidate = workQueue.popFirst() {
      if candidate == ancestor { return true }
      guard visited.insert(candidate).inserted else { continue }
      workQueue.append(contentsOf: parentsByNode[candidate] ?? [])
    }
    return false
  }

  package func formsAntichain(_ nodes: [Node]) -> Bool {
    nodes.allSatisfy { candidate in
      isMaximal(candidate, among: nodes)
    }
  }

  package func maximalNodes(among candidates: [Node]) -> [Node] {
    let canonicalCandidates = IdentityCollection.stableUnique(
      candidates.sorted(by: areInIncreasingOrder),
      id: \.self
    )
    return canonicalCandidates.filter { isMaximal($0, among: canonicalCandidates) }
  }

  package var maximalNodes: [Node] {
    let nonmaximalNodes = Set(parentsByNode.values.joined())
    return parentsByNode.keys.filter { !nonmaximalNodes.contains($0) }
  }

  /// Returns starting nodes and their transitive parents in first-reached order.
  /// Referenced parents without a retained node are included but not expanded.
  package func reachableNodes(from startingNodes: [Node]) -> [Node] {
    var reached = OrderedSet<Node>()
    let canonicalStartingNodes = IdentityCollection.stableUnique(
      startingNodes.sorted(by: areInIncreasingOrder),
      id: \.self
    )
    var workQueue = Deque(canonicalStartingNodes)
    while let candidate = workQueue.popFirst() {
      guard reached.append(candidate).inserted else { continue }
      workQueue.append(contentsOf: parentsByNode[candidate] ?? [])
    }
    return Array(reached)
  }

  private func isMaximal(_ candidate: Node, among nodes: [Node]) -> Bool {
    !nodes.contains { other in
      candidate != other && isAncestor(candidate, of: other)
    }
  }
}

private enum CausalGraphVisit<Node> {
  case enter(Node)
  case exit(Node)
}
