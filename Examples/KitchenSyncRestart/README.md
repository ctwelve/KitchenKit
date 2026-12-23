# Recover pending Recipe Saves across a process exit

This standalone Mac experiment for [KitchenMemory #354](https://github.com/ctwelve/KitchenMemory/issues/354)
tests one private and one shared CKSyncEngine using the same adapter. Each Kitchen
has its own local Core Data store. Both Kitchens deliberately have the same
default ID and different owners. The executable lives outside KitchenKit's
library and the app targets.

The same command also runs the [local rehearsal for KitchenMemory #355](PersonalSync.md).
It passes archived batches between two independent stores on one Mac.
For the separately signed Mac and iPhone host and measured service results,
see the [Development trial](LiveTrial.md).

## Repeat the signed trial

Use Xcode 27 on a Mac with a local Apple Development identity and a matching
Kitchen Memory Development profile. From this directory, set `KM` to a
KitchenMemory checkout. A checkout with the signing fixtures at `240506e`
works. If a signed Develop build is already available, pass its app path
as the second argument to the last command and skip the build. An installed
Mac Development profile also works directly with
`bash verify.sh "$KM" "/path/to/profile.provisionprofile"`.

```bash
export KM=/path/to/KitchenMemory
BUILD=$(mktemp -d /private/tmp/KitchenRestart.XXXXXXXX)
(
  cd "$KM" &&
  ruby Tools/kitchenkit-package.rb --resolve &&
  xcodebuild build -quiet -project KitchenMemory.xcodeproj -scheme KitchenMemory \
    -configuration Develop -destination 'platform=macOS' \
    -derivedDataPath "$BUILD/dev" -onlyUsePackageVersionsFromResolvedFile \
    -clonedSourcePackagesDirPath "$KM/.build/SourcePackages" -skipPackagePluginValidation
)
RESTART_BUILD="$BUILD/client" bash verify.sh "$KM" "$BUILD/dev/Build/Products/Develop/KitchenMemory.app"
```

The script builds KitchenKit from the local checkout with SwiftPM. It takes
only the provisioning profile from the app build and reuses the Development
entitlements and background-only property list from the acceptance tools.
Set `KM_ACCEPTANCE_SIGNING_IDENTITY` to the full Apple Development identity
name if the first available one is unsuitable. The script verifies the code
signature and runs the executable directly. It cleans each disposable trial
and its signed host. The caller owns the build directory.

## What counts as recovery

1. The first process writes two synthetic Recipe Saves. Each store has a
   separate file holding its exact pending command. A test digest covers
   those bytes before staging. Each delegate persists its own opaque engine
   checkpoint separately.
2. The next process checks the native pending changes **before** reconciliation.
   A missing checkpoint is expected only on the interrupted side. The adapter
   must withhold a batch even when given the pending ID explicitly. Injected
   access checks exercise unavailable verification, a changed account, a wrong
   Kitchen or owner, reader access and the wrong role for the database.
3. After verifying the original owner or contributor, reconcile twice.
   Require one matching record in its original zone, the exact frozen bytes
   and the original Recipe, Revision and Selection. Before retrying the
   original command, change its timestamp while reusing the Save ID. KitchenKit
   must report a Save collision. An exact retry must leave a single Revision
   and Selection. Suspending access must withhold the batch again.
4. A third process reopens both stores. Both engines must restore their
   pending Saves from the published checkpoints without requeuing either.

## Signed results on 2026-12-13

macOS 27.2.1, Apple silicon, Xcode 27.2 (27B52), Swift 6.4.2.
KitchenKit base `0090131`. KitchenMemory signing fixtures match `240506e`.

| First process | Private queue on second launch | Shared queue on second launch | Third launch |
| --- | --- | --- | --- |
| Normal exit | Restored one | Restored one | Both restored one each |
| Interrupted private checkpoint | Rebuilt one | Restored one | Both restored one each |
| Interrupted shared checkpoint | Restored one | Rebuilt one | Both restored one each |

The fault writes half of the first checkpoint to a scratch file and exits
immediately with status 75 before publishing the checkpoint. The other
database already has a complete checkpoint. The harness checks the exit
status, the interrupted file and the empty native queue before rebuilding.
All three scenarios passed, including the negative access and collision checks.

## Limits

The signed processes use the native engine state, state-update callbacks and
batch builder. The probe calls the delegate's batch logic directly. Automatic
sync is disabled. It requests no fetch, send, invitation or schema operation.
Account and permission results are synthetic. There is no remote receipt.

This covers interruption after the local Save is durable and before the first
engine checkpoint is published. It leaves interruption during the local write,
corruption of an already published checkpoint, multiple pending commands per
Kitchen and live service delivery untested. The next separate trial is
[personal sync across devices](https://github.com/ctwelve/KitchenMemory/issues/355).
