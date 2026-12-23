#!/bin/bash
# Kitchen Memory
# Copyright © 2026 the Kitchen Memory contributors.
# SPDX-License-Identifier: MIT

# Build only. No install, launch, schema change or remote request.
set -euo pipefail
if [[ $# != 4 ]]; then
  echo "Usage: bash build-live.sh <KitchenMemory> <macosx|iphoneos> <Develop products> <new output directory>" >&2
  exit 2
fi
here=$(cd "$(dirname "$0")" && pwd)
km=$(cd "$1" && pwd)
products=$(cd "$3" && pwd)
tools="$km/Tools/SessionCloudKitAcceptance"
sdk=$2
mkdir "$4"
app="$(cd "$4" && pwd)/PersonalTrial.app"
case "$sdk" in
  macosx)
    contents="$app/Contents"
    executable="$contents/MacOS/PersonalTrial"
    resources="$contents/Resources"
    target=arm64-apple-macos27.0
    rpath='@executable_path/../Frameworks'
    profile=embedded.provisionprofile
    suffix=''
    ;;
  iphoneos)
    contents="$app"
    executable="$app/PersonalTrial"
    resources="$app"
    target=arm64-apple-ios27.0
    rpath='@executable_path/Frameworks'
    profile=embedded.mobileprovision
    suffix=-iOS
    ;;
  *) exit 2 ;;
esac

entitlements="$tools/SessionCloudKitAcceptance$suffix.entitlements"
test "$(/usr/libexec/PlistBuddy -c 'Print :com.apple.developer.icloud-container-environment' "$entitlements")" = Development
test "$(/usr/libexec/PlistBuddy -c 'Print :com.apple.developer.icloud-container-identifiers:0' "$entitlements")" = iCloud.net.ctwelve.dev.KitchenMemory
info="$products/KitchenMemory.app/Info.plist"
if [[ "$sdk" == macosx ]]; then info="$products/KitchenMemory.app/Contents/Info.plist"; fi
test "$(plutil -extract CFBundleIdentifier raw "$info")" = net.ctwelve.dev.KitchenMemory
mkdir -p "$(dirname "$executable")" "$resources" "$contents/Frameworks"
cp "$tools/Info$suffix.plist" "$contents/Info.plist"
plutil -replace CFBundleExecutable -string PersonalTrial "$contents/Info.plist"
plutil -replace CFBundleName -string PersonalTrial "$contents/Info.plist"
if [[ "$sdk" == iphoneos ]]; then
  plutil -replace CFBundleDisplayName -string 'Recipe Trial' "$contents/Info.plist"
  cp "$products/KitchenMemory.app/$profile" "$contents/$profile"
else
  cp "$products/KitchenMemory.app/Contents/$profile" "$contents/$profile"
fi
security cms -D -i "$contents/$profile" | plutil -extract Entitlements xml1 -o - - |
  grep -F '<string>FT9KDL728H.net.ctwelve.dev.KitchenMemory</string>' >/dev/null

shims="$km/.build/SourcePackages/checkouts/swift-numerics/Sources/_NumericsShims/include"
test -f "$shims/module.modulemap"
xcrun --sdk "$sdk" swiftc -swift-version 6 -parse-as-library -target "$target" \
  -sdk "$(xcrun --sdk "$sdk" --show-sdk-path)" -I "$products" -F "$products/PackageFrameworks" \
  -Xcc "-fmodule-map-file=$shims/module.modulemap" -Xcc "-I$shims" \
  -framework KitchenKit -Xlinker -rpath -Xlinker "$rpath" \
  "$here"/Sources/{LocalSave,PersonalReplica,SaveQueue}.swift "$here"/Live/*.swift -o "$executable"

identity=${KM_ACCEPTANCE_SIGNING_IDENTITY:-}
if [[ -z "$identity" ]]; then
  identity=$(security find-identity -v -p codesigning | awk -F '"' '/Apple Development/ && !seen {print $2; seen=1}')
fi
[[ "$identity" == "Apple Development:"* ]] || exit 1
bash "$km/Tools/CloudKitSchema/embed-package.sh" "$products" "$contents/Frameworks" "$resources" "$identity"
codesign --force --sign "$identity" --timestamp=none --entitlements "$entitlements" "$app"
codesign --verify --deep --strict "$app"
echo "$app"
