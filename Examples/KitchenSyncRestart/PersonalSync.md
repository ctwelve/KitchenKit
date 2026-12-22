# Rehearse a personal Recipe round trip

[KitchenMemory #355](https://github.com/ctwelve/KitchenMemory/issues/355)
requires two devices on one Development account. This signed Mac rehearsal
covers the local part of that trial. **Live delivery remains unverified.**

Run the [signed restart command](README.md#repeat-the-signed-trial). It runs
both experiments in a background-only host. Every phase starts a new process.
The script deletes its disposable stores, archived records and signed host on
completion. No account identifiers, Recipe contents or local paths are needed
in the results.

## What crosses between stores

A and B use separate independent Core Data stores, separate command journals
and separate CKSyncEngine checkpoints. The host supplies the same synthetic
owner and disposable Kitchen ID to each. The ordinary KitchenKit repository
creates and reads the Recipe. Each edit takes its parent and observed Selection
from the local repository.

Automatic sync is off. The host asks the delegate to build one batch scoped
to the trial Kitchen. A file relay archives the resulting CKRecord and
acknowledges it locally. The other process unarchives the record, checks the
zone, identity, Kitchen and owner, then submits the complete Save to KitchenKit.
The final comparison reads both journals only after independently verifying
each reopened store.

## Signed rehearsal on 2026-12-22 UTC

KitchenKit base `fde0633`, KitchenMemory signing fixtures matching `240506e`.
Apple silicon Mac, macOS 27.2.1 (26B131), Xcode 27.3 (27C47), Swift 6.4.4.
The host uses the Development entitlement for `iCloud.net.ctwelve.dev.KitchenMemory`.
A clean build and a repeat run with the installed Mac profile passed the
three restart cases and all phases below. Both runs completed cleanup.

| Phase | Expected result | Observed |
| --- | --- | --- |
| A creates a Recipe | One scoped Save, no export for another local-only Kitchen with the same Recipe ID | Passed |
| B receives and edits | Reject a foreign zone, an unrelated marker, a changed owner and an altered replay. Exact duplicate delivery produces one Revision | Passed |
| A reopens | The returned edit selects Revision 2. Revision 1 remains its ancestor | Passed |
| Simulated disconnection | A persists a third Save with no grant. Its engine retains one pending change, offers no batch and B still sees two Revisions | Passed |
| Simulated reconnection | Restore that pending change before verification, then relay one Save. Duplicate delivery and a late replay of the first Save preserve Revision 3 | Passed |
| Both reopen | Identical commands, parents and observed Selections, three Revisions, one Selection head, both queues empty, unrelated private marker and local-only Recipe intact | Passed |

The trial exercises one ordered chain plus duplicate delivery. It does not
measure network delay, service acknowledgements, real account transitions,
simultaneous edits or arbitrary interruption between a repository write and
a journal write. The [restart trials](README.md#what-counts-as-recovery)
separately interrupt the first engine checkpoint.

## Development schema comparison

A read-only export on 2026-12-22 UTC contained 23 Core Data record types
and `Users`. To repeat the metadata check with an authorized management token
already configured, run the following outside the signed host.

```bash
BUILD=$(mktemp -d /private/tmp/KitchenSchema.XXXXXXXX)
xcrun cktool export-schema --team-id FT9KDL728H \
  --container-id iCloud.net.ctwelve.dev.KitchenMemory --environment development \
  --output-file "$BUILD/development.ckdb"
grep 'RECORD TYPE' "$BUILD/development.ckdb"
```

| Rehearsal value | Existing Development representation |
| --- | --- |
| Kitchen and owner | `CD_KitchenRecord` and `CD_KitchenOwnershipRecord` carry separate identity and ownership data. |
| Recipe content | `CD_RecipeRecord`, `CD_RecipeRevisionRecord` and related rows carry identity and authored content. |
| Save and parent set | `CD_RecipeSaveRecord` carries ancestry, a manifest and a digest. It has no field for a complete Recipe command. |
| Selection | `CD_RecipeSelectionRecord` separately names the chosen Revision and observed frontier. |
| Local relay | `RestartRecipeSave.payload` holds the whole synthetic command and its context. Both that type and the local `PrivateMarker` control are absent from the export. |

**Stop before live writes.** Keep the existing [Core Data record meanings](https://developer.apple.com/documentation/coredata/reading-cloudkit-records-for-core-data)
and app mirroring intact. A custom zone alone does not supply the missing
record definitions. The local fixture names and payloads are experimental.
No schema change is authorized by #355.

Before a live exercise, agree on a separate direct record representation and
verify the required definitions in Development. Obtain specific approval for
a disposable zone, synthetic records, an unrelated control and cleanup on
two devices signed into the same account. Verify the owner independently on
both devices. Record actual send results, the receiving device's fetched
history, return edit, disconnect and reconnect, unchanged control, local-only
isolation and cleanup. Keep [two-account sharing](https://github.com/ctwelve/KitchenMemory/issues/348)
separate.
