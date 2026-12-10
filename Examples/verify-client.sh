#!/bin/bash
# Kitchen Memory
# Copyright © 2026 the Kitchen Memory contributors.
# SPDX-License-Identifier: MIT

set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
scratch=$(mktemp -d)
trap 'rm -rf "$scratch"' EXIT
client="$here/Companion"
if [[ $# == 2 ]]; then
  mkdir "$scratch/Companion"
  cp "$client/Package.swift" "$client/Package.resolved" "$scratch/Companion/"
  cp -R "$client/Sources" "$scratch/Companion/"
  client="$scratch/Companion"
  ruby -rjson -e '
    path, url, revision = ARGV
    abort "Expected a full revision" unless revision.match?(/\A[0-9a-f]{40}\z/)
    spec = ".package(url: #{url.to_json}, revision: #{revision.to_json})"
    text = File.read(path)
    abort "Unexpected client manifest" unless text.sub!(%q{.package(name: "KitchenKit", path: "../..")}, spec)
    File.write(path, text)
  ' "$client/Package.swift" "$1" "$2"
elif [[ $# != 0 ]]; then
  echo "Usage: $0 [KitchenKit-repository-URL full-revision]" >&2
  exit 2
fi
build=(swift build --package-path "$client" --scratch-path "$scratch/build")
"${build[@]}"
"${build[@]}"
bin=$("${build[@]}" --show-bin-path)
"$bin/Companion" "$scratch/Kitchen.sqlite" create
"$bin/Companion" "$scratch/Kitchen.sqlite" reopen
