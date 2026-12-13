// swift-tools-version: 6.2
// Kitchen Memory
// Copyright © 2026 the Kitchen Memory contributors.
// SPDX-License-Identifier: MIT

import PackageDescription

let package = Package(
  name: "KitchenSyncRestart",
  platforms: [.macOS("27.0")],
  dependencies: [.package(name: "KitchenKit", path: "../..")],
  targets: [
    .executableTarget(name: "KitchenSyncRestart", dependencies: ["KitchenKit"], path: "Sources")
  ]
)
