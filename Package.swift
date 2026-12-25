// swift-tools-version: 6.2
import PackageDescription

// What "Approachable Concurrency" turns on in an Xcode project, so that a project
// which compiles these sources itself gets the same semantics.
let swiftSettings: [SwiftSetting] = [
    .enableUpcomingFeature("NonisolatedNonsendingByDefault"),
    .enableUpcomingFeature("InferIsolatedConformances"),
    .enableUpcomingFeature("MemberImportVisibility"),
]

let package = Package(
    name: "Trimly360Kit",
    platforms: [.iOS(.v26), .macOS(.v26), .tvOS(.v26), .visionOS(.v26)],
    products: [
        // Automatic linkage lets Xcode promote this target to one framework
        // when several products use it. An explicit dynamic product also
        // puts a static copy into the same package's 360 library.
        .library(name: "TrimlyMediaKit", targets: ["TrimlyMediaKit"]),
        // Dynamic: an app embeds one framework, which the app, its extensions
        // and its other frameworks share, so that every type exists once.
        .library(name: "Trimly360Kit", type: .dynamic, targets: ["Trimly360Kit"]),
    ],
    targets: [
        .target(
            name: "TrimlyMediaKit",
            swiftSettings: swiftSettings
        ),
        .testTarget(name: "TrimlyMediaKitTests", dependencies: ["TrimlyMediaKit"], swiftSettings: swiftSettings),
        .target(
            name: "Trimly360Kit",
            dependencies: ["TrimlyMediaKit"],
            resources: [.process("Resources/PrivacyInfo.xcprivacy")],
            swiftSettings: swiftSettings
        ),
        .testTarget(
            name: "Trimly360KitTests",
            dependencies: ["Trimly360Kit", "TrimlyMediaKit"],
            resources: [.copy("Fixtures/Spherical360Baseline")],
            swiftSettings: swiftSettings
        ),
        // What a caller outside of the package can do: plain `import` only.
        .testTarget(name: "PublicAPITests", dependencies: ["Trimly360Kit", "TrimlyMediaKit"], swiftSettings: swiftSettings),
    ],
    swiftLanguageModes: [.v6]
)
