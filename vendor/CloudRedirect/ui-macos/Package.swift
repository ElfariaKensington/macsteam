// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "CloudRedirect",
    platforms: [.macOS(.v13)],
    products: [
        .library(name: "CloudRedirectKit", targets: ["CloudRedirectKit"])
    ],
    targets: [
        .target(name: "CloudRedirectSupport", path: "Support", swiftSettings: [.swiftLanguageMode(.v5)]),
        .target(name: "CloudRedirectKit", dependencies: ["CloudRedirectSupport"],
                path: "Services", swiftSettings: [.swiftLanguageMode(.v5)]),
        .testTarget(name: "CloudRedirectTests", dependencies: ["CloudRedirectSupport", "CloudRedirectKit"],
                    path: "Tests")
    ]
)
