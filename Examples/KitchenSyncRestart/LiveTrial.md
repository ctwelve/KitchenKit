# Personal Recipe delivery in Development

[KitchenMemory #355](https://github.com/ctwelve/KitchenMemory/issues/355) exercises
one owner's private Kitchen on two devices. The [signed local rehearsal](PersonalSync.md)
continues to run without requesting a fetch or send. Only the separate
[trial executable](Live/TrialHost.swift) performs the service exercise.

## Observed on 2026-12-23 UTC

KitchenKit branch `codex/355-personal-recipe-sync` merged `5ea56db` at
`7b34784`. [KitchenMemory `96fbbb6`](https://github.com/ctwelve/KitchenMemory/commit/96fbbb628d19d776949bb9d5f8820146ca5f474d)
provided Develop frameworks, profiles and entitlements. Its pin `9f08ade`
matches the branch's library sources, resources and manifest. UndoKit resolved
to 1.1.0. The final host sources are in `3c61d40`. Apple silicon Mac running
macOS 27.2.1 (26B131), physical iPhone running iOS 27.2.1, Xcode 27.3 (27C47)
and Apple Swift 6.4.4. Each phase launched a new signed process.

The maintainer authorized this Development run and cleanup. Both hosts
independently resolved the owner in `iCloud.net.ctwelve.dev.KitchenMemory`.
Their per-run proofs matched before the first write. A new export confirmed
25 definitions and `RestartRecipeSave.payload BYTES`. The
[existing mirroring records](PersonalSync.md#development-schema-comparison)
represent different parts of the history. We left those zones alone.
A second disposable private zone held one synthetic Save as a control,
using the same approved record type. No participants were added.

| Expected | Observed |
| --- | --- |
| Mac A creates one Save and obtains a service receipt | The initial host stopped on first sign-in. A diagnostic retry confirmed zero receipts and one pending Save. The corrected host checked the sign-in against the current user and the pinned owner. It restored the exact outbox, obtained one receipt and matched a server read-back in 0.821 s. |
| iPhone B fetches the Recipe and edits it | One fetched Save in 1.083 s. The ordinary repository produced a child Revision and a Selection observing the first. One send and matching read-back in 0.667 s. |
| A reopens and verifies the return edit | Two fetched records, one new Save in 0.380 s. The echoed first Save was idempotent. Two Revisions, one current Selection. |
| A withholds a third Save while B checks the server | One durable pending change with no authorized batch. B fetched an echo and no new Save. A separate zone read found exactly two Saves. |
| A reopens, revalidates and reconnects | The pending command survived. One receipt and matching read-back in 0.524 s. B fetched one new Save in 0.319 s. |
| Both devices reopen with the same history | Each checked three exact server commands against its own persisted journal and repository, including parent IDs, observed Selections and one Selection head. No duplicate effect or pending work. |
| Unrelated evidence stays intact | The control retained its change tag and payload. A separate local-only Kitchen with the same Recipe ID retained one Revision and had no CloudKit zone. |

Times measure individual manual operations including verification. They exclude
the time between launches. A server acknowledgement, a matching direct read,
a recipient's engine fetch and a reopened repository are separate observations.
The first run paused the transport in the Mac host while the network stayed
available. This proves withholding, persistence and replay across processes.
It does not measure radio loss, background delivery, simultaneous editing or
[two-account sharing](https://github.com/ctwelve/KitchenMemory/issues/348).

Both hosts removed their marked trial directories. A checked the contents of
its two receipted zones, removed them, confirmed absence and cleared the trial
subscription. A fresh export was byte-identical to preflight. Production and
the app's ordinary stores were outside the trial. The iPhone had no Develop
installation beforehand. We matched the trial host to its installation URL,
removed it and confirmed the previous absence of a Develop app.

## Repeat with separate approval

Obtain approval for the devices, synthetic Development records and cleanup
before every live trial. Export and compare the [Development schema](PersonalSync.md#development-schema-comparison).
Stop on a mismatch. Use a new random run UUID. Keep the owner comparison,
run IDs and raw console logs private. The iPhone host uses the Develop bundle
ID and will replace an installed Develop build. Check first and agree on
restoration. Never uninstall an existing user's app to clear trial files.

From this directory, set `KM` to the companion checkout and prepare its pinned
packages. Use this route only when the resolved KitchenKit library matches
the branch under test. This example changes the host alone.

```bash
BUILD=$(mktemp -d /private/tmp/Kitchen355.XXXXXXXX)
(
  cd "$KM" &&
  ruby Tools/kitchenkit-package.rb --resolve &&
  for sdk in macosx iphoneos; do
    destination=platform=macOS
    if [[ "$sdk" == iphoneos ]]; then destination=generic/platform=iOS; fi
    xcodebuild build -quiet -project KitchenMemory.xcodeproj -scheme KitchenMemory \
      -configuration Develop -destination "$destination" -derivedDataPath "$BUILD/$sdk" \
      -onlyUsePackageVersionsFromResolvedFile -clonedSourcePackagesDirPath "$KM/.build/SourcePackages" \
      -skipPackagePluginValidation || exit 1
  done
)
bash build-live.sh "$KM" macosx "$BUILD/macosx/Build/Products/Develop" "$BUILD/A"
bash build-live.sh "$KM" iphoneos "$BUILD/iphoneos/Build/Products/Develop-iphoneos" "$BUILD/B"
```

Install the signed iPhone host using Xcode's device tools. The Mac executable
is `$BUILD/A/PersonalTrial.app/Contents/MacOS/PersonalTrial`. On the phone use
`xcrun devicectl device process launch --device "$PHONE" --console net.ctwelve.dev.KitchenMemory`.
For both, append the arguments `development-355 <run-uuid> owner`. Compare the
two returned proofs privately. Stop before provisioning if either is missing
or they differ. For each subsequent command append
`development-355 <run-uuid> <phase> <matching-proof>`. Check the explicit
`Passed` line for the phase before continuing.

1. A runs `prepare`, then `stage`. B runs `edit`. A runs `receive`.
2. A runs `offline` with publishing disabled. B runs `isolated`.
3. A runs `reconnect`. B runs `confirm`. A runs `finishA` and B runs `finishB`.
4. B runs `cleanB` and A runs `cleanA`. Verify both even after a failed run
   for any role that created a marked directory. Restore the prior Develop
   installation or remove the disposable host if no Develop app was present.

On an interrupted A send with a durable pending checkpoint, `retryA` checks
for the exact server payload before resending the frozen Save. Never recreate
the Save to work around a missing receipt. A mismatch or unknown data during
cleanup requires inspection. Do not reset the container or delete other zones.
