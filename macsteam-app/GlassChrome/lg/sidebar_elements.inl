// Included by elements.hpp
#pragma once
namespace lg {

// Geometry in points, relative to an arbitrary host surface. Standard header
// and footer text are opt-in. Custom renderers reserve space automatically.
struct SidebarMetrics {
    bool floating = false;
    float inset = 10, top = 0, bottom = 0, spacing = 2, scroll = 0;
    std::optional<float> rowHeight, headerHeight, footerHeight;
};

inline bool sidebarSelectable(const SidebarItem& item) {
    return !item.hidden && item.enabled && item.selectable && !item.isSectionHeader && !item.isSeparator;
}

// Invoke on activation, never as a side effect of painting. Copy the callback
// so the host may rebuild its collection from inside the action.
inline bool activateSidebarItem(SidebarItem& item, bool toggle = false) {
    if (item.hidden || !item.enabled || item.isSectionHeader || item.isSeparator) return false;
    if (toggle) {
        auto action = item.onToggle;
        if (!action) return false;
        item.toggleOn = !item.toggleOn;
        action(item.toggleOn);
    } else {
        if (!item.selectable) return false;
        if (auto action = item.onSelect) action();
    }
    return true;
}

struct SidebarLayout {
    Rect bounds, header, footer, viewport, resizeHandle;
    std::vector<Rect> rows, widgets; // Original indices, including empty slots for hidden rows
    float scroll = 0, maxScroll = 0;
    bool floating = false;

    int hitTest(Vec2 p, const std::vector<SidebarItem>& items) const {
        if (viewport.h <= 0 || viewport.w <= 0 || !viewport.contains(p)) return -1;
        for (size_t i = 0; i < std::min(items.size(), rows.size()); ++i)
            if (rows[i].h > 0 && rows[i].contains(p) && sidebarSelectable(items[i])) return int(i);
        return -1;
    }
};

inline SidebarLayout layoutSidebar(Rect bounds, const std::vector<SidebarItem>& items,
                                   const SidebarConfig& cfg, SidebarMetrics m = {}) {
    using Position = SidebarWidgetSlot::Position;
    SidebarLayout result;
    result.bounds = bounds;
    result.floating = m.floating;
    result.rows.resize(items.size());
    result.widgets.resize(cfg.widgets.size());
    if (bounds.w <= 0 || bounds.h <= 0) return result;
    const float inset = clampf(m.inset, 0, bounds.w / 2);
    float top = bounds.y + std::max(0.f, m.top);
    float bottom = bounds.bottom() - std::max(0.f, m.bottom);
    auto frame = [&](float y, float height) {
        return Rect{bounds.x + inset, y, bounds.w - 2 * inset, std::max(0.f, height)};
    };
    auto place = [&](Position position, float& cursor) {
        for (size_t j = 0; j < cfg.widgets.size(); ++j) {
            const bool pinned = position == Position::Bottom;
            const size_t i = pinned ? cfg.widgets.size() - 1 - j : j;
            const auto& slot = cfg.widgets[i];
            if (slot.position != position) continue;
            float extent = std::max(0.f, slot.height) + std::max(0.f, slot.marginBottom);
            if (pinned) cursor -= extent;
            result.widgets[i] = frame(cursor, slot.height);
            if (!pinned) cursor += extent;
        }
    };
    place(Position::Top, top);
    result.header = frame(top, m.headerHeight.value_or(cfg.customHeader ? 28.f : 0.f));
    top = result.header.bottom();
    place(Position::AboveItems, top);
    place(Position::Bottom, bottom);
    float footer = std::max(0.f, m.footerHeight.value_or(cfg.customFooter ? 40.f : 0.f));
    bottom -= footer;
    result.footer = frame(bottom, footer);
    result.viewport = {bounds.x, top, bounds.w, std::max(0.f, bottom - top)};
    float y = top;
    for (size_t i = 0; i < items.size(); ++i) {
        const auto& item = items[i];
        if (item.hidden) continue;
        float height = item.isSeparator ? 9.f : item.isSectionHeader ? 26.f :
                       m.rowHeight.value_or(m.floating ? 30.f : 28.f);
        auto& r = result.rows[i];
        r = frame(y, item.style.height.value_or(height));
        if (r.h > 0) y = r.bottom() + std::max(0.f, m.spacing);
    }
    place(Position::BelowItems, y);
    result.maxScroll = std::max(0.f, y - top - result.viewport.h);
    result.scroll = clampf(m.scroll, 0, result.maxScroll);
    for (auto& r : result.rows) if (r.h > 0) r.y -= result.scroll;
    for (size_t i = 0; i < cfg.widgets.size(); ++i) {
        const auto& slot = cfg.widgets[i];
        if (slot.position == Position::BelowItems) result.widgets[i].y -= result.scroll;
        if (slot.position == Position::CustomOverlay) result.widgets[i] = slot.customRect;
    }
    if (cfg.resizable) {
        float w = clampf(cfg.resizeHandleWidth, 0, bounds.w);
        float h = clampf(cfg.resizeHandleHeight, 0, bounds.h);
        result.resizeHandle = {cfg.side == SidebarConfig::Side::Left ? bounds.right() - w : bounds.x,
                               bounds.center().y - h / 2, w, h};
    }
    return result;
}

namespace sidebar_detail {
inline Vec4 clip(Rect r, Vec4 parent) {
    if (parent.z <= 0 || parent.w <= 0) return {r.x, r.y, r.w, r.h};
    float x = std::max(r.x, parent.x), y = std::max(r.y, parent.y);
    return {x, y, std::min(r.right(), parent.x + parent.z) - x,
                  std::min(r.bottom(), parent.y + parent.w) - y};
}

inline void render(const SidebarRenderFn& fn, SidebarCustomContext c, Rect frame) {
    if (!fn) return;
    c.rect = frame;
    c.clip = clip(frame, c.clip);
    if (c.clip.z > 0 && c.clip.w > 0) fn(c);
}
} // namespace sidebar_detail

struct SidebarRowState {
    ControlState control;
    bool floating = false;
    Vec4 clip{};
    float lift = 0; // Host animation progress for a dragged selection
    std::optional<Rect> selectionFrame; // Host-interpolated slide or drag position
};

inline void drawSidebarRow(const ElementContext& ctx, DrawList& out, const ThemeColors& tc,
                           Rect r, const SidebarItem& item, SidebarRowState state = {},
                           const SidebarSelectionConfig& selection = {}) {
    using Mode = SidebarSelectionConfig::Mode;
    if (item.hidden || r.w <= 0 || r.h <= 0) return;
    auto control = state.control;
    bool active = control.enabled && item.enabled && ctx.windowActive;
    bool selected = control.selected && sidebarSelectable(item);
    bool hovered = active && control.hovered, pressed = active && control.pressed;
    const auto& style = item.style;
    Vec4 clip = sidebar_detail::clip(r, state.clip);
    if (clip.z <= 0 || clip.w <= 0) return;
    SidebarCustomContext c{out, r, clip, 2, ctx.darkMode, state.floating, selected, hovered, pressed};
    auto rect = [&](Rect box, float radius, Vec4 fill, Vec4 border = {}, float width = 0) {
        if (box.w > 0 && box.h > 0)
            out.uiOverlayRects.push_back(makeRectCmd(ctx, box, radius, fill, border, width, {}, 0, 0, clip));
    };
    float radius = resolveCornerRadius(style.cornerRadius.value_or(state.floating ? 9.f : 7.f), r.h);
    bool highlight = selected && selection.mode != Mode::None;
    bool bubble = highlight && selection.mode == Mode::LiquidGlassBubble;
    float lift = highlight && selection.enableDragGlide ? clampf(state.lift, 0, 1) : 0;
    Rect mark = (selection.animateSlide || lift > 0) ? state.selectionFrame.value_or(r) : r;
    if (mark.w <= 0 || mark.h <= 0) mark = r;
    float markRadius = resolveCornerRadius(selection.cornerRadius.value_or(radius), mark.h);
    if (style.alwaysGlass || bubble || lift > 0) {
        Rect box = bubble || lift > 0 ? mark : r;
        float dx = style.bubbleLiftExpandW == 10 ? selection.liftExpandW : style.bubbleLiftExpandW;
        float dy = style.bubbleLiftExpandH == 8 ? selection.liftExpandH : style.bubbleLiftExpandH;
        box = box.inset(-std::max(0.f, dx) * lift / 2, -std::max(0.f, dy) * lift / 2);
        auto variant = lift > 0 ? GlassVariant::LensKnob : GlassVariant::ControlPill;
        if (bubble || lift > 0) variant = selection.bubbleGlass.variant.value_or(variant);
        variant = style.itemGlass.variant.value_or(variant);
        bool lens = variant == GlassVariant::LensKnob && ctx.windowActive;
        auto glass = makeGlassCmd(ctx, box, lens ? box.h / 2 : bubble ? markRadius : radius,
                                  variant, {}, state.clip, hovered, pressed, active && control.focused);
        if (bubble || lift > 0) applyGlassOverride(glass, selection.bubbleGlass, lens);
        applyGlassOverride(glass, style.itemGlass, lens);
        (lens ? out.glassTopLens : out.glassOverlay).push_back(glass);
    }
    Vec4 ink = Vec4::hex(ctx.darkMode ? 0xffffff : 0);
    Vec4 fill = style.fillColor.value_or(Vec4{});
    if (hovered && !highlight) {
        ink.w = ctx.darkMode ? .055f : .035f;
        fill = style.hoverFillColor.value_or(selection.hoverColor.value_or(ink));
    }
    if (pressed) fill = selection.pressColor.value_or(tc.borderedClicked);
    if (fill.w > 0 || style.borderWidth > 0)
        rect(r, radius, fill, style.borderColor.value_or(tc.separator), style.borderWidth);
    bool accent = highlight && selection.mode == Mode::Accent;
    if (highlight) {
        ink.w = ctx.darkMode ? .11f : .065f;
        Vec4 color = style.selectedFillColor.value_or(selection.fillColor.value_or(
            bubble ? Vec4{} : accent ? tc.accentBlue : ink));
        if (pressed && selection.pressColor) color = *selection.pressColor;
        color.w *= 1 - lift;
        if (color.w > 0 || selection.borderWidth > 0)
            out.uiOverlayRects.push_back(makeRectCmd(ctx, mark, markRadius, color,
                selection.borderColor.value_or(tc.separator), selection.borderWidth, {}, 0, 0, state.clip));
    }
    sidebar_detail::render(item.customBackground, c, r);
    if (item.isSeparator) {
        if (!item.customBackground && !item.customContent)
            rect({r.x, r.center().y, r.w, .5f}, 0, style.borderColor.value_or(tc.separator));
        sidebar_detail::render(item.customContent, c, r);
        sidebar_detail::render(item.customOverlay, c, r);
        return;
    }
    float left = r.x + style.padLeft.value_or(10) + std::max(0, item.indentLevel) * style.indentWidth.value_or(14);
    float right = r.right() - style.padRight.value_or(10);
    float cy = r.center().y, gap = style.iconGap.value_or(10.5f);
    auto text = [&](const std::string& value, Rect slot, float y, float size, FontWeight weight, Vec4 color, int align) {
        Vec4 visible = sidebar_detail::clip(slot, clip);
        if (value.empty() || visible.z <= 0 || visible.w <= 0) return;
        if (!item.enabled || !control.enabled) color = tc.textDisabled;
        putTextCmd(ctx, out, value, align ? slot.center().x : slot.x, y, size, weight, color, align, 2, visible);
    };
    Vec4 label = style.labelColor.value_or(state.floating ? tc.textPrimary : tc.textSecondary);
    Vec4 icon = style.iconColor.value_or(label);
    if (selected) {
        label = style.selectedLabelColor.value_or(style.labelColor.value_or(accent ? Vec4::hex(0xffffff) : tc.textPrimary));
        icon = style.selectedIconColor.value_or(style.iconColor.value_or(accent || state.floating ? label : tc.accentBlue));
    }
    if (item.customLeading || !item.sfIcon.empty() || !item.glyph.empty()) {
        float size = style.iconSize.value_or(13.5f);
        Rect slot{left, r.y, size, r.h};
        if (item.customLeading) sidebar_detail::render(item.customLeading, c, slot);
        else text(item.sfIcon.empty() ? item.glyph : item.sfIcon, slot, cy, size, FontWeight::Regular, icon, 1);
        left += size + gap;
    }
    if (item.customTrailing || !item.badge.empty()) {
        float w = item.customTrailing ? r.h : std::max(18.f, 10 + 6.f * item.badge.size());
        Rect slot{right - w, r.y, w, r.h};
        if (item.customTrailing) sidebar_detail::render(item.customTrailing, c, slot);
        else {
            rect({slot.x, cy - 8, w, 16}, resolveCornerRadius(style.badgeCornerRadius.value_or(8), 16),
                 style.badgeBgColor.value_or(tc.borderedIdle));
            text(item.badge, slot, cy, 10, FontWeight::Medium, style.badgeTextColor.value_or(label), 1);
        }
        right -= w + gap;
    }
    Rect body{left, r.y, right - left, r.h};
    if (item.customContent) sidebar_detail::render(item.customContent, c, body);
    else {
        auto weight = style.fontWeight.value_or(item.isSectionHeader ? FontWeight::Semibold : FontWeight::Regular);
        if (selected) weight = style.selectedFontWeight.value_or(style.fontWeight.value_or(FontWeight::Medium));
        text(item.label, body, cy - (item.subtitle.empty() ? 0 : 6), style.fontSize.value_or(item.isSectionHeader ? 11.5f : 13.f), weight, label, 0);
        text(item.subtitle, body, cy + 7, style.subtitleFontSize.value_or(11), FontWeight::Regular,
             style.subtitleColor.value_or(tc.textSecondary), 0);
        if (item.progress >= 0) rect({left, r.bottom() - 3, body.w * clampf(item.progress, 0, 1), 2}, 1, item.dotColor);
    }
    sidebar_detail::render(item.customOverlay, c, r);
}

// Keep selection, tracking and animation in the host. Use the same item and
// widget order for layout, hit testing and drawing.
struct SidebarState {
    int selected = -1, pressed = -1, focused = -1;
    float lift = 0;
    std::optional<Rect> selectionFrame;
};

inline void drawSidebarContent(const ElementContext& ctx, DrawList& out, const ThemeColors& tc,
                               const SidebarLayout& layout, const std::vector<SidebarItem>& items,
                               const SidebarConfig& cfg, SidebarState state = {}) {
    Rect bounds = layout.bounds;
    if (bounds.w <= 0 || bounds.h <= 0) return;
    Vec4 clip{bounds.x, bounds.y, bounds.w, bounds.h};
    Vec4 viewport = sidebar_detail::clip(layout.viewport, clip);
    auto render = [&](const SidebarRenderFn& fn, Rect r, Vec4 region) {
        if (!fn || region.z <= 0 || region.w <= 0) return;
        bool hover = ctx.windowActive && r.contains(ctx.mouse) &&
                     Rect{region.x, region.y, region.z, region.w}.contains(ctx.mouse);
        sidebar_detail::render(fn, {out, r, region, 2, ctx.darkMode, layout.floating,
                                   false, hover, hover && ctx.pointerDown}, r);
    };
    render(cfg.customBackdrop, bounds, clip);
    auto heading = [&](const SidebarRenderFn& fn, Rect r, const std::string& title,
                       const std::string& subtitle, Vec4 color) {
        if (fn) return render(fn, r, clip);
        auto visible = sidebar_detail::clip(r, clip);
        if (visible.z <= 0 || visible.w <= 0) return;
        float y = r.center().y;
        if (!title.empty()) putTextCmd(ctx, out, title, r.x + 6, subtitle.empty() ? y : y - 7,
                                        11.5f, FontWeight::Semibold, color, 0, 2, visible);
        if (!subtitle.empty()) putTextCmd(ctx, out, subtitle, r.x + 6, title.empty() ? y : y + 7,
                                           11, FontWeight::Regular, tc.textSecondary, 0, 2, visible);
    };
    heading(cfg.customHeader, layout.header, cfg.headerText, {}, cfg.headerColor.value_or(tc.textSecondary));
    heading(cfg.customFooter, layout.footer, layout.floating ? cfg.floatingFooterTitle : cfg.dockedFooterTitle,
            layout.floating ? cfg.floatingFooterSubtitle : cfg.dockedFooterSubtitle, tc.textPrimary);
    if (viewport.z > 0 && viewport.w > 0) {
        int hover = layout.hitTest(ctx.mouse, items);
        for (size_t i = 0; i < std::min(layout.rows.size(), items.size()); ++i) {
            int index = int(i);
            ControlState row{index == state.selected, index == hover, index == state.pressed,
                             index == state.focused, items[i].enabled};
            drawSidebarRow(ctx, out, tc, layout.rows[i], items[i],
                           {row, layout.floating, viewport, state.lift, state.selectionFrame}, cfg.selection);
        }
    }
    for (size_t i = 0; i < std::min(layout.widgets.size(), cfg.widgets.size()); ++i) {
        const auto& slot = cfg.widgets[i];
        render(slot.render, layout.widgets[i],
               slot.position == SidebarWidgetSlot::Position::BelowItems ? viewport : clip);
    }
    auto handle = layout.resizeHandle;
    if (cfg.resizable && cfg.resizeHandleColor && handle.w > 0 && handle.h > 0)
        out.uiOverlayRects.push_back(makeRectCmd(ctx, handle, handle.w / 2, *cfg.resizeHandleColor,
                                                 {}, 0, {}, 0, 0, clip));
    render(cfg.customOverlay, bounds, clip);
}

} // namespace lg

namespace lg {

// Geometry and divider tracking only. The two regions can host any content.
class SidebarSplit {
    std::optional<float> requested_;
    bool collapsed_ = false, dragging_ = false;
    float start_ = 0, width_ = 0;
    std::optional<float> restore_;
  public:
    struct Regions { Rect sidebar, divider, content; };
    SidebarConfig config;
    float preferredThicknessFraction = .25f;
    float minimumContentWidth = 0;
    bool canCollapse = true, canCollapseFromWindowResize = false;
    std::function<void(float)> onResize;
    std::function<void(bool)> onCollapse;

    bool collapsed() const { return collapsed_; }
    bool dragging() const { return dragging_; }
    void setWidth(std::optional<float> width) { requested_ = width; dragging_ = false; }
    void setCollapsed(bool value) {
        if ((value && !canCollapse) || value==collapsed_) return;
        dragging_=false;
        collapsed_=value;
        if (auto callback=onCollapse) callback(value);
    }
    Regions layout(Rect bounds) const {
        float lo=std::max(0.f,config.minWidth);
        float maxPanel=std::max(0.f,bounds.w-std::max(0.f,minimumContentWidth));
        if (collapsed_ || bounds.h<=0 || maxPanel<=0 ||
            (canCollapse && canCollapseFromWindowResize && maxPanel<lo)) return {{},{},bounds};
        float preferred=requested_.value_or(bounds.w*clampf(preferredThicknessFraction,0,1));
        float width=std::min(maxPanel,clampf(preferred,lo,std::max(lo,config.maxWidth)));
        bool right=config.side==SidebarConfig::Side::Right;
        Rect sidebar{right?bounds.right()-width:bounds.x,bounds.y,width,bounds.h};
        Rect content{right?bounds.x:bounds.x+width,bounds.y,bounds.w-width,bounds.h};
        float divider=std::max(0.f,config.dividerWidth);
        return {sidebar,{(right?sidebar.x:content.x)-divider/2,bounds.y,divider,bounds.h},content};
    }
    bool input(const InputEvent& e, Rect bounds) {
        using E=InputEvent;
        if (dragging_ && (e.type==E::Cancel || e.type==E::FocusLost || !config.resizable ||
            (e.type==E::KeyDown && e.keyCode==KeyCode::Escape))) {
            dragging_=false;
            requested_=restore_;
            if (auto callback=onResize) callback(layout(bounds).sidebar.w);
            return true;
        }
        if (e.type==E::MouseDown) {
            auto r=layout(bounds);
            if (!config.resizable || r.sidebar.w<=0 ||
                !r.divider.inset(-3,0).contains({e.x,e.y})) return false;
            if (canCollapse && e.clickCount>=2) { setCollapsed(true); return true; }
            restore_=requested_;
            start_=e.x;
            width_=r.sidebar.w;
            dragging_=true;
            return true;
        }
        if (!dragging_ || (e.type!=E::MouseMove && e.type!=E::MouseUp)) return false;
        float old=layout(bounds).sidebar.w;
        float delta=(e.x-start_)*(config.side==SidebarConfig::Side::Right?-1.f:1.f);
        requested_=width_+delta;
        float next=layout(bounds).sidebar.w;
        requested_=next;
        if (e.type==E::MouseUp) dragging_=false;
        if (old!=next) if (auto callback=onResize) callback(next);
        return true;
    }
};
} // namespace lg
