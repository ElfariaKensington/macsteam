// Shared by the three renderer implementations.
#pragma once
#include "blur_plan.hpp"
#include <map>

namespace lg::detail {
// Main-layer commands do not overlap. Split off the frosted toolbar so
// its vertical pass can read the horizontal result in the medium texture slot.
struct ToolbarFrost {
    std::vector<GlassCmdGPU> horizontal, vertical;

    explicit ToolbarFrost(std::vector<GlassCmdGPU>& layer) {
        std::erase_if(layer, [&](const GlassCmdGPU& g) {
            if (!g.toolbarSurface || g.refractionHeight != 0.f || g.refractionAmount != 0.f ||
                g.shapeCount != 1 || g.shapes[0].radius != 0.f || g.blurMix <= 0.f)
                return false;
            vertical.emplace_back(g).refractionHeight = -3.f;
            auto& pass = horizontal.emplace_back(g);
            pass.refractionHeight = -2.f;
            // Include the support of the vertical kernel and a bilinear guard.
            auto& s = pass.shapes[0];
            s.hy += 3.f * 18.f * g.blurMix + 1.f;
            pass.clipRect = {s.cx - s.hx, s.cy - s.hy, 2.f * s.hx, 2.f * s.hy};
            vertical.back().clipRect = {g.shapes[0].cx - g.shapes[0].hx, g.shapes[0].cy - g.shapes[0].hy,
                                        2.f * g.shapes[0].hx, 2.f * g.shapes[0].hy};
            return true;
        });
    }
};

template<class T> class ImageCache {
    using Key = std::weak_ptr<ImageData>;
    struct Entry { T texture{}; uint64_t revision = 0; };
    std::map<Key,Entry,std::owner_less<Key>> entries_;
public:
    void prune() { std::erase_if(entries_, [](const auto& p) { return p.first.expired(); }); }

    template<class Upload> T* get(const Image& image, Upload upload) {
        if (!image.data_) return nullptr;
        auto& entry = entries_[image.data_];
        const auto& data = *image.data_;
        if (entry.revision != data.revision) {
            if (!upload(entry.texture,data)) return nullptr;
            entry.revision = data.revision;
        }
        return &entry.texture;
    }
};

struct alignas(16) ImageUniforms {
    Vec4 frame, uv, tint, viewportRadius, limits, clipRect;
};

inline ImageUniforms imageUniforms(const ImageCall& call, float w, float h) {
    const auto& style = call.style;
    Rect dst = call.frame;
    const float iw = float(call.image.width()), ih = float(call.image.height());
    Rect src = style.source;
    if (src.w == 0 && src.h == 0) src = {0,0,iw,ih};
    const float ratio = (dst.w / dst.h) / (src.w / src.h);
    auto shrink = [](float& pos, float& length, float scale) {
        pos += length*(1-scale)*.5f;
        length *= scale;
    };
    if (style.scale == ImageScale::Fit) {
        if (ratio > 1) shrink(dst.x,dst.w,1/ratio);
        else shrink(dst.y,dst.h,ratio);
    } else if (style.scale == ImageScale::Fill) {
        if (ratio > 1) shrink(src.y,src.h,1/ratio);
        else shrink(src.x,src.w,ratio);
    }
    auto tint = style.tint;
    tint.w *= clampf(style.opacity,0,1);
    float radius = clampf(style.radius,0,.5f*std::min(dst.w,dst.h));
    float dx = .5f*std::min(src.w,1.f), dy = .5f*std::min(src.h,1.f);
    return {{dst.x,dst.y,dst.w,dst.h}, {src.x/iw,src.y/ih,src.w/iw,src.h/ih}, tint,
            {w,h,radius,call.dark ? -call.inactive : call.inactive},
            {(src.x+dx)/iw,(src.y+dy)/ih,(src.right()-dx)/iw,(src.bottom()-dy)/ih},style.clipRect};
}

// Overlay panel boundaries keep the glass and the foreground UI it owns in
// z-priority order, preserving submission order within each layer.
struct OverlayGroup {
    std::span<const GlassCmdGPU> glass;
    std::span<const UIRectCmdGPU> rects;
    std::span<const DrawList::TextCall> texts;
    std::span<const ImageCall> images;
    size_t rectOffset, textOffset;
    uint8_t priority = static_cast<uint8_t>(DrawList::OverlayLayer::Content);
};

inline std::vector<OverlayGroup> overlayGroups(const DrawList& list) {
    std::vector<OverlayGroup> groups;
    DrawList::OverlayStart start{};
    const DrawList::OverlayStart sizes{list.glassOverlay.size(), list.uiOverlayRects.size(),
                                       list.texts.size(), list.images.size(),
                                       list.currentOverlayPriority()};
    auto append = [&](DrawList::OverlayStart end) {
        uint8_t nextPriority = end.priority;
        end.glass = std::clamp(end.glass, start.glass, sizes.glass);
        end.rects = std::clamp(end.rects, start.rects, sizes.rects);
        end.texts = std::clamp(end.texts, start.texts, sizes.texts);
        end.images = std::clamp(end.images, start.images, sizes.images);
        if (!start.sameOffsets(end)) {
            auto slice = [](const auto& commands, size_t first, size_t last) {
                return std::span(commands).subspan(first, last-first);
            };
            groups.push_back({slice(list.glassOverlay,start.glass,end.glass),
                              slice(list.uiOverlayRects,start.rects,end.rects),
                              slice(list.texts,start.texts,end.texts),
                              slice(list.images,start.images,end.images),
                              start.rects, start.texts, start.priority});
        }
        start = end;
        start.priority = nextPriority;
    };
    for (const auto& end : list.overlayStarts) append(end);
    append(sizes);
    std::stable_sort(groups.begin(), groups.end(), [](const OverlayGroup& a, const OverlayGroup& b) {
        return a.priority < b.priority;
    });
    return groups;
}

struct OverlayPass {
    std::vector<GlassCmdGPU> glass;
    std::span<const UIRectCmdGPU> rects;
    std::span<const DrawList::TextCall> texts;
    std::span<const ImageCall> images;
    size_t rectOffset = 0;
    // GPU menuSurface 2 is reserved for a single rectangular popover.
    bool usesPopoverBlur() const { return glass.size() == 1 && glass.front().menuSurface == 2u; }
};

template<class Split>
std::vector<OverlayPass> overlayPasses(const DrawList& list, Split split) {
    std::vector<OverlayPass> passes;
    constexpr uint8_t kLensPriority = 5; // After Content (0), before Panel (10)/Popover/Menu/Alert/Tooltip
    bool lensEmitted = list.glassTopLens.empty();
    auto emitLens = [&]() {
        if (lensEmitted) return;
        lensEmitted = true;
        passes.push_back({list.glassTopLens, {}, {}, {}, 0});
    };
    for (const auto& group : overlayGroups(list)) {
        if (!lensEmitted && group.priority >= kLensPriority) emitLens();
        auto layers = split(group.glass);
        const bool hasUI = !group.rects.empty() ||
            std::any_of(group.texts.begin(), group.texts.end(), [](const auto& t) { return t.tier == 2; }) ||
            std::any_of(group.images.begin(), group.images.end(), [](const auto& i) { return i.style.layer == ImageLayer::Overlay; });
        if (layers.empty() && !hasUI) continue;
        if (layers.empty()) passes.emplace_back();
        for (auto& layer : layers) {
            // Only a standalone, arrowless popover gets the tighter blur.
            const bool panel = group.priority == static_cast<uint8_t>(DrawList::OverlayLayer::Popover) &&
                               layer.size() == 1 && layer.front().menuSurface && layer.front().shapeCount == 1;
            if (panel) layer.front().menuSurface = 2u;
            passes.push_back({std::move(layer), {}, {}, {}, 0});
        }
        auto& pass = passes.back();
        pass.rects = group.rects;
        pass.texts = group.texts;
        pass.images = group.images;
        pass.rectOffset = group.rectOffset;
    }
    emitLens();
    if (passes.empty()) passes.emplace_back();
    return passes;
}

// Only a glass layer samples the completed scene. Keep all intervening UI on
// the current target, and write the last sampling pass directly to the output.
// In particular, a frame without glass needs just the backdrop pass.
template<class Backdrop, class Glass, class UI>
void compositeScene(const DrawList& list, Backdrop backdrop, Glass glass, UI ui) {
    auto main = splitIntoDepthLayers(list.glassMain);
    auto overlays = overlayPasses(list, splitIntoDepthLayers);
    size_t remaining = main.size() + !list.glassChrome.empty();
    for (const auto& pass : overlays) remaining += !pass.glass.empty();

    // Only a single glass layer leaves its input and pyramid intact. An
    // overlay with preceding overlay UI does not have a simple input tier.
    GlassInput input = GlassInput::None;
    if (remaining == 1) {
        if (!main.empty()) input = GlassInput::Backdrop;
        else if (!list.glassChrome.empty() || !overlays.front().glass.empty()) input = GlassInput::Main;
    }
    const bool reused = backdrop(remaining == 0, input);
    for (auto& layer : main) {
        ToolbarFrost frost(layer);
        glass(layer, &frost, false, --remaining == 0);
    }
    if (!reused || input != GlassInput::Main)
        ui(list.uiMainRects, list.images, list.texts, ImageLayer::Main, 1, 0);
    if (!list.glassChrome.empty())
        glass(list.glassChrome, nullptr, false, --remaining == 0);
    for (const auto& pass : overlays) {
        if (!pass.glass.empty())
            glass(pass.glass, nullptr, pass.usesPopoverBlur(), --remaining == 0);
        if (!pass.rects.empty() || !pass.images.empty() || !pass.texts.empty())
            ui(pass.rects, pass.images, pass.texts, ImageLayer::Overlay, 2, pass.rectOffset);
    }
}

// Preserve submission order with rectangles in each tier. Text follows both.
template<class Rects, class Bitmap>
void drawLayer(std::span<const UIRectCmdGPU> rects, std::span<const ImageCall> images,
               ImageLayer layer, Rect viewport, Rects emitRects, Bitmap emitImage, size_t rectOffset = 0) {
    size_t cursor = 0;
    for (const auto& call : images) {
        if (call.style.layer != layer || !call.image || call.style.opacity <= 0) continue;
        size_t relative = call.afterRects > rectOffset ? call.afterRects - rectOffset : 0;
        size_t end = std::clamp(relative,cursor,rects.size());
        if (end > cursor) emitRects(rects.subspan(cursor,end-cursor));
        cursor = end;
        auto u = imageUniforms(call,viewport.w,viewport.h);
        u.frame.x -= viewport.x;
        u.frame.y -= viewport.y;
        u.clipRect.x -= viewport.x;
        u.clipRect.y -= viewport.y;
        emitImage(call.image,u);
    }
    if (cursor < rects.size()) emitRects(rects.subspan(cursor));
}
} // namespace lg::detail
