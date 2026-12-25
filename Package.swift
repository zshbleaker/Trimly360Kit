// swift-tools-version: 6.2
import PackageDescription

// What "Approachable Concurrency" turns on in an Xcode project, so that a project
// which compiles these sources itself gets the same semantics.
let swiftSettings: [SwiftSetting] = [
    .enableUpcomingFeature("NonisolatedNonsendingByDefault"),
    .enableUpcomingFeature("InferIsolatedConformances"),
    .enableUpcomingFeature("MemberImportVisibility"),
]

let media = Target.Dependency.product(name: "TrimlyMediaKit", package: "TrimlyMediaKit")

let package = Package(
    name: "Trimly360Kit",
    platforms: [.iOS(.v26), .macOS(.v26), .tvOS(.v26), .visionOS(.v26)],
    products: [
        // Dynamic: an app embeds one framework, which the app, its extensions
        // and its other frameworks share, so that every type exists once.
        .library(name: "Trimly360Kit", type: .dynamic, targets: ["Trimly360Kit"]),
    ],
    dependencies: [
        .package(url: "https://github.com/zshbleaker/TrimlyMediaKit", .upToNextMinor(from: "1.1.0")),
    ],
    targets: [
        .target(
            name: "Trimly360Kit",
            dependencies: [media],
            resources: [.process("Resources/PrivacyInfo.xcprivacy")],
            swiftSettings: swiftSettings
        ),
        .testTarget(
            name: "Trimly360KitTests",
            dependencies: ["Trimly360Kit", media, .product(name: "TrimlyMediaKitTestSupport", package: "TrimlyMediaKit")],
            resources: [.copy("Fixtures/Spherical360Baseline")],
            swiftSettings: swiftSettings
        ),
        // What a caller outside of the package can do: plain `import` only.
        .testTarget(name: "PublicAPITests", dependencies: ["Trimly360Kit", media], swiftSettings: swiftSettings),
    ],
    swiftLanguageModes: [.v6]
)
