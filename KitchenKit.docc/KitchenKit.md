# ``KitchenKit``

Store and recover Recipe, Plan and Cooking Session evidence through one Swift package product.

## Overview

KitchenKit gives every Kitchen Memory client one importable module while keeping
four responsibilities locally explicit:

- Domain owns persistence-independent kitchen concepts and invariants.
- Import discovers and normalizes recipes without saving or presenting them.
- Logic owns product operations and workflow state.
- Persistence supplies storage and synchronization adapters behind domain-facing
  repository seams.

These names describe source organization and architectural responsibility; they
are not nested Swift namespaces. Clients use `import KitchenKit` and refer to
types by their natural names, such as ``Recipe`` and ``RecipeLibrary``.

Start in `Interface/Domain`, `Interface/Logic`, `Interface/Import`, or
`Interface/Persistence` to read the actual public declarations and their DocC.
Corresponding `Modules/` folders hold internal implementation, internal records,
and helpers. Some concrete Swift types retain bodies beside their declarations
to preserve private access and natural value semantics; the folder split does
not add indirection or change Swift visibility.

For two concrete examples, ``SchemaOrgRecipeImporter`` keeps its public capture
entry points in `Interface/Import` while `Modules/Import` owns bounded discovery,
normalization, and output accounting. ``CoreDataRecipeRepository`` keeps public
operations and transaction ownership in `Interface/Persistence`; its
`Modules/Persistence` helpers own payload mapping, authority reads/writes, and
Kitchen ownership. These are internal source boundaries, not additional products.

Start with ``Kitchen``, ``Recipe`` and ``RecipeRevision``, then follow a product
operation to its repository protocol. Importers return values for review
without writing to the library.

### Start a client

Select the KitchenKit library. SwiftPM supplies its dependencies and compiles
the versioned model into the package resource bundle. A disposable client can
start without a network adapter.

```swift
import KitchenKit

@MainActor func start() throws -> CoreDataRecipeRepository {
  let container = try KitchenMemorySchema.makeContainer(inMemory: true)
  let recipes = CoreDataRecipeRepository(modelContainer: container)
  try recipes.save(Kitchen(name: "Home"))
  return recipes
}
```

For a durable example, run `Examples/verify-client.sh`. It imports supplied
JSON-LD, publishes one delivery, pins a Planned Cook and starts a separate
Session. A second process retries those identities against the same store.
The client also verifies three isolated Kitchens across both launches.

Omit the URL importer from ``RecipeLibrary`` when a client needs no web
retrieval. Attempts to fetch then throw `CocoaError.featureUnsupported`.
Supplied documents, accepted Revisions, provenance and recovery remain available.
Pass ``RecipeImportService`` to enable the built-in retrieval policy.

### Open an independent local Kitchen

Use one file per independent Kitchen. After verifying eligibility, the host
supplies a Kitchen with an owner and a fresh file URL in an existing directory
to ``KitchenMemorySchema/createIndependentKitchen(_:at:)``. On refresh or
relaunch, use ``KitchenMemorySchema/openIndependentKitchen(at:id:ownerID:)``
with the expected Kitchen and owner identities. Reuse the returned container
for all repositories in that Kitchen. Keep the location with the same account.

The independent store rejects personal bootstrap, a change of owner and a
second Kitchen. A missing or mismatched store must be resolved explicitly.
These operations only open local data. The host remains responsible for
account verification. No shared CloudKit access is established.

### Editing a Recipe

Use ``FileRecipeEditingStore`` to keep drafts and delivery receipts together
across launches. ``VolatileRecipeEditingStore`` keeps the same atomic operation
in memory only. A custom ``RecipeEditingStoring`` implementation supports
ordinary drafts. Wrapping a file store through that protocol alone loses
receipt support. Exact delivery fails with `storageUnavailable` before any
write. Retain the request identity and retry with the original store.


``RecipeDrafts`` owns recoverable device-local drafts and publication. A live
``RecipeEditingDraft`` exposes a read-only ``RecipeEditSession`` snapshot.
Use identity-based ingredient operations or a ``RecipeIngredientTextEditing``
interface for ingredient changes. Native controls retain one interface for their
lifetime; completing a mode or replacing contents retires its transient history.

Apply changes to fields such as title, yield and instructions through
``RecipeEditingDraft/updateRecipeDetails(from:)`` with an edited session copy.
This preserves ingredients, captured metadata, language and classification.
``RecipeIngredientTextDraft`` contains recoverable wording, line identities, and
interpretation proposals; it is not part of a published ``RecipeRevision``.

### Choose the smallest entry point

| Task | Start with | Caller responsibility |
| --- | --- | --- |
| Read or change a maintained Recipe | ``RecipeLibrary`` | Supply repositories scoped to the same Kitchen; present failures and choices |
| Keep editing recoverable across relaunch | ``RecipeDrafts`` | Retain the collection and provide a device-local editing store |
| Parse captured recipe markup | ``SchemaOrgRecipeImporter`` | Acquire input, choose a candidate, and review it before Save |
| Retrieve a recipe webpage | ``RecipeImportService`` | Initiate acquisition explicitly and present import concerns |
| Scale a reading copy | ``RecipeScalingState`` | Choose an honest numeric yield basis and show unchanged-row reasons |
| Manage saved searches | ``SmartFolders`` | Preserve the observed definition when preparing changes |
| Plan a cook or record purchases | ``PlannedCooks`` | Present readiness and shopping choices for the selected Plan |
| Coordinate Undo and Redo | ``RecipeOrganizationHistory`` | Attach native presentation to the initiating scene |
| Record cooking activity | ``CookingSessions`` | Retain prepared intentions for retry and handle classified results |
| Implement storage | ``RecipeRepository`` / ``PlannedCookRepository`` / ``CookingSessionRepository`` | Preserve immutable command identities and evidence boundaries |

Domain and Import values can move across isolation boundaries when their types
are `Sendable`. Repository adapters, the live draft collection, and product
services that access those repositories use the main actor. `async` import
does not make an actor-bound repository safe to access from a background task.

### Parse without saving

This example consumes an already captured JSON-LD document. It performs no
network request and creates no Recipe:

```swift
import Foundation
import KitchenKit

func inspectCapturedRecipe() -> RecipeImportResult {
    let markup = """
    {"@context":"https://schema.org","@type":"Recipe",
     "name":"Toast","recipeIngredient":["1 slice bread"],
     "recipeInstructions":["Toast the bread."]}
    """
    return SchemaOrgRecipeImporter().importJSONLD(Data(markup.utf8))
}
```

Inspect ``RecipeImportResult/candidates`` and
``RecipeImportResult/diagnostics`` together. Resource-limit failures can reject
the operation's candidates rather than return a partially accepted result.
Source snapshots preserve captured evidence; they do not establish that the
website's claims are true. ``RecipeImportService`` turns candidates into
reviewable ``RecipeImportOption`` values, and ``RecipeDrafts`` can retain them
before the person accepts an import for editing.

### Edit through the retained draft

A `RecipeEditSession` is a value. Mutating a local copy alone does not notify
the retained draft or persist it. Submit non-ingredient changes through the
live draft's interface:

```swift
import KitchenKit

@MainActor
func beginRecipe(in drafts: RecipeDrafts) -> RecipeEditingDraft? {
    guard let draft = drafts.begin() else { return nil }
    var details = draft.session
    details.title = "Toast"
    draft.updateRecipeDetails(from: details)
    return draft
}
```

`begin()` can return a draft even when its initial persistence attempt fails;
present the collection's storage status and check persistence before leaving.
Save freezes one command before submission. Retrying that pending Save uses
the same identity and contents. ``RecipeDrafts/Publication`` distinguishes
accepted publication from successful local draft cleanup, so a cleanup failure
must not be presented as proof that the Recipe was never saved.

For native ingredient text, retain one ``RecipeIngredientTextEditing`` for the
control's lifetime, forward UTF-16 replacements, and end it on teardown. The
control owns marked text, selection, and native Undo/Redo delivery. KitchenKit
owns the matching semantic snapshots. Recreate the control when
``RecipeEditingDraft/ingredientTextEditorID`` changes so delayed callbacks cannot
mutate replacement contents.

### Scale a transient reading value

```swift
import KitchenKit

func doubledIngredient(_ ingredient: RecipeIngredient) -> ScaledRecipeIngredient? {
    let yield = RecipeYield(
        quantity: QuantityExpression(
            kind: .exact, lowerBound: RationalQuantity(numerator: 2)
        ),
        originalText: "2 servings"
    )
    var reading = RecipeScalingState(recipeYield: yield)
    reading.adjustWorkingYield(by: 2)
    guard let scale = reading.scale else { return nil }
    return ingredient.scaled(using: scale)
}
```

The maintained ingredient remains untouched. Examine
``ScaledRecipeIngredient/status``: fixed quantities, uncertain text, display
overrides, manual-review choices, and arithmetic failures have explicit reasons
for retaining their authored amounts. Scaling does not infer units or convert
a textual yield into a numeric one.

### Prepare working amounts for an Active Session

Use ``CookingSessionProjection/workingScale(replacingAmountsWith:)`` to prepare
a complete replacement from the immutable Execution Snapshot. Pass an absolute
``RecipeScale`` using one of the authored numeric yield bases. For a range,
pass the cook's selected endpoint. The accepted working yield and exact factor
together retain that basis across reopening. For a missing or nonnumeric
yield, use a base of one to express the factor. The resulting replacement
contains no serving yield. Start captures the authored yield when no explicit
scale is supplied and requires an authored numeric basis for an explicit scale.

Each pinned component occurrence uses its own captured multiplier. Fixed,
textual, and manual-review quantities keep their authored amounts. Package
sizes, units, and cooking instructions remain in the snapshot. An arithmetic
failure or competing ingredient choices prevents preparation of a replacement.

Pass a changed proposal to ``RecipeOrganizationHistory`` when the Session has
one agreed prior working scale. Undo and Redo restore whole values with fresh
Facts. For a working-scale conflict, use ``CookingSessions/perform(_:)`` with the
explicit resolution and the observed conflict IDs. Clients own editing,
confirmation, and command delivery.

### Preparation, acceptance, and transport

Recipe Save, Selection, Folder, Tag, and Cooking Session commands carry stable
identities and observed evidence. Preparation captures an intention against
what the caller observed; repository acceptance validates the relevant current
evidence. A stale screen is not authorization to overwrite newer evidence.

``CookingSessions`` reads retained evidence through
``SessionEvidenceProjector``. A result can be a usable Session, temporarily
unavailable material, or evidence requiring Recovery. Those distinctions remain
meaningful after local writes and partial CloudKit delivery. A view disappearing
does not Stop or Finish a Session; only an explicit accepted intention does.
The application owns its pending-command outbox and retry presentation.

``KitchenMemorySchema`` loads the compiled Core Data model from KitchenKit.
Use its container factory to compose the repositories.
Its default container is local-only; personal CloudKit requires the default
durable store and explicit synchronization selection. A successful local save
does not prove upload, download, convergence, or migration of arbitrary alpha
data. Domain callers receive values and classified evidence, never live
managed objects.

## Topics

### Domain Foundations

- ``Kitchen``
- ``Recipe``
- ``RecipeRevision``
- ``StableIdentifier``

### Folder Organization

- ``Folder``
- ``FolderLibrary``
- ``FolderIntent``
- ``FolderCommand``
- ``FolderCollision``
- ``FolderCheckpoint``
- ``FolderRepository``

### Tag Organization

- ``Tag``
- ``TagLibrary``
- ``TagIntent``
- ``TagCommand``
- ``TagCollision``
- ``TagCheckpoint``
- ``TagRepository``

### Recipe Content

- ``RecipeSource``
- ``RecipeYield``
- ``IngredientSection``
- ``RecipeIngredient``
- ``InstructionSection``
- ``InstructionStep``

### Product Logic

- ``RecipeLibrary``
- ``RecipeDraft``
- ``RecipeDrafts``
- ``RecipeEditingDraft``
- ``RecipeEditSession``
- ``RecipeIngredientTextDraft``
- ``RecipeIngredientTextEditing``
- ``RecipeScalingState``
- ``ScaledRecipeIngredient``
- ``CookingSessions``
- ``IngredientMeasurementConversion``
- ``PlannedCooks``
- ``SmartFolders``
- ``RecipeOrganizationHistory``
- ``RecipeImportDelivery``

### Import

- ``RecipeImportService``
- ``RecipeURLImporter``
- ``SchemaOrgRecipeImporter``
- ``RecipeImportResult``

### Persistence

- ``RecipeRepository``
- ``PlannedCookRepository``
- ``CookingSessionRepository``
- ``KitchenMemorySchema``
- ``RecipeEditingStoring``
- ``FileRecipeEditingStore``
- ``KitchenMemoryStoreSynchronization``

### Cooking Session Evidence

- ``SessionEvidence``
- ``SessionEvidenceProjector``
- ``SessionProjectionResult``
- ``CookingSessionProjection``
