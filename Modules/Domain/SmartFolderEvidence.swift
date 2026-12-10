// Kitchen Memory
// Copyright © 2026 the Kitchen Memory contributors.
// SPDX-License-Identifier: MIT

import Foundation
import KitchenEvidence

struct SmartFolderEvidence {
  let folder: SmartFolder
  let operations: [SmartFolderOperation]
  let graph: CausalGraph<SmartFolderOperation.ID>

  init(id: SmartFolder.ID, operations input: [SmartFolderOperation]) throws {
    typealias Operation = SmartFolderOperation
    let ordered: (Operation.ID, Operation.ID) -> Bool = { $0.rawValue.uuidString < $1.rawValue.uuidString }
    let operations: [Operation]
    switch IdentityCollection.coalesce(input, id: \.id, orderedBy: { ordered($0.id, $1.id) }) {
    case .collision: throw SmartFolderError.operationCollision
    case .coalesced(let coalesced): operations = coalesced
    }
    guard operations.allSatisfy({ $0.folderID == id && !$0.choices.isEmpty }),
          operations.filter({ $0.parents.isEmpty }).count <= 1 else { throw SmartFolderError.invalidEvidence }
    let byID = Dictionary(uniqueKeysWithValues: operations.map { ($0.id, $0) })
    let parents = byID.mapValues(\.parents)
    let graph = CausalGraph(parentsByNode: parents, orderedBy: ordered)
    guard !graph.containsCycle else { throw SmartFolderError.invalidEvidence }

    let ready = operations.filter { operation in
      graph.reachableNodes(from: [operation.id]).allSatisfy { byID[$0] != nil }
    }
    let readyGraph = CausalGraph(parentsByNode: Dictionary(uniqueKeysWithValues: ready.map { ($0.id, $0.parents) }),
                                 orderedBy: ordered)
    let heads = readyGraph.maximalNodes
    let headIDs = Set(heads)
    var choices: [Operation.Choice] = []
    let candidates = ready.lazy.filter { headIDs.contains($0.id) }.flatMap(\.choices)
    for value in candidates where !choices.contains(value) { choices.append(value) }
    self.operations = ready
    self.graph = readyGraph
    self.folder = SmartFolder(id: id, frontier: heads, variants: choices,
                              evidenceIncomplete: ready.count != operations.count)
  }
}
