// swift-tools-version: 6.1
// Copyright © 2026 mikrokhoros contributors.
//
// Licensed under the Apache License, Version 2.0 (the "License");
// you may not use this file except in compliance with the License.
// You may obtain a copy of the License at
//
//   https://www.apache.org/licenses/LICENSE-2.0
//
// Unless required by applicable law or agreed to in writing, software
// distributed under the License is distributed on an "AS IS" BASIS,
// WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied.
// See the License for the specific language governing permissions and
// limitations under the License.

import PackageDescription

// Keep project diagnostics strict without forwarding warning policy into third-party packages.
let projectSwiftSettings: [SwiftSetting] =
  Context.environment["MIKROKHOROS_WARNINGS_AS_ERRORS"] == "1"
  ? [.unsafeFlags(["-warnings-as-errors"])]
  : []

let package = Package(
  name: "MikroKhoros",
  platforms: [
    .macOS(.v13)
  ],
  products: [
    .library(name: "MikroKhoros", targets: ["MikroKhoros"]),
    .library(name: "MikroKhorosDomain", targets: ["MikroKhorosDomain"]),
    .library(name: "MikroKhorosObjectSDK", targets: ["MikroKhorosObjectSDK"]),
    .library(name: "MikroKhorosArtifacts", targets: ["MikroKhorosArtifacts"]),
    .library(name: "MikroKhorosInventory", targets: ["MikroKhorosInventory"]),
    .library(name: "MikroKhorosWorld", targets: ["MikroKhorosWorld"]),
    .library(name: "MikroKhorosTemplates", targets: ["MikroKhorosTemplates"]),
    .library(name: "MikroKhorosApplication", targets: ["MikroKhorosApplication"]),
    .library(name: "MikroKhorosPersistence", targets: ["MikroKhorosPersistence"]),
    .library(name: "MikroKhorosPresentation", targets: ["MikroKhorosPresentation"]),
    .executable(name: "khoros", targets: ["MikroKhorosCLI"]),
  ],
  dependencies: [
    .package(url: "https://github.com/apple/swift-crypto.git", exact: "4.3.1"),
    .package(url: "https://github.com/apple/swift-nio.git", exact: "2.101.3"),
    .package(url: "https://github.com/swiftlang/swift-subprocess.git", exact: "0.4.0"),
  ],
  targets: [
    .target(
      name: "MikroKhoros",
      dependencies: [
        .product(name: "Crypto", package: "swift-crypto"),
        .product(name: "Subprocess", package: "swift-subprocess"),
        "MikroKhorosApplication",
      ],
      swiftSettings: projectSwiftSettings
    ),
    .target(
      name: "MikroKhorosDomain",
      dependencies: [],
      swiftSettings: projectSwiftSettings
    ),
    .target(
      name: "MikroKhorosObjectSDK",
      dependencies: ["MikroKhorosDomain"],
      swiftSettings: projectSwiftSettings
    ),
    .target(
      name: "MikroKhorosArtifacts",
      dependencies: [
        "MikroKhorosDomain",
        "MikroKhorosObjectSDK",
        .product(name: "Crypto", package: "swift-crypto"),
      ],
      swiftSettings: projectSwiftSettings
    ),
    .target(
      name: "MikroKhorosInventory",
      dependencies: ["MikroKhorosDomain", "MikroKhorosObjectSDK"],
      swiftSettings: projectSwiftSettings
    ),
    .target(
      name: "MikroKhorosWorld",
      dependencies: ["MikroKhorosDomain", "MikroKhorosObjectSDK"],
      swiftSettings: projectSwiftSettings
    ),
    .target(
      name: "MikroKhorosTemplates",
      dependencies: ["MikroKhorosDomain", "MikroKhorosObjectSDK"],
      swiftSettings: projectSwiftSettings
    ),
    .target(
      name: "MikroKhorosApplication",
      dependencies: [
        "MikroKhorosArtifacts",
        "MikroKhorosDomain",
        "MikroKhorosInventory",
        "MikroKhorosObjectSDK",
        "MikroKhorosTemplates",
        "MikroKhorosWorld",
      ],
      swiftSettings: projectSwiftSettings
    ),
    .target(
      name: "MikroKhorosPersistence",
      dependencies: [
        "MikroKhorosArtifacts",
        "MikroKhorosDomain",
        "MikroKhorosInventory",
        "MikroKhorosTemplates",
        "MikroKhorosWorld",
      ],
      swiftSettings: projectSwiftSettings
    ),
    .target(
      name: "MikroKhorosPresentation",
      dependencies: [
        "MikroKhorosApplication",
        "MikroKhorosDomain",
        "MikroKhorosObjectSDK",
      ],
      swiftSettings: projectSwiftSettings
    ),
    .target(
      name: "MikroKhorosServices",
      dependencies: [
        "MikroKhoros",
        "MikroKhorosApplication",
        "MikroKhorosDomain",
        "MikroKhorosObjectSDK",
        "MikroKhorosTemplates",
        .product(name: "Crypto", package: "swift-crypto"),
      ],
      swiftSettings: projectSwiftSettings
    ),
    .target(
      name: "MikroKhorosWeb",
      dependencies: [
        "MikroKhoros",
        "MikroKhorosServices",
        "MikroKhorosTemplates",
        "MikroKhorosApplication",
        .product(name: "NIOCore", package: "swift-nio"),
        .product(name: "NIOHTTP1", package: "swift-nio"),
        .product(name: "NIOPosix", package: "swift-nio"),
      ],
      resources: [.process("Resources")],
      swiftSettings: projectSwiftSettings
    ),
    .target(
      name: "MikroKhorosCLIKit",
      dependencies: [
        "MikroKhoros",
        "MikroKhorosServices",
        "MikroKhorosApplication",
        "MikroKhorosDomain",
        "MikroKhorosTemplates",
        .product(name: "Crypto", package: "swift-crypto"),
      ],
      swiftSettings: projectSwiftSettings
    ),
    .executableTarget(
      name: "MikroKhorosCLI",
      dependencies: [
        "MikroKhorosCLIKit",
        "MikroKhorosWeb",
      ],
      swiftSettings: projectSwiftSettings
    ),
    .testTarget(
      name: "MikroKhorosTests",
      dependencies: [
        "MikroKhoros",
        "MikroKhorosApplication",
        "MikroKhorosDomain",
        "MikroKhorosTemplates",
        .product(name: "NIOCore", package: "swift-nio"),
        .product(name: "NIOPosix", package: "swift-nio"),
        "MikroKhorosServices",
        "MikroKhorosWeb",
        "MikroKhorosCLIKit",
        .product(name: "Crypto", package: "swift-crypto"),
      ],
      swiftSettings: projectSwiftSettings
    ),
    .testTarget(
      name: "MikroKhorosArchitectureTests",
      dependencies: [
        "MikroKhorosApplication",
        "MikroKhorosArtifacts",
        "MikroKhorosDomain",
        "MikroKhorosInventory",
        "MikroKhorosObjectSDK",
        "MikroKhorosPersistence",
        "MikroKhorosPresentation",
        "MikroKhorosTemplates",
        "MikroKhorosWorld",
      ],
      swiftSettings: projectSwiftSettings
    ),
  ]
)
