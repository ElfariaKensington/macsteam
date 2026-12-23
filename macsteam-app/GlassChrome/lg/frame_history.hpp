#pragma once
#include "blur_plan.hpp"
#include <optional>
#include <type_traits>

namespace lg::detail {

// Compare submitted commands, never texture contents. Retain only the image
// revisions, since images are mutable and an old surface may be needed by CEF.
class FrameHistory {
    DrawList previous_;
    std::vector<uint64_t> revisions_;
    bool valid_ = false;

    template<class T>
    static bool sameCommands(const std::vector<T>& a, const std::vector<T>& b) {
        static_assert(std::is_trivially_copyable_v<T>);
        return a.size() == b.size() &&
               (a.empty() || std::memcmp(a.data(), b.data(), a.size() * sizeof(T)) == 0);
    }

    static BackdropUniforms uniforms(const DrawList& list) {
        auto u = list.backdrop;
        // Both shader backends return before reading time for styles 0 and 1.
        // The two animated wallpapers must keep receiving every tick.
        if (u.style <= 1) u.time = 0;
        return u;
    }

public:
    void invalidate() { valid_ = false; }
    bool valid() const { return valid_; }

    bool matchesBase(const DrawList& list) const {
        if (!valid_ || revisions_.size() != list.images.size()) return false;
        const auto u = uniforms(list);
        if (std::memcmp(&previous_.backdrop, &u, sizeof(u))) return false;
        for (size_t i = 0; i < list.images.size(); ++i) {
            const auto& a = list.images[i];
            const auto& b = previous_.images[i];
            if (a.image.revision() != revisions_[i] || a.frame != b.frame || a.style != b.style ||
                a.afterRects != b.afterRects || a.inactive != b.inactive || a.dark != b.dark) return false;
        }
        return sameCommands(previous_.backdropRects, list.backdropRects);
    }

    bool matchesInput(const DrawList& list, GlassInput input) const {
        if (input == GlassInput::None || !matchesBase(list)) return false;
        if (input == GlassInput::Main && !sameCommands(previous_.uiMainRects, list.uiMainRects)) return false;
        // A changing foreground caption must not invalidate the backdrop.
        const int lastTier = input == GlassInput::Main ? 1 : 0;
        auto below = [lastTier](const auto& t) { return t.tier <= lastTier; };
        auto old = previous_.texts.begin();
        for (const auto& text : list.texts) {
            if (!below(text)) continue;
            old = std::find_if(old, previous_.texts.end(), below);
            if (old == previous_.texts.end() || *old++ != text) return false;
        }
        return std::none_of(old, previous_.texts.end(), below);
    }

    bool matches(const DrawList& list) const {
        return matchesBase(list) &&
               sameCommands(previous_.glassMain, list.glassMain) &&
               sameCommands(previous_.uiMainRects, list.uiMainRects) &&
               sameCommands(previous_.glassChrome, list.glassChrome) &&
               sameCommands(previous_.glassOverlay, list.glassOverlay) &&
               sameCommands(previous_.uiOverlayRects, list.uiOverlayRects) &&
               sameCommands(previous_.glassTopLens, list.glassTopLens) &&
               previous_.overlayStarts == list.overlayStarts && previous_.texts == list.texts;
    }

    void remember(const DrawList& list) {
        previous_ = list;
        previous_.backdrop = uniforms(list);
        previous_.popupTarget = nullptr;
        revisions_.resize(list.images.size());
        for (size_t i = 0; i < list.images.size(); ++i) {
            revisions_[i] = list.images[i].image.revision();
            previous_.images[i].image = {};
        }
        valid_ = true;
    }
};

// The renderer already owns the input and blur textures. Only remember what
// they contain. Explicit submissions, invalidations and failed frames cannot
// authorize reuse. A moving lens can reuse a larger region from an earlier tick.
struct GlassInputCache {
    GlassInput source = GlassInput::None;
    BlurRegion coverage{1, 1, 0, 0, false};
    bool popover = false;
    bool ready = false;
    struct FrostKey {
        Vec4 clip, bounds;
        float width, height, mix;
        bool operator==(const FrostKey&) const = default;
    };
    std::optional<FrostKey> horizontal;

    bool begin(GlassInput input, bool allowReuse) {
        const bool reuse = allowReuse && source == input && input != GlassInput::None;
        source = input;
        if (!reuse) {
            coverage = {1, 1, 0, 0, false};
            horizontal.reset();
        }
        return reuse;
    }

    // Only the single-toolbar case has a dedicated, unchanged scratch
    // texture. Tint, transparency and pointer state do not enter this pass.
    bool needsHorizontal(std::span<const GlassCmdGPU> commands) {
        if (source != GlassInput::Backdrop || commands.size() != 1) {
            horizontal.reset();
            return true;
        }
        const auto& g = commands.front();
        const auto b = rasterBounds(g);
        const FrostKey key{g.clipRect, {b.x0, b.y0, b.x1, b.y1}, g.viewportW, g.viewportH, g.blurMix};
        if (horizontal && *horizontal == key) return false;
        horizontal = key;
        return true;
    }

    bool needsBlur(BlurRegion requested, bool panel) {
        if (requested.empty()) return false;
        if (source == GlassInput::None) return true;
        if (coverage.covers(requested) &&
            (!requested.deep || (coverage.deep && panel == popover))) return false;
        coverage = requested;
        popover = panel;
        return true;
    }
};

} // namespace lg::detail
