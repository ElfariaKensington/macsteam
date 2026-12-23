// Included by elements.hpp
#pragma once
namespace lg {

using ControlPainter = std::function<void(const ElementContext&, DrawList&, Rect, ControlState)>;

// The material and its content are independent. Identity skips the surface
// while retaining the same bounds, input state and content.
struct GlassEffect {
    GlassStyleOverride style;
    bool identity = false;
    bool overlay = false;
    Vec4 clip{};
    float radius = -1;
    ControlPainter content;

    void draw(const ElementContext& ctx, DrawList& out, Rect r, ControlState state = {}) const {
        if (r.w <= 0 || r.h <= 0) return;
        if (!identity) {
            auto cmd = material(ctx, r, state);
            (overlay ? out.glassOverlay : out.glassMain).push_back(cmd);
        }
        if (content) content(ctx, out, r, state);
    }

    // One material per union. Beyond the shader limit, start a new union
    // so that no content disappears. Separate unions cannot bridge.
    void drawGroup(const ElementContext& ctx, DrawList& out, const std::vector<Rect>& frames,
                   float spacing, ControlState state = {}) const {
        auto& layer = overlay ? out.glassOverlay : out.glassMain;
        if (!identity) {
            unsigned count = 0;
            for (auto r : frames) {
                if (r.w <= 0 || r.h <= 0) continue;
                auto cmd = material(ctx, r, state);
                if (count == 0) {
                    cmd.mergeSmoothness = std::max(0.f, style.mergeSmoothness.value_or(spacing));
                    layer.push_back(cmd);
                } else {
                    auto& group = layer.back();
                    group.shapes[group.shapeCount++] = cmd.shapes[0];
                }
                count = (count + 1) % kMaxShapesPerGroup;
            }
        }
        if (content) for (auto r : frames)
            if (r.w > 0 && r.h > 0) content(ctx, out, r, state);
    }

  private:
    GlassCmdGPU material(const ElementContext& ctx, Rect r, ControlState state) const {
        const auto fallback = ctx.custom ? ctx.custom->globalGlass.variant : std::optional<GlassVariant>{};
        auto variant = style.variant.value_or(fallback.value_or(GlassVariant::Regular));
        bool active = state.enabled && ctx.windowActive;
        auto cmd = makeGlassCmd(ctx, r, resolveCornerRadius(radius, r.h), variant, {}, clip,
                                active && state.hovered, active && state.pressed, active && state.focused);
        applyGlassOverride(cmd, style, variant == GlassVariant::LensKnob && ctx.windowActive);
        if (active && style.effectIsInteractive == true) {
            cmd.hoverAmount = state.hovered;
            cmd.pressAmount = state.pressed;
        }
        return cmd;
    }
};

// Reusable interactive Liquid Glass touch-down & drag physics for buttons and pills.
// Tracks capture, press bounce, rubber-band drag travel, and gelatinous stretch.
struct GlassInteractionState {
    bool captured = false;
    bool hovered = false;
    bool pressed = false;
    bool ticked = false;
    bool reducedMotion = false;
    Vec2 pressOrigin{};
    Vec2 pointer{};
    std::optional<Vec2> shinePoint;
    Spring1D hoverSpring{0.0f, 0.20f, 0.86f};
    Spring1D pressSpring{0.0f, 0.14f, 0.66f};
    Spring1D scaleSpring{1.0f, 0.22f, 0.62f};
    Spring2D offsetSpring{{0.0f, 0.0f}, 0.22f, 0.68f};
    Spring2D stretchSpring{{1.0f, 1.0f}, 0.22f, 0.68f};

    void reset() {
        captured = hovered = pressed = false;
        pressOrigin = pointer = {};
        shinePoint.reset();
    }
    void onPointerDown(Vec2 pt) {
        captured = hovered = pressed = true;
        pressOrigin = pointer = pt;
        shinePoint = pt;
    }
    void onPointerMove(Vec2 pt, bool inside, Rect bounds = {}) {
        if (inside) {
            shinePoint = pt;
        } else if (hovered && bounds.w > 0 && bounds.h > 0 && bounds.contains(pointer)) {
            // Intersect only the first outgoing segment. Clamping each subsequent
            // sample would slide the reflection along the edge during drag-out.
            shinePoint = GlassShineAnchor::exitPoint(pointer, pt, bounds);
        }
        pointer = pt;
        hovered = inside;
        pressed = captured && inside;
    }
    bool onPointerUp(Vec2 pt, bool inside, Rect bounds = {}) {
        onPointerMove(pt, inside, bounds);
        bool commit = captured && inside;
        captured = pressed = false;
        return commit;
    }
    void applyShinePoint(GlassCmdGPU& cmd) const {
        if (!shinePoint) return;
        cmd.pointerX = shinePoint->x;
        cmd.pointerY = shinePoint->y;
    }
    // Capture owns the elastic motion. Leaving the hit area only disarms the action.
    static float resisted(float travel, float limit) {
        float ratio = travel / limit;
        return travel / std::sqrt(1.0f + ratio * ratio);
    }
    Vec2 targetOffset() const {
        if (!captured) return {0.0f, 0.0f};
        Vec2 d = pointer - pressOrigin;
        return {resisted(d.x * 0.14f, 4.5f), resisted(d.y * 0.14f, 3.5f)};
    }
    Vec2 targetStretch() const {
        if (!captured) return {1.0f, 1.0f};
        Vec2 d = pointer - pressOrigin;
        float ax = resisted(std::abs(d.x) * 0.0022f, 0.06f);
        float ay = resisted(std::abs(d.y) * 0.0022f, 0.06f);
        return {clampf(1.0f + ax - ay * 0.5f, 0.94f, 1.07f),
                clampf(1.0f + ay - ax * 0.5f, 0.94f, 1.07f)};
    }
    void step(float dt, bool enabled, bool reduceMotion = false,
              float pressScale = 0.955f, float hoverScale = 1.015f) {
        ticked = true;
        reducedMotion = reduceMotion;
        bool effHover = enabled && hovered;
        bool effPress = enabled && captured;
        hoverSpring.target = effHover ? 1.0f : 0.0f;
        pressSpring.target = effPress ? 1.0f : 0.0f;
        if (reduceMotion) {
            hoverSpring.snap(hoverSpring.target);
            pressSpring.snap(pressSpring.target);
            scaleSpring.snap(1.0f);
            offsetSpring.snap({0.0f, 0.0f});
            stretchSpring.snap({1.0f, 1.0f});
            return;
        }
        scaleSpring.target = effPress ? pressScale : (effHover ? hoverScale : 1.0f);
        offsetSpring.setTarget(enabled ? targetOffset() : Vec2{0.0f, 0.0f});
        stretchSpring.setTarget(enabled ? targetStretch() : Vec2{1.0f, 1.0f});
        if (dt > 0.0f) {
            hoverSpring.step(dt);
            pressSpring.step(dt);
            scaleSpring.step(dt);
            offsetSpring.step(dt);
            stretchSpring.step(dt);
        }
    }
    float effectiveHover(bool active) const {
        if (!active) return 0.0f;
        return ticked ? clampf(hoverSpring.value, 0.0f, 1.0f) : (hovered ? 1.0f : 0.0f);
    }
    float effectivePress(bool active) const {
        if (!active) return 0.0f;
        return ticked ? clampf(pressSpring.value, 0.0f, 1.0f) : (captured ? 1.0f : 0.0f);
    }
    float effectiveScale(bool active, bool motion) const {
        if (!active || !motion) return 1.0f;
        return ticked ? clampf(scaleSpring.value, 0.85f, 1.15f) : (captured ? 0.965f : 1.0f);
    }
    Vec2 effectiveOffset(bool active, bool motion) const {
        if (!active || !motion) return {0.0f, 0.0f};
        return ticked ? offsetSpring.value() : targetOffset();
    }
    Vec2 effectiveStretch(bool active, bool motion) const {
        if (!active || !motion) return {1.0f, 1.0f};
        return ticked ? stretchSpring.value() : targetStretch();
    }
    bool moving(bool enabled = true, bool nativeCapsule = false,
                float pressScale = 0.955f, float hoverScale = 1.015f) const {
        if (reducedMotion) return false;
        auto diff = [](float val, float vel, float target) {
            return std::abs(val - target) > 0.002f || std::abs(vel) > 0.02f;
        };
        const Vec2 offT = enabled ? targetOffset() : Vec2{0.0f, 0.0f};
        const Vec2 strT = enabled ? targetStretch() : Vec2{1.0f, 1.0f};
        if (diff(offsetSpring.x.value, offsetSpring.x.velocity, offT.x) ||
            diff(offsetSpring.y.value, offsetSpring.y.velocity, offT.y) ||
            diff(stretchSpring.x.value, stretchSpring.x.velocity, strT.x) ||
            diff(stretchSpring.y.value, stretchSpring.y.velocity, strT.y)) {
            return true;
        }
        if (nativeCapsule) return false;
        const bool effHover = enabled && hovered;
        const bool effPress = enabled && captured;
        const float hovT = effHover ? 1.0f : 0.0f;
        const float prsT = effPress ? 1.0f : 0.0f;
        const float sclT = effPress ? pressScale : (effHover ? hoverScale : 1.0f);
        return diff(hoverSpring.value, hoverSpring.velocity, hovT) ||
               diff(pressSpring.value, pressSpring.velocity, prsT) ||
               diff(scaleSpring.value, scaleSpring.velocity, sclT);
    }
};

class GlassButton {
    ControlState state_{};
    bool captured_ = false;
    bool mixed_ = false, repeated_ = false;
    float untilRepeat_ = 0;
    GlassInteractionState interaction_{};
    void cancel() {
        captured_ = state_.hovered = state_.pressed = false;
        interaction_.reset();
    }
  public:
    enum class Behavior { Momentary, Toggle, Radio };
    enum class Value { Off, On, Mixed };
    enum class ImagePosition { Leading, Trailing, Above, Below, Only, Hidden, Overlap };
    struct KeyEquivalent {
        char key = 0;
        bool cmd = false, shift = false, alt = false, ctrl = false;
        uint32_t keyCode = 0;
        bool matches(const InputEvent& e) const {
            if (e.type != InputEvent::KeyDown || cmd != e.cmd || shift != e.shift ||
                alt != e.alt || ctrl != e.ctrl) return false;
            if (keyCode) return keyCode == e.keyCode;
            return key && std::tolower(static_cast<unsigned char>(key)) ==
                          std::tolower(static_cast<unsigned char>(e.ch));
        }
    };
    Behavior behavior = Behavior::Momentary;
    bool allowsMixedState = false;
    std::function<void(Value)> onChange;
    KeyEquivalent keyEquivalent;
    bool continuous = false;
    float repeatDelay = .45f, repeatInterval = .08f;
    bool bordered = true, borderOnlyOnHover = false, transparent = false;
    bool overlay = false; // Draw into overlay glass/rects and tier-2 text when hosted in sheets/popovers.
    bool interactiveMotion = true; // Touch-down bounce + elastic drag pull/stretch.
    bool nativeGlassCapsule = false; // Authentic macOS 27 .glass capsule (steady hover, crisp rim/shadow, press darken).
    bool emphasized = false; // Accent-tinted primary .glass capsule when nativeGlassCapsule is true.
    std::optional<Vec4> backgroundColor, borderColor;
    float borderWidth = 1;
    ImagePosition imagePosition = ImagePosition::Leading;
    float imageSize = 0, imageGap = 6; // Zero size inherits the title font size.
    std::optional<std::string> alternateTitle, alternateImage, mixedTitle, mixedImage;
    GlassButtonConfig config;
    Rect frame{};
    ControlPainter drawBackground, drawLabel, drawOverlay;
    std::function<bool(Rect, Vec2)> hitTest;
    std::function<void(GlassButtonConfig&, ControlState)> resolveStyle;

    GlassButton() = default;
    explicit GlassButton(GlassButtonConfig settings) : config(std::move(settings)) {}
    Rect bounds() const {
        Rect r = frame;
        if (r.h <= 0) r.h = config.height;
        return r;
    }
    ControlState state() const { return state_; }
    Value value() const {
        return mixed_ && allowsMixedState ? Value::Mixed : state_.selected ? Value::On : Value::Off;
    }
    void setValue(Value v) {
        mixed_ = allowsMixedState && v == Value::Mixed;
        state_.selected = v == Value::On;
    }
    void setSelected(bool value) { setValue(value ? Value::On : Value::Off); }
    void setNextState() {
        setValue(value() == Value::On ? Value::Off :
                 value() == Value::Off && allowsMixedState ? Value::Mixed : Value::On);
    }
    void setEnabled(bool value) {
        if (!value) blur();
        state_.enabled = value;
    }
    void focus() { state_.focused = state_.enabled; }
    void blur() { state_.focused = false; cancel(); }
    bool performClick() {
        if (!state_.enabled || (!config.onClick && behavior == Behavior::Momentary)) return false;
        auto previous = value();
        if (behavior == Behavior::Toggle) setNextState();
        if (behavior == Behavior::Radio) setSelected(true);
        auto changed = onChange;
        auto action = config.onClick;
        if (previous != value() && changed) changed(value());
        if (action) action();
        return true;
    }
    bool performKeyEquivalent(const InputEvent& e) {
        return !captured_ && keyEquivalent.matches(e) && performClick();
    }
    // Coalesce missed repeats into one per tick. The callback may remove this button.
    bool moving() const {
        if (continuous && state_.pressed) return true;
        if (!interactiveMotion) return false;
        return interaction_.moving(state_.enabled, nativeGlassCapsule);
    }
    void tick(float seconds, bool reducedMotion = false) {
        interaction_.hovered = state_.hovered;
        interaction_.pressed = state_.pressed;
        interaction_.captured = captured_;
        interaction_.step(seconds, state_.enabled, reducedMotion);
        if (!continuous || !state_.pressed || seconds <= 0 || repeatInterval <= 0) return;
        untilRepeat_ -= seconds;
        if (untilRepeat_ > 0) return;
        untilRepeat_ = repeatInterval - std::fmod(-untilRepeat_, repeatInterval);
        repeated_ = true;
        performClick();
    }
    bool input(const InputEvent& e) {
        if (!state_.enabled) return false;
        auto inside = [&] {
            auto r = bounds();
            Vec2 p{e.x, e.y};
            return r.w > 0 && r.h > 0 && (hitTest ? hitTest(r, p) : r.contains(p));
        };
        switch (e.type) {
        case InputEvent::FocusLost: blur(); return false;
        case InputEvent::Cancel: cancel(); return false;
        case InputEvent::PointerLeave:
            state_.hovered = state_.pressed = false;
            interaction_.onPointerMove({e.x, e.y}, false, hitTest ? Rect{} : bounds());
            return captured_;
        case InputEvent::MouseMove: {
            bool in = inside();
            state_.hovered = in;
            state_.pressed = captured_ && in;
            interaction_.onPointerMove({e.x, e.y}, in, hitTest ? Rect{} : bounds());
            return captured_;
        }
        case InputEvent::MouseDown:
            if (!inside()) { blur(); return false; }
            focus();
            repeated_ = false;
            untilRepeat_ = std::max(0.f, repeatDelay);
            captured_ = state_.hovered = state_.pressed = true;
            interaction_.onPointerDown({e.x, e.y});
            return true;
        case InputEvent::MouseUp: {
            if (!captured_) return false;
            bool in = inside();
            captured_ = state_.pressed = false;
            state_.hovered = in;
            interaction_.onPointerUp({e.x, e.y}, in, hitTest ? Rect{} : bounds());
            if (state_.hovered && !repeated_) performClick();
            return true;
        }
        case InputEvent::KeyDown:
            if (e.keyCode == KeyCode::Escape && captured_) { cancel(); return true; }
            if (performKeyEquivalent(e)) return true;
            return state_.focused && !captured_ && !e.cmd && !e.ctrl && !e.alt &&
                   (e.ch == ' ' || e.keyCode == KeyCode::Return || e.keyCode == KeyCode::KeypadEnter) &&
                   performClick();
        default: return false;
        }
    }

    void draw(const ElementContext& ctx, DrawList& out, Vec4 clip = {}) const {
        auto r = bounds();
        if (transparent || r.w <= 0 || r.h <= 0) return;
        auto state = state_;
        if (!ctx.windowActive) state.focused = state.pressed = false;
        state.focused &= ctx.showButtonFocusRings;
        bool active = state.enabled && ctx.windowActive;
        const bool motion = interactiveMotion;
        Vec2 offset = interaction_.effectiveOffset(active, motion);
        float scale = nativeGlassCapsule
            ? ((active && captured_) ? 0.985f : 1.0f)
            : interaction_.effectiveScale(active, motion);
        Vec2 stretch = interaction_.effectiveStretch(active, motion);
        Rect visualR{r.x + offset.x, r.y + offset.y, r.w, r.h};
        auto cfg = config;
        if (value() == Value::Mixed) {
            if (mixedTitle) cfg.label = *mixedTitle;
            if (mixedImage) cfg.icon = *mixedImage;
        } else if (state.selected || (behavior == Behavior::Momentary && state.pressed)) {
            if (alternateTitle) cfg.label = *alternateTitle;
            if (alternateImage) cfg.icon = *alternateImage;
        }
        if (resolveStyle) resolveStyle(cfg, state);
        auto theme = themeFor(ctx);
        auto& rectLayer = overlay ? out.uiOverlayRects : out.uiMainRects;
        int tier = overlay ? 2 : 1;
        if (drawBackground) drawBackground(ctx, out, visualR, state);
        else if (bordered && (!borderOnlyOnHover || state.hovered)) {
            if (!backgroundColor) {
                GlassEffect effect;
                effect.style = cfg.glass;
                effect.overlay = overlay;
                effect.clip = clip;
                effect.radius = cfg.cornerRadius;
                if (nativeGlassCapsule) {
                    const bool dark = ctx.darkMode;
                    const bool pressed = active && state.pressed;
                    if (!effect.style.variant)
                        effect.style.variant = emphasized ? GlassVariant::Tinted : GlassVariant::ControlPill;
                    if (emphasized) {
                        Vec4 accent = pressed ? theme.accentBlueClicked : theme.accentBlue;
                        accent.w = state.enabled ? (dark ? 0.88f : 0.90f) : 0.44f;
                        if (!effect.style.tintColor) effect.style.tintColor = accent;
                        if (!effect.style.fillColor) effect.style.fillColor = accent;
                    } else {
                        if (!effect.style.fillColor) {
                            effect.style.fillColor = dark
                                ? Vec4::rgba(0.24f, 0.24f, 0.28f, state.enabled ? (pressed ? 0.56f : 0.42f) : 0.22f)
                                : Vec4::rgba(1.00f, 1.00f, 1.00f, state.enabled ? (pressed ? 0.36f : 0.62f) : 0.34f);
                        }
                        if (pressed) {
                            if (effect.style.tintColor && effect.style.tintColor->w > 0.001f) {
                                effect.style.tintColor->w = std::min(1.0f, effect.style.tintColor->w * 1.65f);
                            } else {
                                effect.style.tintColor = dark ? Vec4::rgba(1.0f, 1.0f, 1.0f, 0.11f)
                                                              : Vec4::rgba(0.0f, 0.0f, 0.0f, 0.095f);
                            }
                        } else if (!state.enabled && effect.style.tintColor) {
                            effect.style.tintColor->w *= 0.45f;
                        }
                    }
                    if (!effect.style.rimHighlightAmount)
                        effect.style.rimHighlightAmount = state.enabled ? (dark ? 0.48f : 0.56f) : (dark ? 0.22f : 0.26f);
                    if (!effect.style.bleedAmount)
                        effect.style.bleedAmount = state.enabled ? (dark ? 0.42f : 0.16f) : (dark ? 0.20f : 0.09f);
                    if (!effect.style.shadowOffsetY) effect.style.shadowOffsetY = dark ? 1.5f : 1.0f;
                    if (!effect.style.shadowBlur) effect.style.shadowBlur = dark ? 5.0f : 4.0f;
                    if (!effect.style.shadowAlpha) {
                        effect.style.shadowAlpha = state.enabled
                            ? (pressed ? (dark ? 0.08f : 0.02f) : (dark ? 0.12f : 0.04f))
                            : (dark ? 0.04f : 0.015f);
                    }
                } else {
                    if (!effect.style.variant) effect.style.variant = GlassVariant::ControlPill;
                }
                auto& glassLayer = overlay ? out.glassOverlay : out.glassMain;
                size_t before = glassLayer.size();
                effect.draw(ctx, out, visualR, state);
                if (glassLayer.size() > before) {
                    auto& cmd = glassLayer.back();
                    interaction_.applyShinePoint(cmd);
                    if (!nativeGlassCapsule) {
                        cmd.hoverAmount = interaction_.effectiveHover(active);
                        cmd.pressAmount = interaction_.effectivePress(active);
                    } else if (active && captured_) {
                        cmd.pressAmount = 1.f;
                    }
                    if (cmd.shapeCount > 0) {
                        cmd.shapes[0].scale = scale;
                        cmd.shapes[0].stretchX = stretch.x;
                        cmd.shapes[0].stretchY = stretch.y;
                    }
                }
            }
            if (backgroundColor || borderColor) {
                float radius = resolveCornerRadius(cfg.glass.cornerRadius.value_or(cfg.cornerRadius), visualR.h);
                rectLayer.push_back(makeRectCmd(ctx, visualR, radius, backgroundColor.value_or(Vec4{}),
                    borderColor.value_or(Vec4{}), borderColor ? std::max(0.f, borderWidth) : 0, {}, 0, 0, clip));
            }
        }
        if (drawLabel) drawLabel(ctx, out, visualR, state);
        else {
            Vec4 defaultInk = (nativeGlassCapsule && emphasized) ? Vec4::hex(0xffffff) : theme.textPrimary;
            Vec4 color = cfg.labelColor.value_or(defaultInk);
            if (!state.enabled || !ctx.windowActive) color.w *= .42f;
            else if (nativeGlassCapsule && state.pressed) color.w *= .78f;
            Vec4 textClip{visualR.x, visualR.y, visualR.w, visualR.h};
            if (clip.z > 0.f && clip.w > 0.f) {
                float cx0 = std::max(textClip.x, clip.x);
                float cy0 = std::max(textClip.y, clip.y);
                float cx1 = std::min(textClip.x + textClip.z, clip.x + clip.z);
                float cy1 = std::min(textClip.y + textClip.w, clip.y + clip.w);
                textClip = {cx0, cy0, std::max(0.f, cx1 - cx0), std::max(0.f, cy1 - cy0)};
            }
            using P = ImagePosition;
            bool image = !cfg.icon.empty() && imagePosition != P::Hidden;
            bool title = !cfg.label.empty() && imagePosition != P::Only;
            float size = imageSize > 0 ? imageSize : cfg.fontSize;
            Vec2 icon = visualR.center(), text = icon;
            int align = 1;
            if (image && title) {
                if (imagePosition == P::Leading || imagePosition == P::Trailing) {
                    bool leading = imagePosition == P::Leading;
                    float edge = leading ? visualR.x + cfg.padX : visualR.right() - cfg.padX;
                    icon.x = edge + (leading ? size : -size) / 2;
                    text.x = edge + (leading ? 1 : -1) * (size + imageGap);
                    align = leading ? 0 : 2;
                } else if (imagePosition == P::Above || imagePosition == P::Below) {
                    float side = imagePosition == P::Above ? 1 : -1;
                    icon.y -= side * (cfg.fontSize + imageGap) / 2;
                    text.y += side * (size + imageGap) / 2;
                }
            }
            if (image) putTextCmd(ctx, out, cfg.icon, icon.x, icon.y, size, cfg.fontWeight, color, 1, tier, textClip, scale);
            if (title) putTextCmd(ctx, out, cfg.label, text.x, text.y, cfg.fontSize, cfg.fontWeight, color, align, tier, textClip, scale);
        }
        if (drawOverlay) drawOverlay(ctx, out, visualR, state);
        else if (state.focused) {
            float radius = resolveCornerRadius(cfg.glass.cornerRadius.value_or(cfg.cornerRadius), visualR.h);
            rectLayer.push_back(makeRectCmd(ctx, visualR.inset(-2), radius + 2, {}, theme.accentBlue, 2, {}, 0, 0, clip));
        }
    }
};

// Shared helper to paint the identical luminous macOS 27 .glass capsule surface
// (used by Settings capsule PopUpButtons so buttons and popups share one optical material).
inline void drawNativeGlassCapsuleBezel(const ElementContext& ctx, DrawList& out, Rect r,
                                        ControlState state, bool overlay = true, Vec4 clip = {}) {
    if (r.w <= 0 || r.h <= 0) return;
    const bool dark = ctx.darkMode;
    const bool active = state.enabled && ctx.windowActive;
    const bool pressed = active && state.pressed;
    GlassEffect effect;
    effect.overlay = overlay;
    effect.clip = clip;
    effect.radius = -1.0f;
    effect.style.variant = GlassVariant::ControlPill;
    effect.style.fillColor = dark
        ? Vec4::rgba(0.24f, 0.24f, 0.28f, state.enabled ? (pressed ? 0.56f : 0.42f) : 0.22f)
        : Vec4::rgba(1.00f, 1.00f, 1.00f, state.enabled ? (pressed ? 0.36f : 0.62f) : 0.34f);
    if (pressed) {
        effect.style.tintColor = dark ? Vec4::rgba(1.0f, 1.0f, 1.0f, 0.11f)
                                      : Vec4::rgba(0.0f, 0.0f, 0.0f, 0.095f);
    }
    effect.style.rimHighlightAmount = state.enabled ? (dark ? 0.48f : 0.56f) : (dark ? 0.22f : 0.26f);
    effect.style.bleedAmount = state.enabled ? (dark ? 0.42f : 0.16f) : (dark ? 0.20f : 0.09f);
    effect.style.shadowOffsetY = dark ? 1.5f : 1.0f;
    effect.style.shadowBlur = dark ? 5.0f : 4.0f;
    effect.style.shadowAlpha = state.enabled
        ? (pressed ? (dark ? 0.08f : 0.02f) : (dark ? 0.12f : 0.04f))
        : (dark ? 0.04f : 0.015f);

    effect.draw(ctx, out, r, state);
}

// Content-area push button: compact rounded rectangle, steady on hover,
// smooth darken & label dim while pressed inside bounds, with pointer-capture drag disarm.
class PushButton {
    ControlState state_;
    bool captured_ = false;
  public:
    Rect frame{};
    std::string label;
    PushButtonConfig config;
    bool overlay = false;
    bool emphasized = false; // Accent blue primary action button when true
    std::function<void()> onClick;

    Rect bounds() const {
        Rect r = frame;
        if (r.h <= 0) r.h = config.height;
        return r;
    }
    ControlState state() const { return state_; }
    void setEnabled(bool enabled) {
        state_.enabled = enabled;
        if (!enabled) { captured_ = state_.hovered = state_.pressed = state_.focused = false; }
    }
    void blur() { captured_ = state_.hovered = state_.pressed = state_.focused = false; }

    bool input(const InputEvent& e) {
        if (!state_.enabled) return false;
        auto inside = [&] { auto r = bounds(); return r.w > 0 && r.h > 0 && r.contains({e.x, e.y}); };
        switch (e.type) {
        case InputEvent::FocusLost:
        case InputEvent::Cancel:
            blur();
            return false;
        case InputEvent::PointerLeave:
            state_.hovered = state_.pressed = false;
            return captured_;
        case InputEvent::MouseMove: {
            bool in = inside();
            state_.hovered = in;
            state_.pressed = captured_ && in;
            return captured_;
        }
        case InputEvent::MouseDown:
            if (!inside()) { state_.focused = false; return false; }
            captured_ = state_.hovered = state_.pressed = state_.focused = true;
            return true;
        case InputEvent::MouseUp: {
            if (!captured_) return false;
            bool in = inside();
            captured_ = state_.pressed = false;
            state_.hovered = in;
            if (in && onClick) onClick();
            return true;
        }
        case InputEvent::KeyDown:
            if (e.keyCode == KeyCode::Escape && captured_) { captured_ = state_.pressed = false; return true; }
            if (state_.focused && !captured_ && !e.cmd && !e.ctrl && !e.alt &&
                (e.ch == ' ' || e.keyCode == KeyCode::Return || e.keyCode == KeyCode::KeypadEnter)) {
                if (onClick) onClick();
                return true;
            }
            return false;
        default: return false;
        }
    }

    void draw(const ElementContext& ctx, DrawList& out, Vec4 clip = {}) const {
        Rect r = bounds();
        if (r.w <= 0 || r.h <= 0) return;
        auto s = state_;
        if (!ctx.windowActive) s.focused = s.pressed = false;
        auto tc = themeFor(ctx);
        Vec4 idle = emphasized ? tc.accentBlue : (ctx.darkMode ? Vec4::rgba(1, 1, 1, .14f) : Vec4::rgba(0, 0, 0, .065f));
        Vec4 fg = emphasized ? Vec4::hex(0xffffff) : tc.textPrimary;
        auto cfg = config;
        if (emphasized) {
            if (!cfg.pressedColor) cfg.pressedColor = tc.accentBlueClicked;
            if (!cfg.borderColor) cfg.borderColor = Vec4{};
            cfg.borderWidth = 0.f;
        }
        drawPushButton(ctx, out, r, label, idle, fg, clip, overlay, cfg.cornerRadius, &cfg, s);
    }
};

// Stateful macOS checkbox with optional tick/untick transition animation (`config.animate`).
class Checkbox {
    ControlState state_;
    bool captured_ = false;
    bool checked_ = false;
    float anim_ = 0.f;
  public:
    Rect frame{};
    std::string label;
    CheckboxRadioConfig config;
    bool overlay = false;
    bool mixed = false;
    std::function<void(bool)> onChange;

    bool checked() const { return checked_; }
    float animationProgress() const { return anim_; }
    void setChecked(bool v, bool snap = false) {
        checked_ = v;
        if (snap || !config.animate) anim_ = (checked_ || mixed) ? 1.f : 0.f;
    }
    bool moving() const {
        const float target = (checked_ || mixed) ? 1.f : 0.f;
        return config.animate && std::abs(anim_ - target) > 0.001f;
    }
    void tick(float dt) {
        stepCheckboxAnim(anim_, checked_ || mixed, dt, config.animationDuration, config.animate);
    }
    ControlState state() const { return state_; }
    void setEnabled(bool enabled) {
        state_.enabled = enabled;
        if (!enabled) captured_ = state_.hovered = state_.pressed = state_.focused = false;
    }
    bool input(const InputEvent& e) {
        if (!state_.enabled) return false;
        auto inside = [&] { return frame.w > 0 && frame.h > 0 && frame.contains({e.x, e.y}); };
        switch (e.type) {
        case InputEvent::FocusLost:
        case InputEvent::Cancel:
            captured_ = state_.hovered = state_.pressed = state_.focused = false;
            return false;
        case InputEvent::MouseMove: {
            bool in = inside();
            state_.hovered = in;
            state_.pressed = captured_ && in;
            return captured_;
        }
        case InputEvent::MouseDown:
            if (!inside()) { state_.focused = false; return false; }
            captured_ = state_.hovered = state_.pressed = state_.focused = true;
            return true;
        case InputEvent::MouseUp: {
            if (!captured_) return false;
            bool in = inside();
            captured_ = state_.pressed = false;
            state_.hovered = in;
            if (in) {
                mixed = false;
                checked_ = !checked_;
                if (!config.animate) anim_ = checked_ ? 1.f : 0.f;
                if (onChange) onChange(checked_);
            }
            return true;
        }
        default: return false;
        }
    }
    void draw(const ElementContext& ctx, DrawList& out, Vec4 clip = {}) const {
        if (frame.w <= 0 || frame.h <= 0) return;
        float t = config.animate ? (anim_ * anim_ * (3.f - 2.f * anim_)) : ((checked_ || mixed) ? 1.f : 0.f);
        auto tc = themeFor(ctx);
        drawCheckbox(ctx, out, tc, frame.x, frame.y + (frame.h - config.size) * .5f, checked_, label, clip,
                     &config, state_, mixed, overlay, t);
    }
};
} // namespace lg
