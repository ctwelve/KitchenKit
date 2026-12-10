# KitchenKit

KitchenKit is a source Swift package for macOS 27 and iOS 27. Select the dynamic
library product **KitchenKit** and use `import KitchenKit`. The package declares
Algorithms, Collections and UndoKit. SwiftPM resolves Numerics through Algorithms.
A host that uses native UndoKit history or Collections directly declares those
dependencies too. No application sources or custom header paths are required.

Read the [DocC tour](KitchenKit.docc/KitchenKit.md) for entry points. Run
`swift test` with Xcode 27 and `Examples/verify-client.sh` for an ordinary
consumer that creates and reopens disposable storage. The script also accepts
a Git URL and a full revision to check the published source from a fresh client.
Use `Examples/Companion` as an executable example, never against a real store.

## Ownership

- `Interface/` and `Modules/` organize Domain, Import, Logic and Persistence.
  Start with the documented declarations. Public values live in KitchenKit.
- `Libraries/KitchenEvidence` implements stable identity, duplicate detection and
  causal traversal. It cannot call a repository or infer a product policy.
- `Libraries/KitchenDocuments` admits bounded HTML and JSON-LD. It takes bytes
  and limits without access to Kitchen types, transport or storage. Both
  libraries use package access. Neither is a client product.
- `Resources/Persistence` owns the versioned Core Data model. Always open it via
  `KitchenMemorySchema`. The host supplies signing, entitlements, owner admission
  and the intended synchronization policy. No schema initializer ships here.
- `Tests/` owns the unhosted XCTest suite, HTML fixtures and property-test seeds.
  Kitchen Memory runs these tests for local coverage and during Cloud checkout.

Changes to model versions, owner isolation, publication evidence, retry semantics
and accepted content require matching tests. Preserve the MIT license and the
notices for each dependency when distributing a host.
