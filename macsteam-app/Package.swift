// swift-tools-version: 6.0
import Foundation
import PackageDescription

var targets: [Target] = [
    .executableTarget(
        name: "AchievementUploader",
        path: "Sources/AchievementUploader"
    ),
    .executableTarget(
        name: "MacsteamApp",
        dependencies: [
            "Sparkle", "GlassChrome",
            .product(name: "CloudRedirectKit", package: "ui-macos")
        ],
        path: "Sources/MacsteamApp",
        resources: [
            .copy("Resources/hubcap-store.js"),
            .copy("Resources/properties.js"),
            .copy("Resources/steamui-patches.js")
        ]
    )
]

if FileManager.default.fileExists(atPath: "Tests/MacsteamAppTests") {
    targets.append(.testTarget(
        name: "MacsteamAppTests",
        dependencies: ["MacsteamApp", .product(name: "CloudRedirectKit", package: "ui-macos")],
        path: "Tests/MacsteamAppTests"
    ))
}

let package = Package(
    name: "MacsteamApp",
    platforms: [
        .macOS(.v13)
    ],
    dependencies: [
        .package(path: "GlassChrome"),
        .package(path: (ProcessInfo.processInfo.environment["CLOUDREDIRECT_SOURCE"]
                        ?? "../vendor/CloudRedirect") + "/ui-macos"),
        .package(url: "https://github.com/sparkle-project/Sparkle", from: "2.9.6"),
    ],
    targets: targets
)
