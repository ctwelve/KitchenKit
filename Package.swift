// swift-tools-version: 6.2
// Kitchen Memory
// Copyright © 2026 the Kitchen Memory contributors.
// SPDX-License-Identifier: MIT

import PackageDescription

let package = Package(
  name: "KitchenKit",
  platforms: [.macOS("27.0"), .iOS("27.0")],
  products: [.library(name: "KitchenKit", type: .dynamic, targets: ["KitchenKit"])],
  dependencies: [
    .package(url: "https://github.com/apple/swift-algorithms", exact: "1.2.1"),
    .package(url: "https://github.com/apple/swift-collections", exact: "1.7.0"),
    .package(url: "https://github.com/Folio-Suite/UndoKit", .upToNextMinor(from: "1.0.0"))
  ],
  targets: [
    .target(
      name: "KitchenEvidence",
      dependencies: [
        .product(name: "Algorithms", package: "swift-algorithms"),
        .product(name: "Collections", package: "swift-collections")
      ],
      path: "Libraries/KitchenEvidence"
    ),
    .target(name: "KitchenDocuments", path: "Libraries/KitchenDocuments"),
    .target(
      name: "KitchenKit",
      dependencies: [
        "KitchenEvidence", "KitchenDocuments",
        .product(name: "Algorithms", package: "swift-algorithms"),
        .product(name: "Collections", package: "swift-collections"),
        .product(name: "UndoKit", package: "UndoKit")
      ],
      path: ".",
      exclude: ["Libraries", "Tests", "Examples", "LICENSE", "README.md"],
      resources: [.process("Resources")],
      swiftSettings: [.enableUpcomingFeature("MemberImportVisibility")]
    ),
    .testTarget(
      name: "KitchenKitTests",
      dependencies: [
        "KitchenKit", "KitchenEvidence",
        .product(name: "Algorithms", package: "swift-algorithms"),
        .product(name: "UndoKit", package: "UndoKit")
      ],
      path: "Tests",
      resources: [.process("Import/Fixtures"), .process("Support/PropertyTestSeeds.json"),
                  .copy("Support/HistoryV1")]
    )
  ]
)
