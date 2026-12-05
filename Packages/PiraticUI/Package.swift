// swift-tools-version: 6.2

import PackageDescription

let package = Package(
  name: "PiraticUI",
  platforms: [.macOS(.v26), .iOS(.v26), .tvOS("26.5"), .visionOS(.v26)],
  products: [
    .library(
      name: "PiraticUI",
      targets: ["PiraticUI"])
  ],
  dependencies: [
    .package(name: "KinoPubBackend", path: "../KinoPubBackend"),
    .package(name: "PiraticLogging", path: "../PiraticLogging"),
    .package(name: "PiraticMedia", path: "../PiraticMedia"),
    .package(name: "PiraticMetadata", path: "../PiraticMetadata"),
    // Artwork pipeline. Everything Nuke-shaped stays behind `Artwork` /
    // `CachedRemoteImage` / `TVUIKitRemoteImage` — no call site imports it.
    .package(url: "https://github.com/kean/Nuke.git", from: "13.2.0"),
    // Network log with bodies and history. Everything Pulse-shaped stays behind
    // `NetworkDiagnostics` / `NetworkConsoleView`.
    .package(url: "https://github.com/kean/Pulse.git", from: "5.2.3"),
    // The image gallery's pager on iPhone and iPad (`ImageGallery`): paging and zooming
    // `UIScrollView`s behind a SwiftUI view. iOS only; nothing else imports it.
    .package(url: "https://github.com/gh123man/SwiftUI-LazyPager.git", from: "1.2.1")
  ],
  targets: [
    .target(
      name: "PiraticUI",
      dependencies: [
        .product(name: "KinoPubBackend", package: "KinoPubBackend"),
        .product(name: "PiraticLogging", package: "PiraticLogging"),
        .product(name: "PiraticMedia", package: "PiraticMedia"),
        .product(name: "PiraticMetadata", package: "PiraticMetadata"),
        .product(name: "Nuke", package: "Nuke"),
        // `TVPosterView` display path (`loadImage(into:)`). Imported only from
        // `TVUIKitRemoteImage` — no call site takes NukeExtensions. NukeUI is gone
        // with `ArtworkImage`.
        .product(name: "NukeExtensions", package: "Nuke"),
        .product(name: "Pulse", package: "Pulse"),
        // PulseUI does not compile for visionOS (Pulse 5.2.3 calls `glassEffect`, which
        // visionOS does not have); the Mac-style export placeholder stands in there.
        .product(name: "PulseUI", package: "Pulse", condition: .when(platforms: [.iOS, .macOS, .tvOS])),
        .product(name: "PulseProxy", package: "Pulse"),
        .product(name: "LazyPager", package: "SwiftUI-LazyPager", condition: .when(platforms: [.iOS]))
      ],
      // Declared explicitly: relying on SwiftPM to infer the asset catalogue meant
      // `Bundle.module` was not generated on every toolchain, and every
      // `Image(..., bundle: .module)` failed to compile.
      resources: [.process("Media.xcassets")]),
    .testTarget(
      name: "PiraticUITests",
      dependencies: [
        "PiraticUI",
        .product(name: "PiraticMedia", package: "PiraticMedia"),
        .product(name: "PiraticMetadata", package: "PiraticMetadata")
      ])
  ],
  // Tools 6.2 is required for `.v26` platforms. Language mode 6: shared mutable
  // state is an actor, the main actor, or a `Mutex` — not a global `var`.
  swiftLanguageModes: [.v6]
)
