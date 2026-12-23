#pragma once
#include "glass_layers.hpp"
#include <array>

namespace lg::detail {

enum class GlassInput { None, Backdrop, Main };

// sampleDualBlur uses just sharp and medium below 0.5. Rim bleed can
// independently select the deep texture on menus and arrow popovers.
inline bool needsDeepBlur(std::span<const GlassCmdGPU> layer) {
    return std::any_of(layer.begin(), layer.end(), [](const auto& g) {
        return !(g.blurMix < .5f) || g.menuSurface || (g.shapeCount == 2 && g.shapes[1].radius < -.5f);
    });
}

// Normalized, top-left origin. An unrestricted region is also used for
// overflow panels, whose parent sampling coordinates differ from their own.
struct BlurRegion {
    float left = 0, top = 0, right = 1, bottom = 1;
    bool deep = true;

    // Opposite edges can share a layer without needing any samples in
    // between. Track one empty interval across the center on each axis.
    struct Gap {
        float start = 0, end = 1;
        void exclude(float low, float high) {
            if (low <= .5f) start = std::max(start, high);
            if (high >= .5f) end = std::min(end, low);
        }
        float width(float low, float high) const {
            return start > low && end < high ? end - start : 0.f;
        }
    };
    Gap gap{0, 0};
    bool alongY = false;

    bool covers(const BlurRegion& other) const {
        if (other.left < left || other.top < top || other.right > right || other.bottom > bottom)
            return false;
        if (gap.start >= gap.end) return true;
        if ((alongY ? other.bottom : other.right) <= gap.start ||
            (alongY ? other.top : other.left) >= gap.end) return true;
        return alongY == other.alongY && other.gap.start <= gap.start && other.gap.end >= gap.end;
    }

    bool empty() const { return left >= right || top >= bottom; }

    // Upper bounds from glass_frag: unit normal, interactive bevel,
    // dispersion, 14pt rim bleed and the scroll-edge lip reflection.
    static Vec2 samplingReach(const GlassCmdGPU& g) {
        const float press = std::fabs(g.pressAmount);
        const float boost = 1.f + .22f * press + .04f * std::fabs(g.hoverAmount);
        const float reach = std::max(14.f, std::fabs(g.refractionAmount) * boost +
                                           std::fabs(g.dispersion) * (1.f + .35f * press));
        return {reach, g.refractionHeight < .5f ? std::max(reach, 41.f) : reach};
    }

    // A child outside the parent still samples its nearest edge. Include
    // displacement before clamping to preserve the reflection across it.
    static BlurRegion forPopup(std::span<const GlassCmdGPU> layer, Rect frame, float w, float h) {
        Vec2 pad{};
        for (const auto& g : layer) {
            if (g.refractionHeight < -1.5f) return {};
            const auto reach = samplingReach(g);
            pad.x = std::max(pad.x, reach.x);
            pad.y = std::max(pad.y, reach.y);
        }
        auto edge = [](float uv) { return std::clamp(uv, 0.f, 1.f); };
        return {edge((frame.x - pad.x) / w) - .001f, edge((frame.y - pad.y) / h) - .001f,
                edge((frame.right() + pad.x) / w) + .001f, edge((frame.bottom() + pad.y) / h) + .001f,
                needsDeepBlur(layer)};
    }

    static BlurRegion forLayer(std::span<const GlassCmdGPU> layer, int w, int h, float scale) {
        BlurRegion region{1, 1, 0, 0, needsDeepBlur(layer)};
        Gap xGap, yGap;
        for (const auto& g : layer) {
            // Crystal lenses use the sharp texture. A pressed light control
            // or toolbar button can still sample medium for backdrop luma.
            if (g.refractionHeight >= .5f && g.blurMix < .01f &&
                (g.darkMode || (g.toolbarSurface != 2 && g.pressAmount <= 0))) continue;
            if (g.refractionHeight < -.5f && g.refractionHeight >= -1.5f &&
                (g.refractionAmount <= 0 || g.blurMix <= .001f)) continue;
            if (g.refractionHeight < -1.5f || !(g.viewportW > 0 && g.viewportH > 0)) return {};

            auto b = rasterBounds(g);
            if (g.clipRect.z > 0 && g.clipRect.w > 0) {
                b.x0 = std::max(b.x0, g.clipRect.x);
                b.y0 = std::max(b.y0, g.clipRect.y);
                b.x1 = std::min(b.x1, g.clipRect.x + g.clipRect.z);
                b.y1 = std::min(b.y1, g.clipRect.y + g.clipRect.w);
            }
            // The renderer scissors in device pixels. The shader displaces
            // UVs in viewport points, which may differ during a live resize.
            const float x0 = std::max(0.f, std::floor(b.x0 * scale)) / w;
            const float y0 = std::max(0.f, std::floor(b.y0 * scale)) / h;
            const float x1 = std::min(float(w), std::ceil(b.x1 * scale)) / w;
            const float y1 = std::min(float(h), std::ceil(b.y1 * scale)) / h;
            if (x0 >= x1 || y0 >= y1) continue;

            const auto reach = samplingReach(g);
            const float dx = reach.x / g.viewportW + .001f;
            const float dy = reach.y / g.viewportH + .001f;
            xGap.exclude(x0 - dx, x1 + dx);
            yGap.exclude(y0 - dy, y1 + dy);
            region.left   = std::min(region.left, x0 - dx);
            region.top    = std::min(region.top, y0 - dy);
            region.right  = std::max(region.right, x1 + dx);
            region.bottom = std::max(region.bottom, y1 + dy);
        }
        const float gapW = xGap.width(region.left, region.right);
        const float gapH = yGap.width(region.top, region.bottom);
        if (std::max(gapW, gapH) >= .25f) {
            region.alongY = gapH > gapW;
            region.gap = region.alongY ? yGap : xGap;
        }
        return region;
    }
};

// Keep the original texture sizes, tap offsets and UV grid. Walk the kernel
// chain backwards to include every input texel needed by the following pass.
// This also handles odd texture sizes and successive writes to the same mip.
struct BlurPlan {
    enum Target { Source, HalfA, HalfB, QuarterA, QuarterB, EighthA, EighthB,
                  SixteenthA, SixteenthB, ThirtySecondA, ThirtySecondB, TargetCount };

    static constexpr int divisor(Target target) {
        // Each resolution has an A/B pair after the full-resolution source.
        return 1 << ((int(target) + 1) / 2);
    }
    struct Pass {
        Target src, dst;
        float offset;
        bool up;
        int x0, y0, x1, y1;
        int gapStart = 0, gapEnd = 0;
        bool alongY = false;

        template<class Draw> void drawRegions(Draw draw) const {
            if (gapStart >= gapEnd) draw(x0, y0, x1, y1);
            else if (alongY) {
                draw(x0, y0, x1, gapStart);
                draw(x0, gapEnd, x1, y1);
            } else {
                draw(x0, y0, gapStart, y1);
                draw(gapEnd, y0, x1, y1);
            }
        }
    };
    std::array<Pass, 11> passes;
    size_t count = 0;

    BlurPlan(int width, int height, float scale, BlurRegion region, bool popover, bool use32) {
        if (region.empty()) return;
        Target previous = Source;
        auto add = [&](Target dst, float offset, bool up = false) {
            passes[count++] = {previous, dst, offset, up, 0, 0, 0, 0};
            previous = dst;
        };
        add(HalfA, 1.5f);
        add(HalfB, 1.5f, true);
        if (region.deep) {
            add(QuarterA, 1.8f);
            add(EighthA, 2.f);
            if (popover) {
                // At Retina scale use one deeper mip for the same frost in points.
                if (scale >= 1.5f) {
                    add(SixteenthA, 1.6f);
                    add(SixteenthB, .68f * scale, true);
                    add(EighthB, .77f * scale, true);
                    add(QuarterB, 1.3f, true);
                } else {
                    add(EighthB, 1.50f * scale, true);
                    add(QuarterB, 1.65f * scale, true);
                }
            } else if (use32) {
                add(SixteenthA, 2.f);
                add(ThirtySecondA, 2.f);
                add(ThirtySecondB, 2.f, true);
                add(ThirtySecondA, 2.2f, true);
                add(SixteenthB, 2.2f, true);
                add(EighthB, 2.f, true);
                add(QuarterB, 1.8f, true);
            } else {
                add(SixteenthA, 2.f);
                add(SixteenthB, 2.2f, true);
                add(SixteenthA, 2.5f, true);
                add(EighthB, 2.2f, true);
                add(QuarterB, 2.f, true);
            }
        }

        float radius = 0;
        for (size_t i = count; i > 0; --i) {
            auto& p = passes[i - 1];
            const int w = std::max(1, width / divisor(p.dst));
            const int h = std::max(1, height / divisor(p.dst));
            const float guard = radius + 1.f; // Linear interpolation reads both neighbors.
            p.x0 = int(std::floor(std::max(0.f, region.left * w - guard)));
            p.y0 = int(std::floor(std::max(0.f, region.top * h - guard)));
            p.x1 = int(std::ceil(std::min(float(w), region.right * w + guard)));
            p.y1 = int(std::ceil(std::min(float(h), region.bottom * h + guard)));
            // Erode the empty interval by the same kernel support. Merge
            // small gaps before propagating the larger input footprint.
            if (region.gap.start < region.gap.end) {
                const int size = region.alongY ? h : w;
                const int start = int(std::ceil(region.gap.start * size + guard));
                const int end = int(std::floor(region.gap.end * size - guard));
                if (end - start >= 64) {
                    p.alongY = region.alongY;
                    p.gapStart = start;
                    p.gapEnd = end;
                    region.gap = {float(start) / size, float(end) / size};
                } else region.gap = {0, 0};
            }
            region.left = float(p.x0) / w;
            region.top = float(p.y0) / h;
            region.right = float(p.x1) / w;
            region.bottom = float(p.y1) / h;
            radius = p.offset * (p.up ? 2.f : 1.f);
        }
    }

    std::span<const Pass> steps() const { return {passes.data(), count}; }
};

} // namespace lg::detail
