// swift-tools-version:5.10
import PackageDescription

let package = Package(
    name: "DevSpace",
    platforms: [.macOS(.v14)],
    dependencies: [
        // In-app updates from GitHub Releases. 2.10.1 or newer: older versions have known security fixes missing.
        .package(url: "https://github.com/sparkle-project/Sparkle", from: "2.10.1"),
    ],
    targets: [
        .executableTarget(
            name: "DevSpace",
            dependencies: [.product(name: "Sparkle", package: "Sparkle")],
            path: "Sources/DevSpace",
            // Finds Sparkle.framework next to the binary (swift build) and in Contents/Frameworks (the app).
            linkerSettings: [.unsafeFlags(["-Xlinker", "-rpath", "-Xlinker", "@loader_path",
                                           "-Xlinker", "-rpath", "-Xlinker", "@executable_path/../Frameworks"])]
        ),
    ]
)
