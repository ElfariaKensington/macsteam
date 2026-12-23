// Included by elements.hpp
#pragma once
namespace lg {

inline PopoverTransform drawFloatingPopover(const ElementContext &ctx, DrawList &local, Rect box, Vec2 beak,
                                            float progress = 1, const GlassStyleOverride &glassStyle = {}) {
    progress = clampf(progress, 0.0f, 1.1f);
    if (std::abs(progress - 1.f) < .001f) progress = 1.f;
    if (progress <= .02f || box.w <= 0 || box.h <= 0) return {beak, 0, 0};
    auto xf = drawGlassPopoverFrame(ctx, local, box, beak, progress, 0.f,
                                    glassStyle.variant.value_or(GlassVariant::Menu));
    if (!local.glassOverlay.empty()) {
        auto &panel = local.glassOverlay.back();
        panel.menuSurface = 1u;
        panel.blurMix = clampf(1.00f * ctx.optBlur, 0.0f, 1.0f);
        panel.refractionAmount = 22.0f * xf.scale * ctx.optRefract;
        panel.saturation = 1.24f;
        panel.faceWhite = ctx.darkMode ? 0.78f : 1.00f;
        panel.faceBlack = ctx.darkMode ? 0.22f : 0.18f;
        panel.maxLuma = ctx.darkMode ? 0.44f : 0.99f;
        panel.bleedAmount = 0.14f * ctx.optRefract;
        panel.rimHighlightAmount = (ctx.darkMode ? 0.68f : 0.78f) * ctx.optRim;
        panel.fillColor = ctx.darkMode ? Vec4::rgba(0.24f, 0.245f, 0.265f, 0.34f)
                                       : Vec4::rgba(0.985f, 0.985f, 0.995f, 0.36f);
        panel.shadowAlpha = (ctx.darkMode ? 0.30f : 0.11f) * ctx.optShadow * xf.opacity;
        applyMenuShadow(ctx, panel, xf.scale);
        applyGlassOverride(panel, glassStyle);
        if (glassStyle.cornerRadius)
            panel.shapes[0].radius = clampf(*glassStyle.cornerRadius * xf.scale, 0.f,
                                            std::min(panel.shapes[0].hx, panel.shapes[0].hy));
    }

    return xf;
}
inline void drawPopoverText(const ElementContext &ctx, DrawList &local, const PopoverTransform &xf,
                            const std::string &label, float x, float y, float size, FontWeight weight, Vec4 c,
                            int align = 0, Vec4 clip = {}) {
    Vec2 p = xf.pt(x, y);
    putTextCmd(ctx, local, label, p.x, p.y, size, weight, xf.fade(c), align, 2, clip, xf.scale);
}
inline void drawPopoverRect(const ElementContext &ctx, DrawList &local, const PopoverTransform &xf, Rect r,
                            float radius, Vec4 c, Vec4 clip = {}) {
    local.uiOverlayRects.push_back(
        makeRectCmd(ctx, xf.rect(r), radius * xf.scale, xf.fade(c), {}, 0, {}, 0, 0, clip));
}
inline void drawGlassCloseButton(const ElementContext &ctx, DrawList &local, Rect clear, bool enabled = true,
                                 bool hovered = false, float pressed = 0, const PopoverTransform &xf = {}) {
    if (clear.w <= 0 || clear.h <= 0) return;
    float press = enabled ? clampf(pressed, 0, 1) : 0;
    float hover = enabled && hovered ? 1.f : 0.f;
    ThemeColors theme = themeFor(ctx);
    theme.textPrimary.w = .72f;
    Rect disk = xf.rect(clear.inset(-press));
    auto button =
        makeGlassCmd(ctx, disk, disk.w * .5f, GlassVariant::ControlPill, {}, {}, hover, press);
    button.shadowAlpha *= .26f * xf.opacity;
    button.shadowBlur = 5.f * xf.scale;
    button.shadowOffsetY = 2.f * xf.scale;
    button.hoverRimBias = .97f;
    local.glassOverlay.push_back(button);
    if (press > 0)
        drawPopoverRect(ctx, local, xf, clear.inset(-press), clear.w * .5f + press,
                        Vec4::hex(ctx.darkMode ? 0xffffff : 0, .09f * press));
    drawPopoverText(ctx, local, xf, "sf:xmark", clear.center().x, clear.center().y, 11, FontWeight::Medium,
                    enabled ? theme.textPrimary : theme.textDisabled, 1);
}
inline void drawFileIcon(const ElementContext &ctx, DrawList &out, Vec2 center, const PopoverTransform &xf = {},
                         Vec4 clip = {}) {
    auto layer = [&](const char *name, Vec4 tint, float dy = 0) {
        drawPopoverText(ctx, out, xf, name, center.x, center.y + dy, 28, FontWeight::Regular, tint, 1, clip);
    };
    layer("lg:file.sheet", Vec4::hex(0x072867, .3f), .6f);
    layer("lg:file.sheet", Vec4::hex(0x0c55d4));
    layer("lg:file.fold", Vec4::hex(0x063ca4));
    layer("lg:file.edit", Vec4::hex(0xffffff, .96f));
}
inline void drawProgressTrack(const ElementContext &ctx, DrawList &out, Rect frame, float fraction,
                              bool selected = false, const PopoverTransform &xf = {}, Vec4 clip = {}) {
    auto theme = themeFor(ctx);
    drawPopoverRect(ctx, out, xf, frame, frame.h * .5f, theme.borderedIdle, clip);
    frame.w *= clampf(fraction, 0, 1);
    if (frame.w > 0)
        drawPopoverRect(ctx, out, xf, frame, frame.h * .5f, selected ? Vec4::hex(0xffffff) : theme.accentBlue,
                        clip);
}
inline void drawRoundAction(const ElementContext &ctx, DrawList &out, Vec2 center, const std::string &symbol,
                            bool selected = false, bool pressed = false, const PopoverTransform &xf = {},
                            Vec4 clip = {}) {
    auto theme = themeFor(ctx);
    Vec4 buttonColor = selected ? Vec4::hex(0xffffff, .27f) : theme.textDisabled;
    if (pressed) buttonColor.w = .65f;
    drawPopoverRect(ctx, out, xf, {center.x - 7.25f, center.y - 7.25f, 14.5f, 14.5f}, 7.25f, buttonColor, clip);
    drawPopoverText(ctx, out, xf, symbol, center.x, center.y, 8.0f, FontWeight::Semibold, Vec4::rgba(1, 1, 1, 1), 1,
                    clip);
}

// Transforms every draw command emitted in scope (checkboxes, PopUpButtons,
// GlassButtons, labels, rects, images, nested glass) with the popover's anchor
// scale and opacity so standard controls bloom and retract cleanly like custom
// popover content, without distorting escaped Menu/Tooltip overlays.
struct ScopedPopoverTransform {
    DrawList &out;
    PopoverTransform xf;
    Rect clipBox{};
    size_t glassMainStart, glassChromeStart, glassOverlayStart, glassTopLensStart;
    size_t uiMainStart, uiOverlayStart, textStart, imageStart, overlayStartsStart;
    uint8_t basePriority;

    ScopedPopoverTransform(DrawList &dl, const PopoverTransform &transform, Rect logicalClip = {})
        : out(dl), xf(transform), clipBox(logicalClip),
          glassMainStart(dl.glassMain.size()), glassChromeStart(dl.glassChrome.size()),
          glassOverlayStart(dl.glassOverlay.size()), glassTopLensStart(dl.glassTopLens.size()),
          uiMainStart(dl.uiMainRects.size()), uiOverlayStart(dl.uiOverlayRects.size()),
          textStart(dl.texts.size()), imageStart(dl.images.size()),
          overlayStartsStart(dl.overlayStarts.size()),
          basePriority(dl.currentOverlayPriority()) {}

    ~ScopedPopoverTransform() {
        if (xf.scale <= 0.001f || xf.opacity <= 0.001f) {
            out.glassMain.resize(glassMainStart);
            out.glassChrome.resize(glassChromeStart);
            out.glassOverlay.resize(glassOverlayStart);
            out.glassTopLens.resize(glassTopLensStart);
            out.uiMainRects.resize(uiMainStart);
            out.uiOverlayRects.resize(uiOverlayStart);
            out.texts.resize(textStart);
            out.images.resize(imageStart);
            out.overlayStarts.resize(overlayStartsStart);
            out.currentOverlayPriority_ = basePriority;
            return;
        }
        const bool identity = std::abs(xf.scale - 1.0f) < 0.0005f && xf.opacity >= 0.9995f;
        const bool hasClip = clipBox.w > 0.0f && clipBox.h > 0.0f;
        if (identity && !hasClip) return;

        const uint8_t minEscape = static_cast<uint8_t>(DrawList::OverlayLayer::Menu);
        auto escapes = [&](uint8_t prio) { return prio > basePriority && prio >= minEscape; };
        Rect scaledClip = hasClip ? xf.rect(clipBox) : Rect{};
        auto applyClip = [&](Vec4 &c) {
            c = xf.clip(c);
            if (!hasClip) return;
            Rect r = scaledClip;
            if (c.z > 0.0f && c.w > 0.0f) {
                float x = std::max(r.x, c.x), y = std::max(r.y, c.y);
                r = {x, y, std::max(0.0f, std::min(r.right(), c.x + c.z) - x),
                     std::max(0.0f, std::min(r.bottom(), c.y + c.w) - y)};
            }
            c = r.w > 0.0f && r.h > 0.0f ? Vec4{r.x, r.y, r.w, r.h} : Vec4{-2.f, -2.f, 1.f, 1.f};
        };
        auto transformRects = [&](std::vector<UIRectCmdGPU> &rects, size_t start, bool checkEscape) {
            for (size_t i = start; i < rects.size(); ++i) {
                if (checkEscape && escapes(out.overlayPriorityAtRect(i))) continue;
                auto &r = rects[i];
                Rect box = xf.rect({r.x, r.y, r.w, r.h});
                r.x = box.x; r.y = box.y; r.w = box.w; r.h = box.h;
                r.radius *= xf.scale;
                r.borderWidth *= xf.scale;
                r.shadowBlur *= xf.scale;
                r.shadowOffsetY *= xf.scale;
                r.fillColor.w *= xf.opacity;
                r.borderColor.w *= xf.opacity;
                r.shadowColor.w *= xf.opacity;
                applyClip(r.clipRect);
            }
        };
        auto transformGlass = [&](std::vector<GlassCmdGPU> &cmds, size_t start, bool checkEscape) {
            for (size_t i = start; i < cmds.size(); ++i) {
                if (checkEscape && escapes(out.overlayPriorityAtGlass(i))) continue;
                auto &g = cmds[i];
                uint32_t count = std::min<uint32_t>(g.shapeCount, kMaxShapesPerGroup);
                for (uint32_t s = 0; s < count; ++s) {
                    Vec2 c = xf.pt(g.shapes[s].cx, g.shapes[s].cy);
                    g.shapes[s].cx = c.x;
                    g.shapes[s].cy = c.y;
                    g.shapes[s].hx *= xf.scale;
                    g.shapes[s].hy *= xf.scale;
                    if (g.shapes[s].radius > 0.0f) g.shapes[s].radius *= xf.scale;
                }
                g.mergeSmoothness *= xf.scale;
                g.shadowBlur *= xf.scale;
                g.shadowOffsetY *= xf.scale;
                g.refractionAmount *= xf.scale;
                g.shadowAlpha *= xf.opacity;
                g.fillColor.w *= xf.opacity;
                g.transparency = 1.0f - xf.opacity * (1.0f - g.transparency);
                applyClip(g.clipRect);
            }
        };

        transformGlass(out.glassMain, glassMainStart, false);
        transformGlass(out.glassChrome, glassChromeStart, false);
        transformGlass(out.glassOverlay, glassOverlayStart, true);
        transformGlass(out.glassTopLens, glassTopLensStart, false);
        transformRects(out.uiMainRects, uiMainStart, false);
        transformRects(out.uiOverlayRects, uiOverlayStart, true);

        for (size_t i = textStart; i < out.texts.size(); ++i) {
            auto &t = out.texts[i];
            if (t.tier == 2 && escapes(out.overlayPriorityAtText(i))) continue;
            Vec2 p = xf.pt(t.x, t.y);
            t.x = p.x; t.y = p.y;
            t.drawScale *= xf.scale;
            t.color.w *= xf.opacity;
            applyClip(t.clipRect);
        }
        for (size_t i = imageStart; i < out.images.size(); ++i) {
            auto &img = out.images[i];
            if (img.style.layer == ImageLayer::Overlay && escapes(out.overlayPriorityAtImage(i))) continue;
            img.frame = xf.rect(img.frame);
            img.style.radius *= xf.scale;
            img.style.opacity *= xf.opacity;
            applyClip(img.style.clipRect);
        }
    }

    ScopedPopoverTransform(const ScopedPopoverTransform &) = delete;
    ScopedPopoverTransform &operator=(const ScopedPopoverTransform &) = delete;
};

} // namespace lg
