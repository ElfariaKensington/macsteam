import AppKit
import GlassChrome
import Metal
import QuartzCore
import XCTest
@testable import MacsteamApp

@MainActor
final class SystemAccentTests: XCTestCase {
    private final class CapturingMetalLayer: CAMetalLayer {
        var lastDrawable: CAMetalDrawable?
        override func nextDrawable() -> CAMetalDrawable? {
            let drawable = super.nextDrawable()
            lastDrawable = drawable
            return drawable
        }
    }

    private func renderAndSampleCenter(kind: Int32, primary: Int32 = 0, progress: Float = 0,
                                       rgb: (Float, Float, Float)) throws -> (r: Double, g: Double, b: Double) {
        let layer = CapturingMetalLayer()
        layer.device = MTLCreateSystemDefaultDevice()
        layer.pixelFormat = .bgra8Unorm
        layer.framebufferOnly = false
        layer.contentsScale = 1
        layer.drawableSize = CGSize(width: 140, height: 48)
        layer.bounds = CGRect(x: 0, y: 0, width: 140, height: 48)

        guard let ptr = msCreate(Unmanaged.passUnretained(layer).toOpaque()) else {
            throw XCTSkip("Metal renderer unavailable in test environment")
        }
        defer { msDestroy(ptr) }

        var state = MSWidget()
        state.w = 140
        state.h = 48
        state.scale = 1
        state.x = -1
        state.y = -1
        state.red = rgb.0
        state.green = rgb.1
        state.blue = rgb.2
        state.kind = kind
        state.progress = progress
        state.ax = 16
        state.ay = 10
        state.aw = 108
        state.ah = 28
        state.reduceMotion = 1
        state.dark = 1
        state.enabled = 1
        state.primary = primary
        state.destructive = 0
        state.dt = 1.0 / 60.0

        msWidget(ptr, state, primary != 0 ? "Install" : "", nil)
        // Wait briefly for the async Metal command buffer to complete before reading back.
        Thread.sleep(forTimeInterval: 0.15)

        let drawable = try XCTUnwrap(layer.lastDrawable, "Expected Metal drawable to be rendered")
        let tex = drawable.texture
        let w = tex.width
        let h = tex.height
        let bytesPerPixel = tex.pixelFormat == .rgba16Float ? 8 : 4
        let bytesPerRow = w * bytesPerPixel
        var raw = [UInt8](repeating: 0, count: bytesPerRow * h)
        tex.getBytes(&raw, bytesPerRow: bytesPerRow,
                     from: MTLRegionMake2D(0, 0, w, h), mipmapLevel: 0)

        // Average pixels in the inner body region of the control.
        var sumR = 0.0, sumG = 0.0, sumB = 0.0, count = 0.0
        let x0 = w / 4, x1 = (w * 3) / 4
        let y0 = h / 3, y1 = (h * 2) / 3
        for y in y0..<y1 {
            for x in x0..<x1 {
                let offset = y * bytesPerRow + x * bytesPerPixel
                if tex.pixelFormat == .rgba16Float {
                    let r = Double(raw.withUnsafeBytes { $0.load(fromByteOffset: offset, as: Float16.self) })
                    let g = Double(raw.withUnsafeBytes { $0.load(fromByteOffset: offset + 2, as: Float16.self) })
                    let b = Double(raw.withUnsafeBytes { $0.load(fromByteOffset: offset + 4, as: Float16.self) })
                    sumR += r; sumG += g; sumB += b
                } else {
                    sumB += Double(raw[offset]) / 255.0
                    sumG += Double(raw[offset + 1]) / 255.0
                    sumR += Double(raw[offset + 2]) / 255.0
                }
                count += 1
            }
        }
        return (sumR / count, sumG / count, sumB / count)
    }

    func testPrimaryButtonFollowsAccentColorInsteadOfHardcodedBlue() throws {
        // Render with vivid orange accent (R >> B).
        let orange = try renderAndSampleCenter(kind: 0, primary: 1, rgb: (1.0, 0.35, 0.05))
        XCTAssertGreaterThan(orange.r, orange.b + 0.20,
                             "Primary button should tint with orange accent, got RGB(\(orange.r), \(orange.g), \(orange.b))")
    }

    func testSwitchFollowsAccentColorInsteadOfHardcodedGreen() throws {
        // Render toggled-on switch with vivid purple/magenta accent (R and B > G).
        let purple = try renderAndSampleCenter(kind: 2, progress: 1.0, rgb: (0.85, 0.12, 0.90))
        XCTAssertGreaterThan(purple.r, purple.g + 0.08,
                             "Switch track should follow purple accent (R > G), got RGB(\(purple.r), \(purple.g), \(purple.b))")
        XCTAssertGreaterThan(purple.b, purple.g + 0.08,
                             "Switch track should follow purple accent (B > G), got RGB(\(purple.r), \(purple.g), \(purple.b))")
    }
}
