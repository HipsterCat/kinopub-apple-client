// swift-tools-version: 6.2

import PackageDescription

/// **Our model of a thing to watch** — provider-neutral. Nothing here knows kino.pub, TMDB
/// or Kinopoisk exist: each source maps its own payload into `MediaFragment`s in its own
/// package, and every surface (the player's info panel, cards, the hero) reads the merged
/// result. See `docs/media-model.md`.
let package = Package(
  name: "PiraticMedia",
  platforms: [.macOS(.v26), .iOS(.v26), .tvOS("26.5"), .visionOS(.v26)],
  products: [
    .library(
      name: "PiraticMedia",
      targets: ["PiraticMedia"])
  ],
  targets: [
    .target(
      name: "PiraticMedia",
      resources: [
        .process("Resources")
      ]),
    .testTarget(
      name: "PiraticMediaTests",
      dependencies: ["PiraticMedia"])
  ],
  swiftLanguageModes: [.v6]
)
