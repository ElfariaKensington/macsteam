// Included by elements.hpp
#pragma once
namespace lg {

inline Rect tabSlot(Rect track, int count, int selected, int i) {
    if (i < 0 || i >= count || selected < 0 || selected >= count || track.w <= 0 || track.h <= 0) return {};
    // In a crowded strip, reserve a third of the track for the address
    // and keep a usable minimum width for every other visible tab.
    float ratio = count <= 3 ? 1.f : count >= 5 ? 2.f : 1.5f;
    float wide = std::min(track.w, std::max(142.f, track.w * ratio / (count - 1 + ratio)));
    if (track.w < 52.f * count)
        wide = track.w / count;
    else
        wide = std::min(wide, track.w - 52.f * (count - 1));
    float narrow = (track.w - wide) / std::max(1, count - 1);
    return {track.x + i * narrow + (i > selected ? wide - narrow : 0), track.y, i == selected ? wide : narrow,
            track.h};
}

// A custom sampler receives the current start, destination and linear time in [0,1].
// Duration zero disables motion. Starting again uses the currently displayed frame.
struct TabTransition {
    float duration = .174f;
    std::function<Rect(Rect, Rect, float)> sample;
    // Optional easing of the default rectangle interpolation. A full sampler takes precedence.
    std::function<float(float)> curve;
    Rect interpolate(Rect from, Rect to, float elapsed) const {
        if (duration <= 0 || elapsed >= duration) return to;
        if (elapsed <= 0) return from;
        float t = elapsed / duration;
        if (sample) return sample(from, to, t);
        t = curve ? curve(t) : t * t * (3 - 2 * t);
        return {lerpf(from.x, to.x, t), lerpf(from.y, to.y, t), lerpf(from.w, to.w, t), lerpf(from.h, to.h, t)};
    }
    void start(Rect from, Rect to) {
        from_ = from;
        to_ = to;
        elapsed_ = 0;
        running_ = duration > 0;
    }
    void tick(float dt) {
        elapsed_ += std::max(0.f, dt);
        if (elapsed_ >= duration) running_ = false;
    }
    bool running() const { return running_; }
    Rect value() const { return running_ ? interpolate(from_, to_, elapsed_) : to_; }

  private:
    Rect from_, to_;
    float elapsed_ = 0;
    bool running_ = false;
};

inline int nextTabIndex(int selected, int count, bool backwards = false) {
    if (count <= 0) return -1;
    if (selected < 0 || selected >= count) return backwards ? count - 1 : 0;
    return backwards ? (selected == 0 ? count - 1 : selected - 1) : (selected + 1) % count;
}

// One drag gesture. The caller owns the order of the tabs and the drop action.
struct TabDrag {
    bool outside = false, preview = false;
    float elapsed = 0;
    // Firm row-locked drag feel: zero vertical wobble inside the track, heavy
    // breakaway/end resistance, wide tear-off threshold, and tighter re-entry hysteresis.
    float detachPadY = 44.f, detachPadX = 48.f;
    float reenterPadY = 10.f, reenterPadX = 12.f;
    float maxRowPullY = 4.f, maxRowPullX = 2.5f;
    float rowBreakaway = 18.f;   // pt of initial slot-hold resistance before full 1:1 tracking
    float rowResistance = 0.30f; // initial gain inside the breakaway zone (0..1)
    float previewWidth = 112.f, previewHeight = 86.f;

    void update(Rect track, Vec2 mouse) {
        if (!outside) {
            bool brokeOut = mouse.y < track.y - detachPadY || mouse.y > track.bottom() + detachPadY ||
                            mouse.x < track.x - detachPadX || mouse.x > track.right() + detachPadX;
            if (brokeOut) outside = preview = true;
        } else {
            bool reentered = mouse.y >= track.y - reenterPadY && mouse.y <= track.bottom() + reenterPadY &&
                             mouse.x >= track.x - reenterPadX && mouse.x <= track.right() + reenterPadX;
            if (reentered) outside = preview = false;
        }
    }
    void tick(float dt) { elapsed = clampf(elapsed + (preview ? dt / .16f : -dt / .19f), 0, 1); }
    float progress() const { return elapsed * elapsed * (3 - 2 * elapsed); }
    // Smooth C1 slot-hold resistance: moves at rowResistance gain near origin, ramping to 1:1.
    float resistedDeltaX(float dx) const {
        if (rowBreakaway <= 0.f || rowResistance >= 1.f) return dx;
        float ax = std::abs(dx);
        float stiff = clampf(rowResistance, 0.f, 1.f);
        float eff = ax - (1.f - stiff) * rowBreakaway * (1.f - std::exp(-ax / rowBreakaway));
        return dx < 0.f ? -eff : eff;
    }
    // Clamps pointer into the tab strip row while attached so horizontal reordering
    // stays stable even while the pointer tugs vertically within the resistance band.
    Vec2 trackPoint(Rect track, Vec2 mouse) const {
        return {clampf(mouse.x, track.x, std::max(track.x, track.right() - 1.f)), track.center().y};
    }
    // Edge-past-midpoint slot targeting with hysteresis to prevent twitchy swaps in the row.
    int targetSlot(const std::vector<Rect> &slots, Rect dragged, int current, float hysteresis = 4.f) const {
        int count = int(slots.size());
        if (current < 0 || current >= count) return current;
        int to = current;
        for (int i = current - 1; i >= 0; --i) {
            if (dragged.x < slots[i].center().x - hysteresis) to = i;
            else break;
        }
        if (to == current) {
            for (int i = current + 1; i < count; ++i) {
                if (dragged.right() > slots[i].center().x + hysteresis) to = i;
                else break;
            }
        }
        return to;
    }
    Rect frame(Rect home, Rect track, Vec2 origin, Vec2 mouse) const {
        float t = progress();
        float width = lerpf(home.w - 5, previewWidth, t), height = lerpf(home.h - 6, previewHeight, t);
        float rawX = home.center().x + resistedDeltaX(mouse.x - origin.x);
        float minX = track.x + home.w * 0.5f;
        float maxX = std::max(minX, track.right() - home.w * 0.5f);
        float rowX = clampf(rawX, minX, maxX);
        float overX = rawX < minX ? rawX - minX : (rawX > maxX ? rawX - maxX : 0.f);
        if (overX != 0.f && maxRowPullX > 0.f) {
            float absX = std::abs(overX);
            float pullX = maxRowPullX * (absX / (absX + 48.f));
            rowX += overX < 0.f ? -pullX : pullX;
        }
        // Locked dead-flat to track center while inside [track.y, track.bottom()];
        // only yields slightly once pulled past the track wall against the tear-off band.
        float overY = mouse.y < track.y ? (mouse.y - track.y)
                    : (mouse.y > track.bottom() ? (mouse.y - track.bottom()) : 0.f);
        float pullY = 0.f;
        if (overY != 0.f && maxRowPullY > 0.f) {
            float absY = std::abs(overY);
            pullY = maxRowPullY * (absY / (absY + 48.f));
            if (overY < 0.f) pullY = -pullY;
        }
        float rowY = track.center().y + pullY;
        return {lerpf(rowX, mouse.x, t) - width / 2, lerpf(rowY, mouse.y, t) - height / 2, width, height};
    }
    void reflow(std::vector<Rect> &slots, Rect track, int selected, int target, float activeWidth, float dt) const {
        int count = int(slots.size());
        if (selected < 0 || selected >= count || target < 0 || target >= count) return;
        float gap = outside ? 0.f : activeWidth;
        float width = (track.w - gap) / std::max(1, count - 1);
        float follow = 1 - std::exp(-18.f * dt);
        for (int i = 0; i < count; ++i) {
            if (i == selected) continue;
            int slot = i - (i > selected);
            float x = track.x + slot * width + (slot >= target ? gap : 0);
            Rect &r = slots[i];
            r.x = lerpf(r.x, x, follow);
            r.w = lerpf(r.w, width, follow);
        }
    }
};
struct AddressSlide {
    static constexpr float duration = .12f;
    float elapsed = 0;
    void tick(float dt, bool editing) { elapsed = clampf(elapsed + (editing ? dt : -dt), 0, duration); }
    float progress() const { return elapsed / duration; }
    float position(float from, float to) const { return lerpf(from, to, progress()); }
};

struct TabControls {
    float close, reload, indicator, page, leading, trailing;
    bool disclosure;
};
inline TabControls tabControls(Rect r, bool showPageDisclosure = false, bool middle = false, bool editor = false,
                               bool hasIndicator = false) {
    // The compact field and the full-width address field have different
    // accessory spacing. Use these centers for both drawing and tracking.
    const bool disclosure = showPageDisclosure && r.w >= 150;
    const bool wide = !disclosure && r.w >= 190;
    float page = r.right() - (showPageDisclosure && middle ? 15.5f : 23.f);
    // Lay out the three accessories from the trailing edge. The full-size
    // indicator needs more breathing room than the disclosure chevron.
    const float pitch = hasIndicator && !editor ? 22.f : 20.5f;
    const float indicator = page - pitch;
    const float reload = disclosure ? indicator - pitch : page - (wide ? 26.f : 15.f);
    float close = r.x + (wide ? 20.5f : editor ? 15.5f : 18.5f);
    return {close, reload, indicator, page, r.x + (wide ? 37.5f : 28.f), reload - (wide ? 9.f : 13.f), disclosure};
}

struct TabLabelLayout {
    std::string label;
    Rect icon;
    float left, right, titleX, closeX;
    bool shared;
};

// Measure before tracking hover so the close affordance never pushes the icon.
inline TabLabelLayout layoutTabLabel(Renderer &renderer, Rect r, const std::string &title, bool current,
                                     bool hasAddress, bool first, bool showPageDisclosure = false,
                                     bool middle = false, bool hasIndicator = false, float progress = 0) {
    auto resting = tabControls(r, showPageDisclosure, middle, false, hasIndicator);
    bool disclosure = resting.disclosure;
    bool wide = !disclosure && r.w >= 190;
    bool page = current && hasAddress;
    auto label = title;
    float cy = r.center().y;
    // Measure a single layout for both idle and hover. Accessories must
    // never push the favicon or title when the pointer enters a tab.
    const bool narrowAddress = page && disclosure && r.w < 180;
    const bool compact = page && !disclosure && r.w < 175;
    float left = r.x + 10;
    float right = r.right() - (page ? (disclosure ? 46.f : 32.f) : 12.f);
    // The compact slot also reserves the trailing reload target at rest.
    if (compact || (page && disclosure && hasIndicator)) right = resting.reload - 9;
    float available = right - left;
    if (available < 16) return {};
    float iconSpace = compact ? 18.f : 22.f;
    bool reserved = showPageDisclosure && !current && r.w >= 96 && r.w < 122;
    float padding = current ? 0 : reserved ? 20 : r.w < 122 ? 0 : (r.w > 155 && !first ? 11 : 14);
    label = fitToolbarLabel(renderer, label, available - iconSpace - padding);
    float textW = renderer.measureTextWidth(label, 13, FontWeight::Regular);
    float total = label.empty() ? 16 : textW + iconSpace;
    float x = clampf(r.center().x - total / 2 - (current ? .5f : 0.f), left, right - total);
    if (!current && !label.empty() && label != title && r.w < 122) x = r.x + 10;
    if (!current && first && r.w < 122) x = r.x + 8.5f;
    if (reserved || (!current && r.w > 135 && label != title)) {
        x = r.x + (first ? 31 : 28);
        right = r.right() - 6;
    }
    if (narrowAddress) {
        left = r.x + 7;
        x = left;
        iconSpace = 21.5f;
    }
    if (reserved && !first && hasAddress) x -= .5f;
    if (reserved && !hasAddress) x += .5f;
    Rect icon{x - (current ? .5f : 0.f), cy - (current ? 8 : 7.5f), 16, 16};
    if (reserved) {
        icon.y = cy - 8;
        if (!first) icon.x += .5f;
    }
    if (narrowAddress) icon.x += .75f;
    if (compact) icon.x = x - 3.5f;
    const float restingX = x + iconSpace - (compact ? 1.5f : reserved && first ? 3.f : 2.5f);
    const float titleX = lerpf(restingX, resting.leading - 2, progress);
    icon.x = lerpf(icon.x, r.x + (wide ? 15.5f : 7.f), progress);
    // A 12 pt close button needs a 2 pt gap before a 16 pt favicon.
    // When the slots intersect, substitute the glyph in the same slot.
    const bool shared = icon.x < resting.close + 8.f;
    const float closeX = shared ? icon.center().x : resting.close;

    return {std::move(label), icon, left, right, titleX, closeX, shared};
}
inline void drawTabTrack(const ElementContext &c, DrawList &out, Rect track) {
    if (track.w <= 0 || track.h <= 0) return;
    const auto fill = c.darkMode
        ? Vec4::hex(c.frostedToolbar ? 0x373739 : c.blackBackdrop ? 0x1a1a1c : 0x373739, .62f)
        : toolbarInk(c, .09f);
    if (out.glassMain.empty()) {
        out.backdropRects.push_back(makeRectCmd(c, track, 18, fill));
        return;
    }
    // An existing glass layer (such as the toolbar's scroll-edge blur) must
    // be composed first. The selected tab then samples the recessed track.
    auto surface = makeGlassCmd(c, track, 18, GlassVariant::Inactive);
    surface.refractionHeight = -1.f; // Ordered tab track, below the active capsule.
    const auto lens = std::find_if(out.glassMain.rbegin(), out.glassMain.rend(), [track](const auto& cmd) {
        if (cmd.refractionHeight != 0.f || cmd.refractionAmount <= 0.f || cmd.shapeCount != 1) return false;
        const auto& box = cmd.shapes[0];
        return box.radius > 0.f && std::abs(box.cx - track.center().x) < box.hx &&
               std::abs(box.cy - track.center().y) < box.hy;
    });
    surface.refractionAmount = 0.f;
    surface.fillColor = fill;
    if (c.darkMode && c.frostedToolbar) {
        surface.faceWhite = .76f;
        surface.faceBlack = .045f;
        surface.maxLuma = .44f;
        surface.rimHighlightAmount = .12f * c.optRim;
    }
    if (lens != out.glassMain.rend()) {
        surface.refractionAmount = 4.5f * c.optRefract;
        // The track refracts the already frosted toolbar layer.
        surface.blurMix = 0.f;
        surface.fillColor = Vec4::hex(c.darkMode ? 0x363638 : 0xe8e8ea, .60f);
        surface.hdrMaxHeadroom = toolbarGlassCeiling(surface, 1.50f);
    }
    surface.transparency = 0.f;
    surface.shadowAlpha = 0.f;
    surface.shadowBlur = 0.f;
    surface.shadowOffsetY = 0.f;
    out.glassMain.push_back(surface);
}
inline void drawTabDivider(const ElementContext &c, DrawList &out, Vec2 center, float opacity = .15f) {
    out.uiMainRects.push_back(makeRectCmd(c, {center.x - .5f, center.y - 8, 1, 16}, .5f, toolbarInk(c, opacity)));
}
// Sample the track for the selection and the composed toolbar for a lifted tab.
inline GlassCmdGPU makeTabGlassCmd(const ElementContext &c, Rect pill, float contact, bool lifted = false) {
    const bool dark = c.darkMode;
    const bool black = dark && c.blackBackdrop;
    auto tab = makeGlassCmd(c, pill, 15, GlassVariant::ControlPill);
    tab.tabContact = contact;
    tab.refractionAmount = (dark ? 6.f : 10.f) * c.optRefract;
    tab.refractionHeight = (dark ? 5.f : 7.5f) * c.optBevel;
    tab.blurMix = clampf((dark ? .58f : .46f) * c.optBlur, .05f, 1.f);
    tab.bleedAmount = dark ? .08f : .18f;
    tab.rimHighlightAmount = (dark ? .26f : .22f) * c.optRim;
    tab.faceWhite = dark ? .89f : 1.070f;
    tab.faceBlack = dark ? .055f : .08f;
    tab.fillColor = Vec4::hex(black ? 0x1f1f1f : dark ? 0x3a3a3d : 0xffffff, dark ? .80f : .54f);
    // A neutral veil over a saturated backdrop otherwise turns the field gray.
    if (dark && !black) tab.fillColor.w -= .40f * clampf(c.backdropChroma * 3, 0, 1);
    if (c.frostedToolbar && dark && !lifted) {
        // Lift the selection cleanly over the #2B2B2B track to match reference #434446.
        tab.fillColor = Vec4::hex(0x515254, .72f);
        tab.faceWhite = .86f;
        tab.faceBlack = .045f;
        tab.maxLuma = .56f;
        tab.tabContact *= .035f;
        tab.rimHighlightAmount = .24f * c.optRim;
        tab.bleedAmount = 0.f;
    }
    tab.shadowAlpha = (dark ? .08f : .011f) * c.optShadow;
    tab.shadowOffsetY = 3;
    tab.shadowBlur = 6;
    if (lifted) {
        tab.shadowAlpha *= 3;
        tab.shadowBlur = 7;
        tab.blurMix = .84f;
    }
    const bool hasGlobalResting = c.custom && (c.custom->globalGlass.hdrRestingExposure ||
                                               c.custom->globalGlass.hdrRestingRimStrength);
    if (c.windowActive && c.displayHeadroom > 1.02f && c.hdrRestingExposure <= 1.0f && !hasGlobalResting) {
        tab.hdrRestingSheenOpacity = dark ? .01f : .025f;
    }
    if (c.custom) applyGlassOverride(tab, c.custom->globalGlass);
    return tab;
}

inline void drawTabSurface(const ElementContext &c, DrawList &out, Rect pill, bool hovered = false,
                           bool editing = false, bool compactHover = false, bool blank = false,
                           const GlassStyleOverride &style = {}, bool pressed = false,
                           bool overlay = false, Vec4 clip = {}, const GlassShineAnchor* shine = nullptr) {
    bool dark = c.darkMode;
    const bool black = dark && c.blackBackdrop;
    auto fill = dark ? Vec4::hex(black ? 0x141414 : 0x424245) : Vec4::hex(blank ? 0xEBEBEB : 0xEFEFEF);
    if (c.frostedToolbar && dark) fill = Vec4::hex(0xffffff, .13f);

    if (c.windowActive) {
        auto glass = makeTabGlassCmd(c, pill, compactHover ? .14f : 1.f);
        if (editing) {
            glass.hdrRestingExposure = 1.f;
            glass.hdrRestingRimStrength = 0.f;
            glass.hdrRestingSheenOpacity = 0.f;
        }
        if (!c.custom || c.custom->globalGlass.effectIsInteractive.value_or(true)) {
            glass.hoverAmount = hovered && !editing ? 1.f : 0.f;
            glass.pressAmount = pressed ? 1.f : 0.f;
            if (pressed && shine) shine->apply(glass, pill);
        }
        glass.clipRect = clip;
        applyGlassOverride(glass, style);
        (overlay ? out.glassOverlay : out.glassMain).push_back(glass);
    } else
        (overlay ? out.uiOverlayRects : out.uiMainRects).push_back(
            makeRectCmd(c, pill, 15, fill, black && !c.frostedToolbar ? Vec4::hex(0, .7f) : toolbarInk(c, .15f), .5f, {}, 0, 0, clip, 9));
    // The selected surface darkens by six levels at the center on hover.
    // Leave the outer rim exposed as the tab actions appear.
    float hover = hovered ? 1.f : 0.f;
    if (hover > 0 && c.windowActive && !compactHover) {
        for (int j = 1; j <= 4; ++j) {
            float inset = .9f * j;
            (overlay ? out.uiOverlayRects : out.uiMainRects).push_back(
                makeRectCmd(c, pill.inset(inset), 15 - inset, toolbarInk(c, hover * (editing ? .01f : .006f)), {}, 0, {}, 0, 0, clip));
        }
    }
}
inline void drawFocusRing(const ElementContext &c, DrawList &out, Rect pill, float amount = 1) {
    if (amount > .001f) {
        float f = clampf(amount, 0, 1);
        // Draw the focus ring as one continuous band. A pair of
        // overlapping strokes produces a light seam on Retina displays.
        Rect ring = pill.inset(-2.5f * (1 - f));
        Vec4 ink = Vec4::hex(0x217eea, .59f);
        if (c.custom && c.custom->theme.accentColor) ink = *c.custom->theme.accentColor;
        ink.w *= f;
        out.uiMainRects.push_back(makeRectCmd(c, ring, ring.h * .5f, ink, {}, 0, {}, 0, 0, {}, 11));
    }
}
inline void drawTabClose(const ElementContext &c, DrawList &out, Vec2 center, bool pressed = false, bool hovered = false) {
    float alpha = c.windowActive ? (hovered || pressed ? 1.f : .86f) : .26f;
    putTextCmd(c, out, "sf:xmark.circle.fill", center.x, center.y, 12, FontWeight::Regular,
               toolbarInk(c, alpha), 1, 1, {}, pressed ? .88f : 1);
}
inline void drawTabReload(const ElementContext &c, DrawList &out, Vec2 center, float opacity = .56f) {
    putTextCmd(c, out, "sf:arrow.clockwise", center.x, center.y, 12, FontWeight::Regular, toolbarInk(c, opacity),
               1);
}
inline void drawMoreOptions(const ElementContext &c, DrawList &out, Vec2 center, float opacity = .51f) {
    float x = std::round(center.x) - 6.f;
    for (int j = 0; j < 3; ++j)
        out.uiMainRects.push_back(
            makeRectCmd(c, {x, center.y - 4.3f + j * 3.75f, 12.f - 2 * j, 1.2f}, .6f, toolbarInk(c, opacity)));
}
inline void drawAddressText(const ElementContext &c, DrawList &out, Renderer &renderer, Rect r, TextEditState &edit,
                            const std::string &prompt, std::optional<Vec4> selectionColor = {}) {
    float start = r.x, end = r.right(), cy = r.center().y, titleX = start - 2;
    bool dark = c.darkMode;
    Vec4 clip{start, cy - 8, std::max(1.f, end - start), 16};
    Vec4 selection = selectionColor.value_or(c.darkMode ? Vec4::hex(0x345b94) : Vec4::hex(0xb4d7ff));
    auto theme = makeThemeColors(dark);
    theme.accentBlue = toolbarInk(c, .92f);
    Rect textRow = r;
    textRow.y -= .5f;
    drawEditableTextContent(c, out, renderer, theme, textRow, edit, prompt, c.windowActive, titleX, 13,
                            FontWeight::Regular, toolbarInk(c, 1), toolbarInk(c, .52f), clip, 1, false, &selection);
}
inline void drawTabLabel(const ElementContext &c, DrawList &out, const std::string &label, float titleX, float cy,
                         float left, float right, bool current = false) {
    bool dark = c.darkMode;
    if (!label.empty()) {
        float opacity = dark ? .90f : (current ? .715f : .79f);
        if (!c.windowActive) opacity = current ? (dark && c.blackBackdrop ? .90f : .70f) : 1.f;
        putTextCmd(c, out, label, titleX, cy - .5f, 13, FontWeight::Regular, toolbarInk(c, opacity), 0, 1,
                   {left, cy - 12, right - left, 24});
    }
}

inline void drawLiftedTab(const ElementContext &c, DrawList &layer, Rect card, float t = 0) {
    if (t == 0) {
        auto glass = makeTabGlassCmd(c, card, 1, true);
        glass.hdrHoverShine = 0.f;
        glass.hdrPressShine = 0.f;
        glass.hoverAmount = 0.f;
        glass.pressAmount = 0.f;
        layer.glassOverlay.push_back(glass);
    } else {
        layer.uiOverlayRects.push_back(makeRectCmd(c, card, lerpf(15, 2, t),
                                                   Vec4::hex(c.darkMode ? 0x262628 : 0xffffff, .88f + .12f * t),
                                                   toolbarInk(c, .14f), .5f, Vec4::hex(0, .17f * t), 4, 2));
    }
}

} // namespace lg
