# KitchenKit

KitchenKit is a source Swift package for macOS 27 and iOS 27. Select the dynamic
library product **KitchenKit** and use `import KitchenKit`. The package declares
Algorithms, Collections and UndoKit. SwiftPM resolves Numerics through Algorithms.
A host that uses native UndoKit history or Collections directly declares those
dependencies too. The UndoKit requirement accepts 1.1.x, starting at 1.1.0.
No application sources or custom header paths are required.

Keep passing the original scene history URL to `RecipeOrganizationHistory.open`.
On first open of a V1 history, KitchenKit uses UndoKit’s migration API, retains
the original in the adjacent `.retired` directory and reopens the converted
store under the same working identity. Preserve the whole scene directory,
including the active-store marker and pending delivery files, across restarts.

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

## When to split a module

For every proposed split, name the misuse it prevents, the rule you can test
through its interface and the decisions callers can stop making. For example,
[KitchenDocuments](Libraries/KitchenDocuments/Interface/BoundedJSONLDDocument.swift)
checks JSON-LD structure without access to Kitchen data. The
[import tests](Tests/Import/SchemaOrgRecipeImporterTests.swift) verify that a
valid document exceeding the configured depth produces a diagnostic and no
Recipe candidates. Hosts can rely on this check without maintaining a scanner.

Use a private target when Swift can enforce a useful dependency or access
rule. Check permitted use and forbidden access. Keep the work with one owner
if separating it would expose transaction state or force callers to repeat
the same checks. Preserve the single `import KitchenKit` entry point.
