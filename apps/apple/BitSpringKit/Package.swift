// swift-tools-version: 6.0
// BitSpringKit: what the SwiftUI apps (Mac and iPhone) share. For now only BitSpringCore, the
// Swift side of the Rust core: crates/apple builds the core as BitSpringCore.xcframework
// (crates/apple/build.sh) into Frameworks/, where SwiftPM wants a binary target to be.

import PackageDescription

let package = Package(
    name: "BitSpringKit",
    platforms: [.macOS(.v14), .iOS(.v17)],
    products: [
        .library(name: "BitSpringCore", targets: ["BitSpringCore"]),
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
                .linkedFramework("AudioUnit", .when(platforms: [.macOS])),
                .linkedFramework("CoreMIDI", .when(platforms: [.macOS])),
                .linkedFramework("OpenAL", .when(platforms: [.macOS])),
                .linkedFramework("AVFAudio", .when(platforms: [.iOS])),
                .linkedLibrary("iconv"),
            ]
        ),
        .testTarget(name: "BitSpringCoreTests", dependencies: ["BitSpringCore"]),
    ],
    swiftLanguageModes: [.v6]
)
