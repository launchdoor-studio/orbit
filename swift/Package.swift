// swift-tools-version: 6.0
//
// orbit: the Swift port of botttle. See ../orbit-plan.md.
//
// OrbitCore has no AppKit in it, so Windows and Linux front ends can reuse it
// later. OrbitMac is the AppKit app. Orbit is the executable.
//
// GhosttyKit is libghostty, built by scripts/build-libghostty.sh into
// Vendor/ (not checked in). Run that script once before building.
import PackageDescription

let package = Package(
    name: "Orbit",
    platforms: [.macOS(.v14)],
    products: [
        .executable(name: "Orbit", targets: ["Orbit"]),
        .library(name: "OrbitCore", targets: ["OrbitCore"]),
    ],
    targets: [
        // Spawning on a PTY needs fork(), which Swift can't call.
        .target(name: "OrbitPTY"),
        .target(name: "OrbitCore", dependencies: ["OrbitPTY"]),
        .binaryTarget(name: "GhosttyKit", path: "Vendor/GhosttyKit.xcframework"),
        .target(
            name: "OrbitMac",
            dependencies: ["OrbitCore", "GhosttyKit"],
            resources: [.copy("Resources/orbit-logo.png")],
            linkerSettings: [
                .linkedLibrary("c++"),
                .linkedFramework("Carbon"),
                .linkedFramework("Metal"),
                .linkedFramework("QuartzCore"),
                .linkedFramework("CoreText"),
                .linkedFramework("IOSurface"),
            ]
        ),
        .executableTarget(name: "Orbit", dependencies: ["OrbitMac"]),
        .testTarget(name: "OrbitCoreTests", dependencies: ["OrbitCore"]),
    ]
)
