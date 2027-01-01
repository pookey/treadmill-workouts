// swift-tools-version:5.9
import PackageDescription

var targets: [Target] = [
    // Everything without a screen or a radio: protocol bytes, the pad client, the workout runner, workouts, FIT.
    // Unit-tested against a pretend pad, on macOS and on Linux.
    .target(name: "PadKit", path: "Sources/PadKit"),
    .testTarget(name: "PadKitTests", dependencies: ["PadKit"], path: "Tests/PadKitTests", exclude: ["Fixtures"]),
]
#if os(macOS)
targets.append(.executableTarget(name: "WalkingPad", dependencies: ["PadKit"], path: "Sources/WalkingPad"))
#endif

let package = Package(
    name: "WalkingPad",
    platforms: [.macOS(.v14), .iOS(.v17), .watchOS(.v10)],
    products: [.library(name: "PadKit", targets: ["PadKit"])],
    targets: targets
)
