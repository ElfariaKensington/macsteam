// Included by elements.hpp after ToolbarModel.
#pragma once
namespace lg {

struct PreferenceToolbarStyle {
    float cornerRadius = 10, labelSize = 12, iconLabelGap = 5;
    FontWeight labelWeight = FontWeight::Regular;
    std::optional<Vec4> foreground, selectedForeground, inactiveForeground, hoverFill;
    GlassStyleOverride selectionGlass;
    ToolTipStyle tooltip;
    float tooltipDelay = .75f;
};

// Fixed-order preference toolbar. ToolbarModel supplies identifiers, item
// metadata, validation, programmatic customization and selection/action hooks.
// Persisting or editing the item configuration remains a host decision.
class PreferenceToolbar {
    std::optional<std::string> hovered_, captured_, released_;
    float hoverTime_ = 0;
    GlassInteractionState interaction_;

    static const ToolbarLayout::Slot* slotAt(const ToolbarLayout& layout, Vec2 point) {
        for (const auto& slot : layout.visibleItems)
            if (slot.frame.contains(point)) return &slot;
        return nullptr;
    }
    void updateHover(const ToolbarLayout& layout, Vec2 point) {
        const auto* slot = slotAt(layout, point);
        auto id = slot ? std::optional(slot->id) : std::nullopt;
        if (id != hovered_) { hovered_ = std::move(id); hoverTime_ = 0; }
    }
    bool navigate(const InputEvent& event, const ToolbarLayout& layout) {
        const auto& slots = layout.visibleItems;
        if (slots.empty()) return false;
        auto selectable = [&](const auto& slot) {
            const auto* item = model.find(slot.id);
            return slot.state.enabled && item && item->selectable;
        };
        if (event.keyCode == KeyCode::Tab && event.ctrl && !event.cmd) {
            auto current = std::find_if(slots.begin(), slots.end(), [&](const auto& slot) { return slot.state.selected; });
            int index = current == slots.end() ? (event.shift ? 0 : -1) : int(current - slots.begin());
            int count = int(slots.size());
            int direction = event.shift ? -1 : 1;
            for (int i = 0; i < count; ++i) {
                index = (index + direction + count) % count;
                if (selectable(slots[index])) return model.perform(slots[index].id);
            }
            return false;
        }
#if defined(__APPLE__)
        const bool primary = event.cmd && !event.ctrl;
#else
        const bool primary = event.ctrl != event.cmd;
#endif
        if (!primary || event.alt || event.shift || event.ch < '1' || event.ch > '9') return false;
        auto index = size_t(event.ch - '1');
        return index < slots.size() && selectable(slots[index]) && model.perform(slots[index].id);
    }

    // ToolbarArtwork uses the main-UI tier by contract. Lift its bitmap/text
    // and rectangle commands together into the preference toolbar's overlay.
    static void drawArtwork(const ElementContext& ctx, DrawList& out, const ToolbarIcon& icon,
                            Rect box, float opacity) {
        DrawList artwork;
        drawToolbarArtwork(ctx, artwork, icon.artwork, box, opacity, 0);
        auto append = [&](const auto& rects, ImageLayer layer) {
            const size_t offset = out.uiOverlayRects.size();
            out.uiOverlayRects.insert(out.uiOverlayRects.end(), rects.begin(), rects.end());
            for (auto& image : artwork.images) {
                if (image.style.layer != layer || !image.image) continue;
                auto call = std::move(image);
                call.style.layer = ImageLayer::Overlay;
                call.afterRects += offset;
                out.images.push_back(std::move(call));
            }
        };
        append(artwork.uiMainRects, ImageLayer::Main);
        append(artwork.uiOverlayRects, ImageLayer::Overlay);
        for (auto& text : artwork.texts) {
            if (text.tier == 0) continue;
            text.tier = 2;
            out.texts.push_back(std::move(text));
        }
    }

public:
    enum class DisplayMode { IconAndLabel, IconOnly, LabelOnly };
    ToolbarModel model;
    PreferenceToolbarStyle style;
    DisplayMode displayMode = DisplayMode::IconAndLabel;
    Rect frame{};
    bool keyboardNavigation = true;

    PreferenceToolbar() {
        model.config.height = 48;
        model.config.topInset = 0;
        model.config.rightInset = 0;
        model.config.itemGap = 4;
    }

    // Allocate the available width proportionally to item widths, including
    // hidden/visible changes, without dropping a visible preference item.
    ToolbarLayout layout() const {
        ToolbarLayout result;
        const auto& config = model.config;
        if (!config.visible || frame.w <= 0 || frame.h <= 0) return result;
        float total = 0;
        for (const auto& item : model.items()) {
            if (item.hidden) continue;
            total += item.width;
            result.visibleItems.push_back({item.id, {}, {}});
        }
        if (result.visibleItems.empty() || total <= 0) return result;
        float inset = clampf(config.rightInset, 0, frame.w);
        float room = frame.w - inset;
        float top = clampf(config.topInset, 0, frame.h);
        float height = clampf(config.height, 0, frame.h - top);
        float gap = clampf(config.itemGap, 0, room / (2 * float(result.visibleItems.size())));
        float usable = room - gap * float(result.visibleItems.size() - 1);
        if (usable <= 0 || height <= 0) { result.visibleItems.clear(); return result; }
        float x = frame.x;
        for (auto& slot : result.visibleItems) {
            float width = usable * model.find(slot.id)->width / total;
            slot.frame = {x, frame.y + top, width, height};
            x += width + gap;
        }
        for (auto& slot : result.visibleItems) {
            const auto& item = *model.find(slot.id);
            slot.state.enabled = item.autovalidates ? item.validate() : item.enabled;
            slot.state.selected = model.selectedItemIdentifier() == slot.id;
        }
        return result;
    }
    std::vector<std::string> allowedItemIdentifiers() const { return model.itemIdentifiers(); }
    std::vector<std::string> visibleItemIdentifiers() const {
        std::vector<std::string> ids;
        for (const auto& item : model.items()) if (!item.hidden) ids.push_back(item.id);
        return ids;
    }
    std::vector<std::string> selectableItemIdentifiers() const {
        std::vector<std::string> ids;
        for (const auto& item : model.items()) if (item.selectable) ids.push_back(item.id);
        return ids;
    }
    bool setItemVisible(const std::string& id, bool visible) {
        const auto* item = model.find(id);
        if (!item) return false;
        if (item->hidden == !visible) return true;
        auto updated = *item;
        updated.hidden = !visible;
        return model.replace(std::move(updated));
    }
    void resetInteraction() {
        hovered_.reset(); captured_.reset(); released_.reset();
        hoverTime_ = 0;
        interaction_ = {};
    }
    void tick(float dt, bool reducedMotion = false) {
        if (hovered_ && !captured_) hoverTime_ += std::max(0.f, dt);
        if (!captured_ && !released_) return;
        interaction_.step(dt, true, reducedMotion);
        if (released_ && interaction_.effectivePress(true) < .001f &&
            interaction_.offsetSpring.value().lenSq() < .0001f &&
            (interaction_.stretchSpring.value() - Vec2{1,1}).lenSq() < .000001f)
            released_.reset();
    }
    bool input(const InputEvent& event) {
        using E = InputEvent;
        if (event.type == E::Cancel || event.type == E::FocusLost) { resetInteraction(); return false; }
        auto slots = layout();
        if (event.type == E::KeyDown) {
            if (event.keyCode == KeyCode::Escape && captured_) { resetInteraction(); return true; }
            return keyboardNavigation && navigate(event, slots);
        }
        if (event.type != E::MouseMove && event.type != E::MouseDown &&
            event.type != E::MouseUp && event.type != E::PointerLeave) return false;
        Vec2 point{event.x, event.y};
        if (event.type == E::PointerLeave) { hovered_.reset(); hoverTime_ = 0; }
        else updateHover(slots, point);
        if (event.type == E::MouseDown) {
            const auto* slot = slotAt(slots, point);
            if (!slot) return false;
            captured_ = slot->state.enabled ? std::optional(slot->id) : std::nullopt;
            released_.reset();
            interaction_ = {};
            if (captured_) {
                interaction_.onPointerDown(point);
                interaction_.pressSpring = Spring1D{1, .22f, .85f};
            }
            hoverTime_ = 0;
            return true;
        }
        if (!captured_) return false;
        const auto* slot = slots.find(*captured_);
        if (!slot || !slot->state.enabled) { resetInteraction(); return true; }
        const bool inside = event.type != E::PointerLeave && slot->frame.contains(point);
        if (event.type != E::MouseUp) {
            interaction_.onPointerMove(point, inside, slot->frame);
            return true;
        }
        const bool commit = interaction_.onPointerUp(point, inside, slot->frame);
        released_ = captured_;
        captured_.reset();
        hoverTime_ = 0;
        if (commit) model.perform(slot->id);
        return true;
    }

    void draw(const ElementContext& ctx, DrawList& out, Renderer* renderer = nullptr) const {
        auto colors = themeFor(ctx);
        for (auto slot : layout().visibleItems) {
            const auto& item = *model.find(slot.id);
            auto& state = slot.state;
            Rect r = slot.frame;
            const bool interactive = ctx.windowActive && state.enabled;
            const bool tracking = interactive && (captured_ == slot.id || released_ == slot.id);
            state.hovered = interactive && (!captured_ || captured_ == slot.id) && r.contains(ctx.mouse);
            state.pressed = interactive && captured_ == slot.id && state.hovered;
            const bool motion = tracking && style.selectionGlass.effectIsInteractive.value_or(true) &&
                                (!ctx.custom || ctx.custom->globalGlass.effectIsInteractive.value_or(true));
            const auto offset = interaction_.effectiveOffset(interactive, motion);
            const auto stretch = interaction_.effectiveStretch(interactive, motion);
            // Translate content with its glass without resizing text or moving the hit target.
            r.x += offset.x;
            r.y += offset.y;
            float radius = clampf(style.cornerRadius, 0, std::min(r.w,r.h) * .5f);
            Vec4 clip{r.x,r.y,r.w,r.h};
            float lift = tracking ? clampf(interaction_.pressSpring.value, 0, 1) : 0;
            if (state.selected || lift > .001f) {
                auto variant = style.selectionGlass.variant.value_or(GlassVariant::ControlPill);
                const auto surface = r.inset(r.w * (1 - stretch.x) * .5f, r.h * (1 - stretch.y) * .5f);
                auto glass = makeGlassCmd(ctx, surface, radius, variant, {}, {}, state.hovered ? .4f : 0, lift);
                if (tracking) interaction_.applyShinePoint(glass);
                // A preferences selection is a shallow inset material. Its
                // fine rim remains visible over both light and dark sheets.
                glass.refractionAmount *= .42f;
                glass.refractionHeight *= .5f;
                glass.rimHighlightAmount *= .58f;
                glass.shadowAlpha *= .38f;
                glass.shadowBlur = 4;
                glass.shadowOffsetY = 1;
                applyGlassOverride(glass, style.selectionGlass, variant == GlassVariant::LensKnob);
                const float opacity = state.selected ? 1.f : lift;
                glass.transparency = 1.f - (1.f - glass.transparency) * opacity;
                out.glassOverlay.push_back(glass);
                Vec4 edge = Vec4::hex(ctx.darkMode ? 0xffffff : 0, ctx.darkMode ? .12f : .09f);
                edge.w *= opacity;
                out.uiOverlayRects.push_back(makeRectCmd(ctx,surface,radius,{},edge,.5f));
            } else if (state.hovered) {
                auto fill = style.hoverFill.value_or(Vec4::hex(ctx.darkMode ? 0xffffff : 0, .04f));
                out.uiOverlayRects.push_back(makeRectCmd(ctx,r,radius,fill));
            }
            Vec4 ink = state.selected ? style.selectedForeground.value_or(colors.accentBlue) : style.foreground.value_or(colors.textSecondary);
            if (!ctx.windowActive) ink = style.inactiveForeground.value_or(colors.textSecondary);
            if (!state.enabled) ink.w *= .43f;
            if (item.draw) { item.draw(ctx,out,r,state); continue; }
            const bool iconShown = displayMode != DisplayMode::LabelOnly && (item.icon.artwork || !item.icon.symbol.empty());
            const bool labelShown = displayMode != DisplayMode::IconOnly && !item.label.empty();
            float iconSize = std::max(0.f, std::min({item.icon.size,r.w-4,r.h}));
            float labelSize = std::min(std::max(0.f,style.labelSize),r.h);
            float gap = iconShown && labelShown ? std::max(0.f,style.iconLabelGap) : 0;
            float scale = std::min(1.f,r.h/std::max(1.f,(iconShown?iconSize:0)+(labelShown?labelSize:0)+gap+4));
            iconSize *= scale; labelSize *= scale; gap *= scale;
            float groupHeight = (iconShown?iconSize:0)+(labelShown?labelSize:0)+gap;
            float y = r.center().y - groupHeight*.5f;
            if (iconShown && iconSize > 0) {
                Vec4 iconInk = item.icon.foreground.value_or(ink);
                if (item.icon.foreground && !state.enabled) iconInk.w *= .43f;
                if (!item.icon.enabled) iconInk.w *= .43f;
                iconInk.w *= clampf(item.icon.opacity,0,1);
                Rect iconBox{r.center().x-iconSize*.5f,y,iconSize,iconSize};
                if (item.icon.artwork) drawArtwork(ctx,out,item.icon,iconBox,iconInk.w);
                else putTextCmd(ctx,out,item.icon.symbol,iconBox.center().x+item.icon.opticalOffset.x,
                    iconBox.center().y+item.icon.opticalOffset.y,iconSize,item.icon.weight,iconInk,1,2,clip);
                y += iconSize + gap;
            }
            if (labelShown && labelSize > 0) {
                auto label = renderer ? fitToolbarLabel(*renderer,item.label,std::max(0.f,r.w-4)*13.f/labelSize) : item.label;
                putTextCmd(ctx,out,label,r.center().x,y+labelSize*.5f,labelSize,style.labelWeight,ink,1,2,clip);
            }
        }
    }
    void drawToolTip(const ElementContext& ctx, DrawList& out, Renderer& renderer) const {
        if (!ctx.windowActive || !hovered_ || captured_ || hoverTime_ < style.tooltipDelay) return;
        auto slots = layout();
        const auto* slot = slots.find(*hovered_);
        const auto* item = model.find(*hovered_);
        if (!slot || !item || item->toolTip.empty() || !slot->frame.contains(ctx.mouse)) return;
        float width = std::min(ctx.vpW,renderer.measureTextWidth(item->toolTip,style.tooltip.fontSize,style.tooltip.weight)+14.f);
        float height = style.tooltip.fontSize + 10;
        float top = std::min(ctx.vpH-height, slot->frame.bottom()+5);
        Rect box{clampf(slot->frame.center().x-width*.5f,0,std::max(0.f,ctx.vpW-width)),std::max(0.f,top),width,height};
        drawToolTipLabel(ctx,out,box,item->toolTip,style.tooltip);
    }
};

} // namespace lg
