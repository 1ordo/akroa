// swift-tools-version:6.0
// SPDX-License-Identifier: LicenseRef-Akroa
import PackageDescription

// Target names are deliberately neutral. The user-facing name and the bundle
// id come from app.config, through Info.plist.
let package = Package(
    name: "AkroaMac",
    // The iPhone app in ../ios uses AppCore too. What only a Mac can do is fenced with #if os(macOS).
    platforms: [.macOS("14.4"), .iOS("17.0")],
    products: [.library(name: "AppCore", targets: ["AppCore"])],
    targets: [
        .target(name: "AppCore", path: "Sources/AppCore"),
        .executableTarget(name: "MenuBarApp", dependencies: ["AppCore"], path: "Sources/MenuBarApp"),
        .target(name: "MockServer", path: "Tests/MockServer"),
        .executableTarget(name: "mock-server", dependencies: ["MockServer"], path: "Tests/MockServerCLI"),
        .executableTarget(name: "tone-player", path: "Tests/TonePlayer"),
        .testTarget(name: "AppCoreTests", dependencies: ["AppCore", "MockServer"], path: "Tests/AppCoreTests"),
    ],
    swiftLanguageModes: [.v5]
)
