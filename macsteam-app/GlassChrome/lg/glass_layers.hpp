#pragma once
#include "renderer.hpp"
#include <span>

namespace lg::detail {

struct GlassBounds {
    float x0 = 1e9f, y0 = 1e9f, x1 = -1e9f, y1 = -1e9f;

    void include(float x, float y, float hx, float hy) {
        x0 = std::min(x0, x - hx);
        y0 = std::min(y0, y - hy);
        x1 = std::max(x1, x + hx);
        y1 = std::max(y1, y + hy);
    }

    bool overlaps(const GlassBounds& b) const {
        return x0 < b.x1 + 2.f && x1 + 2.f > b.x0 &&
               y0 < b.y1 + 2.f && y1 + 2.f > b.y0;
    }
};

// Depth ordering uses the resting extent even while a control shrinks.
// Rasterization uses the actual animated size plus shadow and merge support.
inline GlassBounds depthBounds(const GlassCmdGPU& g) {
    if (!g.shapeCount) return {0, 0, 0, 0};
    GlassBounds b;
    for (uint32_t i = 0; i < std::min<uint32_t>(g.shapeCount, kMaxShapesPerGroup); ++i) {
        const auto& s = g.shapes[i];
        const float scale = std::max(s.scale, 1.f);
        b.include(s.cx, s.cy, s.hx * scale * std::max(s.stretchX, 1.f),
                              s.hy * scale * std::max(s.stretchY, 1.f));
    }
    return b;
}

inline GlassBounds rasterBounds(const GlassCmdGPU& g) {
    GlassBounds b;
    for (uint32_t i = 0; i < std::min<uint32_t>(g.shapeCount, kMaxShapesPerGroup); ++i) {
        const auto& s = g.shapes[i];
        b.include(s.cx, s.cy, s.hx * std::max(.5f, s.scale * s.stretchX),
                              s.hy * std::max(.5f, s.scale * s.stretchY));
    }
    const float pad = std::max({g.shadowBlur * 2.3f + std::fabs(g.shadowOffsetY) + 10.f,
                                g.mergeSmoothness + 12.f, 12.f});
    return {b.x0 - pad, b.y0 - pad, b.x1 + pad, b.y1 + pad};
}

// A layer is always a contiguous run. Compare compact bounds, then copy the
// commands only once when the run closes (toolbar and popup passes edit them).
inline std::vector<std::vector<GlassCmdGPU>> splitIntoDepthLayers(std::span<const GlassCmdGPU> cmds) {
    std::vector<std::vector<GlassCmdGPU>> layers;
    if (cmds.empty()) return layers;
    std::vector<GlassBounds> bounds;
    bounds.reserve(cmds.size());
    auto first = cmds.begin();
    for (auto it = first; it != cmds.end(); ++it) {
        const auto box = depthBounds(*it);
        if (std::any_of(bounds.begin(), bounds.end(), [&](const auto& b) { return b.overlaps(box); })) {
            layers.emplace_back(first, it);
            first = it;
            bounds.clear();
        }
        bounds.push_back(box);
    }
    layers.emplace_back(first, cmds.end());
    return layers;
}

} // namespace lg::detail
