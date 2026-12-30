// swift-tools-version: 6.0
import PackageDescription
let package = Package(
    name: "GlassChrome",
    platforms: [.macOS(.v13)],
    products: [.library(name: "GlassChrome", targets: ["GlassChrome"])],
    dependencies: [.package(url: "https://github.com/ElfariaKensington/LiquidGlassCPP.git",
                            branch: "main")],
    targets: [
        .target(name: "GlassChrome", dependencies: [
                    .product(name: "LiquidGlassMetal", package: "LiquidGlassCPP")
                ], path: ".", sources: ["Chrome.mm"],
                publicHeadersPath: "include",
                linkerSettings: [.linkedFramework("Metal"), .linkedFramework("QuartzCore"),
                                 .linkedFramework("AppKit"), .linkedFramework("CoreText"),
                                 .linkedFramework("ImageIO"), .linkedFramework("UniformTypeIdentifiers")])
    ],
    cxxLanguageStandard: .cxx20
)
