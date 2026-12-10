// Kitchen Memory
// Copyright © 2026 the Kitchen Memory contributors.
// SPDX-License-Identifier: MIT

import Foundation
import KitchenEvidence

extension ProjectionBuilder {
    func makeProjection(
        snapshot: ExecutionSnapshot,
        facts: [DecodedFact],
        targets: [UUID: SessionProgressTarget],
        parents: [UUID: [UUID]]
    ) -> CookingSessionProjection {
        let lifecycle = lifecycle(facts: facts, parents: parents)
        let progress = progress(
            facts: facts,
            baseline: snapshot.continuationBaseline?.progress ?? [],
            targets: targets,
            parents: parents
        )
        let workingScale = workingScale(facts: facts, snapshot: snapshot, parents: parents)
        let entries = entries(
            facts: facts,
            baseline: snapshot.continuationBaseline?.entries ?? [],
            targets: targets,
            parents: parents
        )
        let photoState = photoState(facts: facts, parents: parents)
        let outcome = outcome(facts: facts, parents: parents)
        return CookingSessionProjection(
            id: evidence.sessionID,
            snapshot: snapshot,
            startedAt: evidence.roots.first?.startedAt,
            sourceSessionID: evidence.roots.first?.sourceSessionID,
            sourceClosureID: evidence.roots.first?.sourceClosureID,
            lifecycle: lifecycle,
            progress: progress.values,
            workingScale: workingScale.value,
            entries: entries.values,
            photos: photoState.values,
            outcome: outcome.value,
            conflicts: progress.conflicts
                + workingScale.conflicts
                + entries.conflicts
                + outcome.conflicts
                + photoState.conflicts
        )
    }

    func validPhotoHistories(facts: [DecodedFact], parents: [UUID: [UUID]]) -> Bool {
        var attached: [SessionPhoto.ID: (SessionPhoto, UUID)] = [:]
        for fact in facts {
            guard case let .sessionPhoto(.attach(values)) = fact.payload else { continue }
            for photo in values {
                guard attached.updateValue((photo, fact.evidence.id.rawValue), forKey: photo.id) == nil else {
                    return false
                }
            }
        }
        let graph = causalGraph(parents)
        return facts.allSatisfy { fact in
            let changes: [SessionPhotoReplacement]
            switch fact.payload {
            case let .sessionPhoto(.change(replacements)):
                changes = replacements
            case let .sessionPhoto(.resolve(resolution)):
                guard validPhotoResolution(resolution, in: fact, among: facts, graph: graph) else { return false }
                changes = [resolution.replacement]
            default:
                return true
            }
            return changes.allSatisfy { change in
                guard let (original, initialFact) = attached[change.id],
                      graph.isAncestor(initialFact, of: fact.evidence.id.rawValue) else { return false }
                return change.photo.map {
                    $0.digest == original.digest && $0.sourceSessionID == original.sourceSessionID
                } ?? true
            }
        }
    }

    private func validPhotoResolution(
        _ resolution: SessionPhotoConflictResolution, in fact: DecodedFact, among facts: [DecodedFact],
        graph: CausalGraph<UUID>
    ) -> Bool {
        let cone = Set(graph.reachableNodes(from: fact.heads))
        let ancestors = facts.compactMap { candidate -> (id: UUID, replacement: SessionPhotoReplacement)? in
            let id = candidate.evidence.id.rawValue
            guard cone.contains(id),
                  let replacement = photoChanges(in: candidate).first(where: { $0.id == resolution.replacement.id })
            else { return nil }
            return (id, replacement)
        }
        let frontier = Set(graph.maximalNodes(among: ancestors.map(\.id)))
        guard frontier == Set(resolution.observedFactIDs.map(\.rawValue)) else { return false }
        let choices = ancestors.filter { frontier.contains($0.id) }.map(\.replacement.photo)
        return !allEqual(choices) && (resolution.replacement.photo.map { choices.contains($0) } ?? true)
    }

    private func photoState(facts: [DecodedFact], parents: [UUID: [UUID]])
        -> (values: [SessionPhoto], conflicts: [SessionConflict]) {
        let photoFacts = facts.filter { $0.kind == .sessionPhoto }
        let rows = photoFacts.flatMap { fact in photoChanges(in: fact).map { ($0.id, fact) } }
        let groups = Dictionary(grouping: rows, by: \.0)
        var values: [SessionPhoto] = []
        var conflicts: [SessionConflict] = []
        for id in groups.keys.sorted(by: { uuidOrder($0.rawValue, $1.rawValue) }) {
            guard let group = groups[id] else { continue }
            let maximal = maximalFacts(group.map(\.1), parents: parents).sorted(by: decodedFactOrder)
            let candidates = maximal.map { fact in photoChanges(in: fact).first { $0.id == id }?.photo }
            if allEqual(candidates) {
                if let first = candidates.first, let photo = first { values.append(photo) }
            } else {
                conflicts.append(.photo(id: id, factIDs: maximal.map(\.evidence.id), values: candidates))
            }
        }
        return (values, conflicts)
    }

    private func photoChanges(in fact: DecodedFact) -> [SessionPhotoReplacement] {
        switch fact.payload {
        case let .sessionPhoto(.attach(values)): values.map { .init(id: $0.id, photo: $0) }
        case let .sessionPhoto(.change(values)): values
        case let .sessionPhoto(.resolve(resolution)): [resolution.replacement]
        default: []
        }
    }

    func lifecycle(facts: [DecodedFact], parents: [UUID: [UUID]]) -> SessionLifecycle {
        let lifecycleFacts = facts.filter { $0.kind == .stop || $0.kind == .resume }
        let maximal = maximalFacts(lifecycleFacts, parents: parents)
        guard !maximal.isEmpty else { return .active }
        // Concurrent Resume keeps independent work Active; a later observed Stop
        // still dominates it causally. Timestamp order never elects lifecycle.
        return maximal.contains(where: { $0.kind == .resume }) ? .active : .stopped
    }

    func progress(
        facts: [DecodedFact],
        baseline: [SessionProgress],
        targets: [UUID: SessionProgressTarget],
        parents: [UUID: [UUID]]
    ) -> (values: [SessionProgress], conflicts: [SessionConflict]) {
        let progressFacts = facts.filter { $0.kind == .progress }
        let groups = Dictionary(grouping: progressFacts) { $0.evidence.targetSnapshotElementID! }
        var values: [SessionProgress] = []
        var conflicts: [SessionConflict] = []
        for targetID in groups.keys.sorted(by: uuidOrder) {
            guard let target = targets[targetID], let group = groups[targetID] else { continue }
            let maximal = maximalFacts(group, parents: parents).sorted(by: decodedFactOrder)
            let states = maximal.compactMap { fact -> SessionProgressState? in
                guard case let .progress(state) = fact.payload else { return nil }
                return state
            }
            let distinct = Set(states)
            let state = distinct.count == 1 ? states[0] : nonhidingState(for: target)
            values.append(SessionProgress(target: target, state: state))
            if distinct.count > 1 {
                conflicts.append(
                    .progress(
                        target: target,
                        factIDs: maximal.map(\.evidence.id),
                        states: states
                    )
                )
            }
        }
        let changedTargets = Set(groups.keys)
        values += baseline.filter { !changedTargets.contains($0.target.rawIdentifier) }
        values.sort { uuidOrder($0.target.rawIdentifier, $1.target.rawIdentifier) }
        return (values, conflicts)
    }

    func workingScale(
        facts: [DecodedFact],
        snapshot: ExecutionSnapshot,
        parents: [UUID: [UUID]]
    ) -> (value: SessionWorkingScale?, conflicts: [SessionConflict]) {
        let scaleFacts = maximalFacts(
            facts.filter { $0.kind == .workingScale },
            parents: parents
        ).sorted(by: decodedFactOrder)
        guard !scaleFacts.isEmpty else {
            return (
                snapshot.continuationBaseline?.workingScale ?? snapshot.initialWorkingScale,
                []
            )
        }
        let values = scaleFacts.compactMap { fact -> SessionWorkingScale? in
            guard case let .workingScale(value) = fact.payload else { return nil }
            return value
        }
        guard allEqual(values) else {
            return (
                nil,
                [.workingScale(factIDs: scaleFacts.map(\.evidence.id), values: values)]
            )
        }
        return (values[0], [])
    }

    func validEntryHistories(
        facts: [DecodedFact],
        snapshot: ExecutionSnapshot,
        parents: [UUID: [UUID]]
    ) -> Bool {
        let entryFacts = facts.filter { $0.kind == .sessionEntry }
        let baselineIDs = Set(snapshot.continuationBaseline?.entries.map(\.entry.id) ?? [])
        return entryFacts.allSatisfy { fact in
            guard case let .sessionEntry(operation) = fact.payload else { return false }
            switch operation {
            case .submit:
                return true
            case let .revise(entryID, _), let .withdraw(entryID):
                return baselineIDs.contains(entryID) || entryFacts.contains { possibleSubmit in
                    guard case let .sessionEntry(.submit(submittedID, _)) = possibleSubmit.payload,
                          submittedID == entryID
                    else { return false }
                    return isAncestor(
                        possibleSubmit.evidence.id.rawValue,
                        of: fact.evidence.id.rawValue,
                        parents: parents
                    )
                }
            }
        }
    }

    func entries(
        facts: [DecodedFact],
        baseline: [SessionContinuationEntry],
        targets: [UUID: SessionProgressTarget],
        parents: [UUID: [UUID]]
    ) -> (values: [SessionEntry], conflicts: [SessionConflict]) {
        let keyedFacts = facts.compactMap { fact -> (SessionEntry.ID, DecodedFact)? in
            guard case let .sessionEntry(operation) = fact.payload else { return nil }
            return (operation.entryID, fact)
        }
        let groups = Dictionary(grouping: keyedFacts, by: \.0)
        var values: [SessionEntry] = []
        var conflicts: [SessionConflict] = []
        for entryID in groups.keys.sorted(by: { uuidOrder($0.rawValue, $1.rawValue) }) {
            guard let group = groups[entryID] else { continue }
            let maximal = maximalFacts(group.map(\.1), parents: parents).sorted(by: decodedFactOrder)
            let candidates = maximal.compactMap { entryValue(fact: $0, targets: targets) }
            if allEqual(candidates) {
                if case let .present(entry) = candidates[0] { values.append(entry) }
            } else {
                conflicts.append(
                    .entry(
                        entryID: entryID,
                        factIDs: maximal.map(\.evidence.id),
                        values: candidates
                    )
                )
            }
        }
        let changedEntryIDs = Set(groups.keys)
        values += baseline.map(\.entry).filter { !changedEntryIDs.contains($0.id) }
        values.sort { uuidOrder($0.id.rawValue, $1.id.rawValue) }
        return (values, conflicts)
    }

    func outcome(
        facts: [DecodedFact],
        parents: [UUID: [UUID]]
    ) -> (value: SessionOutcome?, conflicts: [SessionConflict]) {
        let outcomeFacts = maximalFacts(
            facts.filter { $0.kind == .sessionOutcome },
            parents: parents
        ).sorted(by: decodedFactOrder)
        guard !outcomeFacts.isEmpty else { return (nil, []) }
        let values = outcomeFacts.compactMap { fact -> SessionOutcomeConflictValue? in
            guard case let .sessionOutcome(change) = fact.payload else { return nil }
            switch change {
            case let .set(value): return .value(value)
            case .clear: return .cleared
            }
        }
        guard allEqual(values) else {
            return (nil, [.outcome(factIDs: outcomeFacts.map(\.evidence.id), values: values)])
        }
        if case let .value(value) = values[0] { return (value, []) }
        return (nil, [])
    }

    private func entryValue(
        fact: DecodedFact,
        targets: [UUID: SessionProgressTarget]
    ) -> SessionEntryConflictValue? {
        guard case let .sessionEntry(operation) = fact.payload else { return nil }
        switch operation {
        case let .submit(entryID, text), let .revise(entryID, text):
            return .present(
                SessionEntry(
                    id: entryID,
                    target: fact.evidence.targetSnapshotElementID.flatMap { targets[$0] },
                    text: text
                )
            )
        case .withdraw:
            return .withdrawn
        }
    }

    private func allEqual<Value: Equatable>(_ values: [Value]) -> Bool {
        guard let first = values.first else { return true }
        return values.dropFirst().allSatisfy { $0 == first }
    }

    private func nonhidingState(for target: SessionProgressTarget) -> SessionProgressState {
        switch target {
        case .ingredient: .ingredient(.open)
        case .instruction: .instruction(.open)
        }
    }
}
