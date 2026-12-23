#!/bin/bash
# Kitchen Memory
# Copyright © 2026 the Kitchen Memory contributors.
# SPDX-License-Identifier: MIT
set -euo pipefail
if [[ $# != 2 ]]; then
  echo "Usage: bash verify.sh <KitchenMemory checkout> <Develop/KitchenMemory.app or Mac .provisionprofile>" >&2
  exit 2
fi

here=$(cd "$(dirname "$0")" && pwd)
tools="$1/Tools/SessionCloudKitAcceptance"
entitlements="$tools/SessionCloudKitAcceptance.entitlements"
if [[ "$2" == *.provisionprofile ]]; then
  profile="$2"
else
  profile="$2/Contents/embedded.provisionprofile"
  test "$(plutil -extract CFBundleIdentifier raw "$2/Contents/Info.plist")" = net.ctwelve.dev.KitchenMemory
fi
test "$(/usr/libexec/PlistBuddy -c 'Print :com.apple.developer.icloud-container-environment' "$entitlements")" = Development
test "$(/usr/libexec/PlistBuddy -c 'Print :com.apple.developer.icloud-container-identifiers:0' "$entitlements")" = iCloud.net.ctwelve.dev.KitchenMemory
test "$(plutil -extract LSBackgroundOnly raw "$tools/Info.plist")" = true
test -f "$profile"
security cms -D -i "$profile" | plutil -extract Entitlements xml1 -o - - |
  grep -F '<string>FT9KDL728H.net.ctwelve.dev.KitchenMemory</string>' >/dev/null

# Link the checkout under test. A Develop app, when supplied, contributes only its profile.
build=(swift build --package-path "$here" --disable-automatic-resolution
       --scratch-path "${RESTART_BUILD:-$here/.build}"
       -Xlinker -rpath -Xlinker '@executable_path/../Frameworks')
"${build[@]}"
bin=$("${build[@]}" --show-bin-path)
identity=${KM_ACCEPTANCE_SIGNING_IDENTITY:-}
if [[ -z "$identity" ]]; then
  identity=$(security find-identity -v -p codesigning | awk -F '"' '/Apple Development/ && !seen {print $2; seen=1}')
fi
[[ "$identity" == "Apple Development:"* ]] || exit 1

scratch=$(mktemp -d /private/tmp/KitchenSyncRestart.XXXXXXXX)
cleanup() {
  if [[ -n "${id:-}" ]]; then "$host" "$id" clean "$trial" || echo "Fixture cleanup failed" >&2; fi
  rm -rf "$scratch"
}
id=
trap cleanup EXIT
app="$scratch/KitchenSyncRestart.app"
contents="$app/Contents"
host="$contents/MacOS/KitchenSyncRestart"
mkdir -p "$contents"/{MacOS,Frameworks,Resources}
cp "$tools/Info.plist" "$contents/Info.plist"
plutil -replace CFBundleExecutable -string KitchenSyncRestart "$contents/Info.plist"
plutil -replace CFBundleName -string "Kitchen Sync Restart" "$contents/Info.plist"
cp "$profile" "$contents/embedded.provisionprofile"
cp "$bin/KitchenSyncRestart" "$host"
for name in KitchenKit UndoKit; do
  library="lib$name.dylib"
  cp "$bin/$library" "$contents/Frameworks/"
  codesign --force --sign "$identity" --timestamp=none "$contents/Frameworks/$library"
done
for bundle in KitchenKit_KitchenKit.bundle UndoKit_UndoKitPersistence.bundle; do
  ditto "$bin/$bundle" "$contents/Resources/$bundle"
done
codesign --force --sign "$identity" --timestamp=none --entitlements "$entitlements" "$app"
codesign --verify --deep --strict "$app"
for trial in normal personal shared; do
  id=$(uuidgen)
  echo "Trial $trial"
  code=0
  "$host" "$id" stage "$trial" || code=$?
  expected=0
  if [[ "$trial" != normal ]]; then expected=75; fi
  if [[ $code != "$expected" ]]; then
    echo "Unexpected staging exit $code (expected $expected)" >&2
    exit 1
  fi
  echo "Staging process exited with expected status $code"
  "$host" "$id" recover "$trial"
  "$host" "$id" confirm "$trial"
  "$host" "$id" clean "$trial"
  id=
done
echo "Restart checks passed. No fetchChanges or sendChanges requested."

trial=roundtrip
id=$(uuidgen)
for phase in stage edit receive offline isolated reconnect confirm reopen clean; do
  "$host" "$id" "$phase" "$trial"
done
id=
echo "Personal round trip passed using a local relay. No CloudKit delivery measured."
