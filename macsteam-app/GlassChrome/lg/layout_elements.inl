// Included by elements.hpp
#pragma once
namespace lg {

// Optional host layers. Call these independently of titlebar blur and controls.
inline void drawWindowBackground(const ElementContext& ctx, DrawList& out, const WindowConfig& cfg) {
    if (ctx.custom && ctx.custom->theme.backdropOverride)
        out.backdrop.style = uint32_t(*ctx.custom->theme.backdropOverride);
    auto fill = cfg.backgroundFill;
    if (!fill && ctx.custom) fill = ctx.custom->theme.windowBackground;
    if (fill) out.backdropRects.push_back(makeRectCmd(ctx, {0,0,ctx.vpW,ctx.vpH}, cfg.cornerRadius, *fill));
    if (ctx.custom && ctx.custom->theme.contentBackground && ctx.vpH > cfg.titlebarHeight)
        out.backdropRects.push_back(makeRectCmd(ctx, {0,cfg.titlebarHeight,ctx.vpW,ctx.vpH-cfg.titlebarHeight},
                                                0, *ctx.custom->theme.contentBackground));
}
inline void drawWindowTitle(const ElementContext& ctx, DrawList& out, Rect area, const WindowConfig& cfg) {
    if (!cfg.showTitle || cfg.title.empty() || area.w <= 0 || area.h <= 0) return;
    auto theme = themeFor(ctx);
    auto color = cfg.titleColor.value_or(ctx.windowActive ? theme.textPrimary : theme.textDisabled);
    putTextCmd(ctx, out, cfg.title, area.center().x, area.center().y, cfg.titleFontSize, cfg.titleFontWeight,
               color, 1, 2, {area.x,area.y,area.w,area.h});
}
inline void drawWindowOverlay(const ElementContext& ctx, DrawList& out, const WindowConfig& cfg) {
    if (cfg.customWindowOverlay)
        cfg.customWindowOverlay({out, {0,0,ctx.vpW,ctx.vpH}, {}, 2, ctx.darkMode});
}

inline int hitTestTrafficLights(Vec2 point, const TrafficLightsConfig& config) {
    return hitTestTrafficLights(point, config.offsetX, config.offsetY, &config);
}
inline void drawTrafficLights(const ElementContext& ctx, DrawList& out, const TrafficLightsConfig& config,
                              bool hovered, int pressed = -1, bool overlay = true) {
    drawTrafficLights(ctx, out, config.offsetX, config.offsetY, hovered, &config, ctx.windowActive, pressed, overlay);
}

inline float sidebarWidthForDrag(const SidebarConfig& config, float initialWidth, float deltaX) {
    if (!config.resizable) return initialWidth;
    float lo = std::max(0.f, config.minWidth);
    float change = config.side == SidebarConfig::Side::Right ? -deltaX : deltaX;
    return std::clamp(initialWidth + change, lo, std::max(lo, config.maxWidth));
}

// Returns a content rectangle, with no built-in title, children or gestures.
inline Rect drawCardSurface(const ElementContext& ctx, DrawList& out, Rect r, const CardConfig& cfg,
                            ControlState state = {}, const ControlPainter& content = {}) {
    if (r.w <= 0 || r.h <= 0) return {};
    auto theme = themeFor(ctx);
    float maxRadius = std::min(r.w, r.h) / 2;
    float radius = resolveCornerRadius(cfg.cornerRadius, maxRadius * 2);
    if (cfg.useGlassSurface) {
        GlassEffect effect;
        effect.radius = radius;
        effect.style = cfg.glass;
        if (!effect.style.fillColor) effect.style.fillColor = cfg.fillColor;
        effect.draw(ctx, out, r, state);
        radius = out.glassMain.back().shapes[0].radius;
    }
    if (!cfg.useGlassSurface || cfg.borderWidth > 0)
        out.uiMainRects.push_back(makeRectCmd(ctx, r, radius,
            cfg.useGlassSurface ? Vec4{} : cfg.fillColor.value_or(theme.groupBoxBg),
            cfg.borderColor.value_or(theme.groupBoxBorder), std::max(0.f,cfg.borderWidth)));
    auto inner = r.inset(clampf(cfg.padding, 0, maxRadius));
    if (content) content(ctx, out, inner, state);
    return inner;
}
inline void drawCardLabel(const ElementContext& ctx, DrawList& out, Rect r, const std::string& text,
                          const CardConfig& cfg, bool subtitle = false, float size = 13) {
    auto theme = themeFor(ctx);
    auto color = subtitle ? cfg.subtitleColor.value_or(theme.textSecondary)
                          : cfg.titleColor.value_or(theme.textPrimary);
    putTextCmd(ctx, out, text, r.x, r.center().y, size, subtitle ? FontWeight::Regular : FontWeight::Semibold,
               color, 0, 1, {r.x,r.y,r.w,r.h});
}

// The host can measure, paint the border, title and content independently.
struct CardTitle {
    enum class Position { Top, Bottom, Above, Below, Hidden };
    std::string text;
    Position position = Position::Top;
    float fontSize = 13, gap = 6;
    FontWeight fontWeight = FontWeight::Semibold;
    std::function<float(float)> measureHeight; // Available width in points.
    ControlPainter draw;
    bool outside() const { return position == Position::Above || position == Position::Below; }
    bool first() const { return position == Position::Top || position == Position::Above; }
    float height(float width) const {
        if (position == Position::Hidden || (text.empty() && !draw)) return 0;
        return std::max(0.f, measureHeight ? measureHeight(width) : fontSize * 1.3f);
    }
};

struct CardLayout {
    Rect border, title, content;
};

inline Rect cardFrameForContent(Rect content, const CardConfig& cfg, const CardTitle& title = {}) {
    Rect frame = content.inset(-std::max(0.f, cfg.padding));
    float h = title.height(content.w);
    if (h > 0) {
        float row = h + std::max(0.f, title.gap);
        frame.h += row;
        if (title.first()) frame.y -= row;
    }
    return frame;
}

inline CardLayout layoutCard(Rect frame, const CardConfig& cfg, const CardTitle& title = {}) {
    if (frame.w <= 0 || frame.h <= 0) return {};
    float pad = clampf(cfg.padding, 0, std::min(frame.w, frame.h) / 2);
    CardLayout result{frame, {}, frame.inset(pad)};
    float h = std::min(result.content.h, title.height(result.content.w));
    if (h <= 0) return result;
    float row = std::min(result.content.h, h + std::max(0.f, title.gap));
    Rect& area = title.outside() ? result.border : result.content;
    result.title = {result.content.x, title.first() ? area.y : area.bottom() - h, result.content.w, h};
    if (title.first()) area.y += row;
    area.h -= row;
    if (title.outside()) result.content = result.border.inset(pad);
    return result;
}

inline void drawCardTitle(const ElementContext& ctx, DrawList& out, const CardLayout& layout,
                          const CardTitle& title, const CardConfig& cfg, ControlState state = {}) {
    Rect r = layout.title;
    if (r.w <= 0 || r.h <= 0) return;
    if (title.draw) return title.draw(ctx, out, r, state);
    auto color = cfg.titleColor.value_or(themeFor(ctx).textPrimary);
    if (!state.enabled) color.w *= .42f;
    putTextCmd(ctx, out, title.text, r.x, r.center().y, title.fontSize, title.fontWeight, color,
               0, 1, {r.x, r.y, r.w, r.h});
}

struct ProgressTrack {
    Rect frame;
    float minimum = 0, maximum = 1, value = 0;
    float radius = -1;
    bool reversed = false;
    std::optional<Vec4> trackColor, fillColor;
    ControlPainter drawTrack, drawFill, drawLabel;
    enum class Style { Bar, Spinning };
    Style style = Style::Bar;
    bool indeterminate = false, displayedWhenStopped = true, animating = false;
    float period = 1.2f, phase = 0, bandFraction = .3f;
    float controlSize = 20;
    void sizeToFit() {
        float size = std::max(0.f, controlSize);
        if (style == Style::Spinning) frame.w = frame.h = size;
        else frame.h = size * .25f;
    }
    void increment(float delta) { value = clampf(value + delta, minimum, std::max(minimum, maximum)); }
    void startAnimation() { animating = true; }
    void stopAnimation() { animating = false; }
    void tick(float seconds) {
        if (indeterminate && animating && seconds > 0 && period > 0)
            phase = std::fmod(phase + seconds / period, 1.f);
    }
    float fraction() const {
        return maximum > minimum ? clampf((value-minimum)/(maximum-minimum),0,1) : 0;
    }
    void draw(const ElementContext& ctx, DrawList& out, ControlState state = {}) const {
        if (frame.w <= 0 || frame.h <= 0) return;
        if (indeterminate && !animating && !displayedWhenStopped) return;
        auto theme = themeFor(ctx);
        auto paint = [&](Rect r, const ControlPainter& painter, Vec4 color) {
            if (painter) return painter(ctx, out, r, state);
            if (!state.enabled) color.w *= .42f;
            out.uiMainRects.push_back(makeRectCmd(ctx, r, resolveCornerRadius(radius,std::min(r.w,r.h)),color));
        };
        auto track = trackColor.value_or(theme.borderedIdle);
        auto active = fillColor.value_or(theme.accentBlue);
        if (style == Style::Spinning) {
            if (drawTrack) drawTrack(ctx, out, frame, state);
            constexpr int count = 12;
            constexpr float turn = 6.283185307f;
            float size = std::min(frame.w, frame.h);
            for (int i = 0; i < count; ++i) {
                float t = float(i) / count;
                float angle = (reversed ? -1 : 1) * t * turn;
                float d = size * .16f;
                auto p = frame.center() + Vec2{std::sin(angle), -std::cos(angle)} * (size * .41f);
                Rect dot{p.x - d/2, p.y - d/2, d, d};
                float amount = indeterminate ? 1 - std::fmod(phase - t + 1, 1.f)
                                             : clampf((fraction() - t) * count, 0, 1);
                if (!drawTrack) paint(dot, {}, track);
                auto color = active;
                color.w *= amount;
                if (amount > 0) paint(dot, drawFill, color);
            }
            if (drawLabel) drawLabel(ctx,out,frame,state);
            return;
        }
        paint(frame, drawTrack, track);
        Rect fill = frame;
        fill.w *= indeterminate ? clampf(bandFraction, 0, 1) : fraction();
        float t = indeterminate ? .5f - .5f * std::cos(phase * 6.283185307f) : 0;
        fill.x += (frame.w - fill.w) * (reversed ? 1 - t : t);
        if (fill.w > 0) paint(fill, drawFill, active);
        if (drawLabel) drawLabel(ctx,out,frame,state);
    }
};

// Positive widths are fixed. Each zero consumes a share of the unused width.
// Under compression, fixed items shrink proportionally and gaps stay bounded.
inline std::vector<Rect> layoutToolbarItems(Rect available, const ToolbarConfig& cfg,
                                             const std::vector<float>& widths) {
    if (!cfg.visible || widths.empty() || available.w <= 0 || available.h <= 0) return {};
    float top = clampf(cfg.topInset, 0, available.h);
    float h = clampf(cfg.height, 0, available.h-top);
    float width = available.w - clampf(cfg.rightInset, 0, available.w);
    float gap = widths.size() > 1 ? clampf(cfg.itemGap,0,width/(widths.size()-1)) : 0;
    float usable = std::max(0.f, width-gap*(widths.size()-1)), fixed = 0;
    size_t flexible = 0;
    for (float w : widths) {
        if (w > 0) fixed += w;
        else ++flexible;
    }
    float scale = fixed > usable ? usable/fixed : 1;
    float share = flexible ? std::max(0.f,usable-fixed)/flexible : 0;
    float x = available.x+width-fixed*scale-share*flexible-gap*(widths.size()-1);
    std::vector<Rect> result;
    for (float w : widths) {
        float size = w > 0 ? w*scale : share;
        result.emplace_back(x,available.y+top,size,h);
        x += size+gap;
    }
    return result;
}

// Apply a shared material to one toolbar slot. The caller owns its contents.
inline ToolbarTransform drawToolbarSlot(const ElementContext& ctx, DrawList& out, Rect frame,
                                         const ToolbarConfig& config, ControlState state = {}) {
    if (!config.visible || frame.w <= 1 || frame.h <= 1) return {};
    auto style = state.selected ? config.activePillBubbleGlass : config.pillGlass;
    if (!style.cornerRadius && config.pillCornerRadius >= 0)
        style.cornerRadius = resolveCornerRadius(config.pillCornerRadius, frame.h);
    if (!state.enabled) style.effectIsInteractive = false;
    return drawToolbarSurface(ctx, out, frame, state.hovered && state.enabled, state.pressed && state.enabled, style);
}
inline void drawToolbarItems(const ElementContext& ctx, DrawList& out, const ToolbarConfig& config,
                             const std::vector<Rect>& slots) {
    if (!config.visible) return;
    for (size_t i = 0; i < config.customItems.size(); ++i) {
        const auto& item = config.customItems[i];
        if (!item.render) continue;
        Rect r = item.customRect;
        if (item.position != SidebarWidgetSlot::Position::CustomOverlay) {
            if (i >= slots.size()) continue;
            r = slots[i];
        }
        if (r.w <= 0 || r.h <= 0) continue;
        bool hover = r.contains(ctx.mouse);
        item.render({out,r,{r.x,r.y,r.w,r.h},1,ctx.darkMode,false,false,hover,hover && ctx.pointerDown});
    }
}

// One host-owned tile in window coordinates. Its state and actions belong to the caller.
struct DockItem {
    std::string icon, badgeLabel;
    float iconSize = 0; // Zero fits the slot.
    bool showsBadge = true;
    std::optional<Vec4> iconColor, badgeColor;
    BadgeStyle badgeStyle;
    ControlPainter drawIcon, drawBadge;
};
inline void drawDockItem(const ElementContext& ctx, DrawList& out, Rect r, const DockItem& item,
                         ControlState state = {}) {
    if (r.w <= 0 || r.h <= 0) return;
    auto theme = themeFor(ctx);
    float opacity = state.enabled ? 1.f : .42f;
    if (item.drawIcon) item.drawIcon(ctx, out, r, state);
    else if (!item.icon.empty()) {
        auto color = item.iconColor.value_or(theme.textPrimary);
        color.w *= opacity;
        float size = item.iconSize > 0 ? item.iconSize : std::min(r.w, r.h);
        putTextCmd(ctx, out, item.icon, r.center().x, r.center().y, size, FontWeight::Regular, color,
                   1, 1, {r.x,r.y,r.w,r.h});
    }
    if (!item.showsBadge) return;
    if (item.drawBadge) item.drawBadge(ctx, out, r, state);
    else drawToolbarBadge(ctx, out, {r.right() - 3, r.y - 3}, item.badgeLabel,
                          item.badgeColor.value_or(theme.destructiveRed), 0, opacity, item.badgeStyle);
}

struct DockLayout {
    Rect frame;
    std::vector<Rect> items;
    int hit(Vec2 point) const {
        for (size_t i=0;i<items.size();++i) if (items[i].contains(point)) return int(i);
        return -1;
    }
};
inline DockLayout layoutDock(Rect area, const DockConfig& cfg, size_t count,
                             const std::vector<float>& lift = {}) {
    if (!cfg.visible || !count || area.w <= 0 || area.h <= 0 || cfg.height <= 0 || cfg.iconSize <= 0) return {};
    float gap = std::max(0.f,cfg.iconGap);
    float size = std::min(cfg.iconSize,cfg.height);
    float width = size*count + gap*(count-1) + cfg.height-size;
    float inset = clampf(cfg.bottomInset,0,area.h);
    float scale = std::min({1.f,area.w/width,(area.h-inset)/cfg.height});
    if (scale <= 0) return {};
    DockLayout layout;
    layout.frame = {area.center().x-width*scale/2,area.bottom()-inset-cfg.height*scale,width*scale,cfg.height*scale};
    float x = layout.frame.x+(cfg.height-size)*scale/2;
    for (size_t i=0;i<count;++i) {
        float offset = i<lift.size() ? cfg.bounceHeight*lift[i]*scale : 0;
        layout.items.emplace_back(x,layout.frame.center().y-size*scale/2-offset,size*scale,size*scale);
        x += (size+gap)*scale;
    }
    return layout;
}
inline void drawDockSurface(const ElementContext& ctx, DrawList& out, const DockLayout& layout,
                            const DockConfig& cfg) {
    if (!cfg.visible || layout.items.empty()) return;
    GlassEffect effect;
    effect.style = cfg.glass;
    if (!effect.style.variant) effect.style.variant = GlassVariant::Dock;
    effect.radius = cfg.cornerRadius;
    effect.draw(ctx,out,layout.frame);
    if (cfg.customOverlay) cfg.customOverlay({out, layout.frame, {}, 1, ctx.darkMode, true});
}

} // namespace lg
