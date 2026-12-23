// swift-tools-version: 6.0
import PackageDescription
let package = Package(
    name: "GlassChrome",
    platforms: [.macOS(.v13)],
    products: [.library(name: "GlassChrome", targets: ["GlassChrome"])],
    targets: [
        .target(name: "GlassChrome", path: ".", sources: ["Chrome.mm", "lg/renderer_metal.mm"],
                publicHeadersPath: "include", cxxSettings: [.headerSearchPath("lg")],
                linkerSettings: [.linkedFramework("Metal"), .linkedFramework("QuartzCore"),
                                 .linkedFramework("AppKit"), .linkedFramework("CoreText"),
                                 .linkedFramework("ImageIO"), .linkedFramework("UniformTypeIdentifiers")])
    ],
    cxxLanguageStandard: .cxx20
)
