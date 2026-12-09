// swift-tools-version: 6.0
// BitSpringKit: what the SwiftUI apps (Mac and iPhone) share.
//
// - BitSpringCore: the Swift side of the Rust core. crates/apple builds the core as
//   BitSpringCore.xcframework (crates/apple/build.sh) into Frameworks/, where SwiftPM wants a
//   binary target to be.
// - BitSpringModel: what the screens know, without SwiftUI: the core's types, the typed calls,
//   the player's queue and modes, the UI settings, the translations and the signal readout in
//   words, and a stand-in core for previews, screenshots and tests.
// - BitSpringUI: the SwiftUI both apps show (apps/apple/project.yml makes the two app targets).

import PackageDescription

let package = Package(
    name: "BitSpringKit",
    platforms: [.macOS(.v14), .iOS(.v17)],
    products: [
        .library(name: "BitSpringCore", targets: ["BitSpringCore"]),
        .library(name: "BitSpringModel", targets: ["BitSpringModel"]),
        .library(name: "BitSpringUI", targets: ["BitSpringUI"]),
    ],
    targets: [
        // The C door (crates/apple/include/bitspring.h), as the module BitSpringFFI.
        .binaryTarget(name: "BitSpringFFI", path: "Frameworks/BitSpringCore.xcframework"),
        .target(
            name: "BitSpringCore",
            dependencies: ["BitSpringFFI"],
            // What the Rust static library needs from the system, as rustc lists it
            // (`cargo rustc -p bitspring-apple --target <target> -- --print native-static-libs`).
            // A static library brings no such list with it: whoever links it must name them.
            linkerSettings: [
                .linkedFramework("Foundation"),
                .linkedFramework("CoreFoundation"),
                .linkedFramework("CoreAudio"),
                .linkedFramework("AudioToolbox"),
                .linkedFramework("MediaPlayer"),
                // The Keychain (passwords and sign-ins, secrets.rs).
                .linkedFramework("Security"),
                .linkedFramework("AudioUnit", .when(platforms: [.macOS])),
                .linkedFramework("CoreMIDI", .when(platforms: [.macOS])),
                .linkedFramework("OpenAL", .when(platforms: [.macOS])),
                .linkedFramework("AVFAudio", .when(platforms: [.iOS])),
                .linkedLibrary("iconv"),
            ]
        ),
        .target(
            name: "BitSpringModel",
            dependencies: ["BitSpringCore"],
            // The web UI's mock artwork the stand-in's `web` content plays with (FakeBackend).
            resources: [.copy("Resources/DemoCovers")]
        ),
        .target(
            name: "BitSpringUI",
            dependencies: ["BitSpringModel"],
            // Barlow and Barlow Semi Condensed (SIL Open Font License, the licences beside them).
            resources: [.copy("Resources/Fonts")]
        ),
        // (The model too: the playlists', lyrics' and tags' types are checked against the core.)
        .testTarget(name: "BitSpringCoreTests", dependencies: ["BitSpringCore", "BitSpringModel"]),
        // (Reference/: the engine's numbers the curve is checked against, read by path, and the
        // Rust that made them.)
        .testTarget(name: "BitSpringModelTests", dependencies: ["BitSpringModel"], exclude: ["Reference"]),
    ],
    swiftLanguageModes: [.v6]
)
