#pragma once
#ifdef small
#undef small
#endif
#include "timeline.hpp"
#include "selection.hpp"
#include "renderer.hpp"
#include "customization.hpp"
#include "platform.hpp"
#include <algorithm>
#include <cctype>
#include <chrono>
#include <cmath>
#include <string>
#include <utility>
#include <vector>

namespace lg {

// The display reports linear headroom. The intermediate glass buffer stores
// extended sRGB, with the host's HDR limit already in that encoding.
inline float toolbarGlassCeiling(const GlassCmdGPU& cmd, float exposure) {
    if (cmd.hdrDisplayHeadroom <= 1.02f || cmd.hdrMaxHeadroom <= 1.f) return 1.f;
    const float linear = std::min(cmd.hdrDisplayHeadroom, exposure);
    return std::min(cmd.hdrMaxHeadroom, 1.055f * std::pow(linear, 1.f / 2.4f) - .055f);
}

// Resolve after backdrop adaptation, which can switch the appearance per surface.
struct GlassShine {
    float hover, press, rim;
    static constexpr float restingExposure = 1.36f;
    static constexpr float pressedExposure = 1.45f;

    static constexpr GlassShine defaults(bool dark) {
        return dark ? GlassShine{.0448f, .0672f, .65f} : GlassShine{.008064f, .051744f, .16f};
    }
};

// Shared optical and viewport context passed to Liquid Glass UI elements.
struct ElementContext {
    float vpW = 1280.0f;
    float vpH = 840.0f;
    float time = 0.0f;
    Vec2 mouse{0.0f, 0.0f};
    bool darkMode = false;
    bool windowActive = true;
    float optRefract = 1.0f;
    float optBevel = 1.0f;
    float optBlur = 1.0f;
    float optDispersion = 0.0f;
    float optSaturation = 1.0f;
    float optRim = 1.0f;
    float optShadow = 1.0f;
    float optFillAlpha = 1.0f;
    bool enableHoverHdrShine = true; // Independently toggle hover pointer-following HDR shine
    bool enablePressHdrShine = true; // Independently toggle mouse-down/touch HDR shine
    // Negative selects the appearance default. Zero explicitly disables the effect.
    float hdrHoverShine = -1.f;
    float hdrPressShine = -1.f;
    float hdrMaxHeadroom = 1.26f;    // Subtle EDR ceiling in extended sRGB (1.0 = pure SDR)
    float displayHeadroom = 1.0f;   // Linear headroom from the window's display
    float hdrRestingExposure = 1.0f;
    float hdrRestingRimStrength = .14f;
    float hdrRestingSheenOpacity = 0.0f;
    bool pointerDown = false;
    bool showButtonFocusRings = true;
    const AppCustomization* custom = nullptr;
    bool blackBackdrop = false; // Dark toolbar over black content instead of the window gray.

    float backdropChroma = 0;
    bool frostedToolbar = false; // The non-refractive Default toolbar only.

    // Optional appearance selection for a host-supplied, opaque sRGB
    // background sample. The glass shader still samples the actual scene.
    void adaptToBackdrop(Vec4 color) {
        auto linear = [](float v) {
            return v <= .04045f ? v / 12.92f : std::pow((v + .055f) / 1.055f, 2.4f);
        };
        const float luma = .2126f * linear(color.x) + .7152f * linear(color.y) + .0722f * linear(color.z);
        darkMode = luma < .18f;
        const float peak = std::max({color.x, color.y, color.z});
        blackBackdrop = peak < .035f;
        backdropChroma = peak - std::min({color.x, color.y, color.z});
    }
};

// Resolve shared colors once. Local control colors take precedence.
inline ThemeColors themeFor(const ElementContext& ctx) {
    auto colors = makeThemeColors(ctx.darkMode);
    if (!ctx.custom) return colors;
    const auto& t = ctx.custom->theme;
    if (t.windowBackground) colors.windowBg = *t.windowBackground;
    if (t.cardBackground) colors.groupBoxBg = *t.cardBackground;
    if (t.cardBorder) colors.groupBoxBorder = *t.cardBorder;
    if (t.separator) colors.separator = *t.separator;
    if (t.accentColor) colors.accentBlue = colors.focusRing = *t.accentColor;
    if (t.destructiveColor) colors.destructiveRed = *t.destructiveColor;
    if (t.textPrimary) colors.textPrimary = *t.textPrimary;
    if (t.textSecondary) colors.textSecondary = *t.textSecondary;
    if (t.textDisabled) colors.textDisabled = *t.textDisabled;
    if (t.borderedIdle) colors.borderedIdle = *t.borderedIdle;
    if (t.borderedClicked) colors.borderedClicked = *t.borderedClicked;
    if (t.trackOff) colors.controlOffIdle = *t.trackOff;
    if (t.trackOn) colors.systemGreen = *t.trackOn;
    return colors;
}

// Exact canonical macOS 27 drag liquid-gel wobble (~1.3 Hz natural cadence).
// Symmetric horizontal stretch on speed (left or right), vertical ring-down on brake/stop.
struct LiquidGelWobble {
    Spring1D wobble{0.0f, 0.72f, 0.38f};
    float prevMouseX = 0.0f;
    bool hasPrev = false;
    float dragVelX = 0.0f;
    float prevAbsSpeed = 0.0f;

    void reset() {
        wobble.snap(0.0f);
        dragVelX = prevAbsSpeed = 0.0f;
        hasPrev = false;
    }

    void step(float dt, float mouseX, bool mouseDown, bool dragging) {
        dt = clampf(dt, 0.001f, 0.05f);
        if (!hasPrev) { prevMouseX = mouseX; hasPrev = true; }
        float instVx = (mouseX - prevMouseX) / std::max(0.004f, dt);
        prevMouseX = mouseX;
        dragVelX = lerpf(dragVelX, mouseDown ? instVx : 0.0f, 1.0f - std::exp(-dt * 10.0f));
        float absSpeed = std::fabs(dragVelX);
        float dSpeed = absSpeed - prevAbsSpeed;
        prevAbsSpeed = absSpeed;
        if (mouseDown && dragging) {
            wobble.target = clampf(absSpeed * 0.00042f, 0.0f, 0.22f);
            wobble.velocity += clampf(dSpeed * 0.0014f, -1.1f, 1.1f);
        } else {
            wobble.target = 0.0f;
        }
        wobble.step(dt);
    }

    void tickPop() {
        wobble.velocity += 1.9f; // crisp jelly pop on tick jump
    }
};

struct DefaultGelTracker {
    LiquidGelWobble phys;
    bool steppedExplicitly = false;
    std::chrono::steady_clock::time_point lastWall{};
    bool hasWall = false;
    bool anyActive = false;
};

inline DefaultGelTracker& defaultGelTracker() {
    static thread_local DefaultGelTracker st;
    return st;
}

inline LiquidGelWobble& defaultLiquidGel() {
    return defaultGelTracker().phys;
}

// Shared silky show/hide spring for all LiftLayer crystal LensKnob bubbles.
inline void stepLensBubbleSpring(Spring1D& lens, bool active, float dt) {
    lens.response = active ? 0.42f : 0.38f;
    lens.dampingRatio = 0.82f;
    lens.target = active ? 1.0f : 0.0f;
    lens.step(dt);
}

inline void stepDefaultLiquidGel(float dt, float mouseX, bool mouseDown, bool dragging) {
    auto& st = defaultGelTracker();
    st.steppedExplicitly = true;
    st.phys.step(dt, mouseX, mouseDown, dragging);
}

inline float defaultLiquidGelValue(const ElementContext& ctx, bool lensActive) {
    auto& st = defaultGelTracker();
    if (!st.steppedExplicitly) {
        auto now = std::chrono::steady_clock::now();
        if (!st.hasWall) {
            st.lastWall = now;
            st.hasWall = true;
            st.phys.prevMouseX = ctx.mouse.x;
            st.phys.hasPrev = true;
        }
        float dt = std::chrono::duration<float>(now - st.lastWall).count();
        if (dt >= 0.004f) {
            st.phys.step(dt, ctx.mouse.x, ctx.pointerDown, st.anyActive || lensActive);
            st.lastWall = now;
            st.anyActive = lensActive;
        } else if (lensActive) {
            st.anyActive = true;
        }
    }
    return st.phys.wobble.value;
}

inline GlassCmdGPU makeGlassCmd(const ElementContext& ctx, const Rect& r, float radius,
                                GlassVariant variant, Vec4 tint = {}, Vec4 clip = {},
                                float hoverAmt = 0.0f, float pressAmt = 0.0f,
                                float focusAmt = 0.0f, float scale = 1.0f,
                                float sx = 1.0f, float sy = 1.0f) {
    // Glass panels and controls retain their material and elevation when a
    // window loses focus. Only interaction and HDR response become inactive.
    const bool retainsMaterial = variant == GlassVariant::Clear ||
                                 variant == GlassVariant::LensKnob ||
                                 variant == GlassVariant::Regular ||
                                 variant == GlassVariant::Menu ||
                                 variant == GlassVariant::ControlPill ||
                                 variant == GlassVariant::Tinted;
    GlassVariant effVar = (ctx.windowActive || retainsMaterial) ? variant : GlassVariant::Inactive;
    GlassOpticalParams p = makeGlassParams(effVar, ctx.darkMode, tint);
    float maxR = std::min(r.w, r.h) * 0.5f;
    float effR = std::clamp(radius, 0.0f, maxR);
    bool isLens = (effVar == GlassVariant::LensKnob);

    float rScale = clampf(effR / 26.0f, 0.55f, 1.0f);
    if (!isLens) {
        p.refractionAmount   *= rScale * ctx.optRefract;
        p.refractionHeight   *= ctx.optBevel;
        p.blurMix             = clampf(p.blurMix * ctx.optBlur, 0.0f, 1.0f);
        p.dispersion          = p.dispersion + ctx.optDispersion;
        p.saturation         *= ctx.optSaturation;
        p.rimHighlightAmount *= ctx.optRim;
        p.shadowAlpha         = clampf(p.shadowAlpha * ctx.optShadow, 0.0f, 1.0f);
        p.fillColor.w         = clampf(p.fillColor.w * ctx.optFillAlpha, 0.0f, 0.95f);
    } else {
        p.refractionAmount   *= ctx.optRefract;
        p.dispersion         *= (1.0f + ctx.optDispersion * 0.35f);
    }

    GlassCmdGPU cmd{};
    cmd.shapeCount = 1;
    cmd.shapes[0] = {r.center().x, r.center().y, r.w * 0.5f, r.h * 0.5f, effR, scale, sx, sy};
    cmd.mergeSmoothness    = 0.0f;
    cmd.refractionAmount   = p.refractionAmount;
    cmd.refractionHeight   = p.refractionHeight;
    cmd.blurMix            = p.blurMix;
    cmd.saturation         = p.saturation;
    cmd.faceWhite          = p.faceWhite;
    cmd.faceBlack          = p.faceBlack;
    cmd.maxLuma            = p.maxLuma;
    cmd.rimHighlightAmount = p.rimHighlightAmount;
    cmd.rimSpreadRad       = p.rimSpreadRad;
    cmd.bleedAmount        = p.bleedAmount;
    cmd.dispersion         = p.dispersion;
    cmd.shadowOffsetY      = p.shadowOffsetY;
    cmd.shadowBlur         = p.shadowBlur;
    cmd.shadowAlpha        = p.shadowAlpha;
    cmd.fillColor          = p.fillColor;
    cmd.tintColor          = p.tintColor;
    cmd.pointerX           = ctx.mouse.x;
    cmd.pointerY           = ctx.mouse.y;
    cmd.hoverAmount        = ctx.windowActive ? hoverAmt : 0.f;
    cmd.pressAmount        = ctx.windowActive ? pressAmt : 0.f;
    cmd.focusAmount        = ctx.windowActive ? focusAmt : 0.f;
    cmd.darkMode           = ctx.darkMode ? 1u : 0u;
    cmd.viewportW          = ctx.vpW;
    cmd.viewportH          = ctx.vpH;
    cmd.clipRect           = clip;
    const auto shine = GlassShine::defaults(ctx.darkMode);
    const float hover = ctx.hdrHoverShine < 0.f ? shine.hover : ctx.hdrHoverShine;
    const float press = ctx.hdrPressShine < 0.f ? shine.press : ctx.hdrPressShine;
    cmd.hdrHoverShine      = ctx.enableHoverHdrShine ? hover : 0.f;
    cmd.hdrPressShine      = ctx.enablePressHdrShine ? press : 0.f;
    cmd.hdrMaxHeadroom     = std::max(1.0f, ctx.hdrMaxHeadroom);
    cmd.hdrDisplayHeadroom = ctx.windowActive ? std::max(1.0f, ctx.displayHeadroom) : 1.0f;
    cmd.hdrRestingExposure = std::max(1.0f, ctx.hdrRestingExposure);
    cmd.hdrRestingRimStrength = clampf(ctx.hdrRestingRimStrength, 0, 1);
    cmd.hdrRestingSheenOpacity = clampf(ctx.hdrRestingSheenOpacity, 0, 1);
    const bool control = effVar == GlassVariant::ControlPill || effVar == GlassVariant::Tinted;
    cmd.hoverRimBias = control ? .97f : 0.f;
    if (control) {
        cmd.hdrMaxHeadroom = toolbarGlassCeiling(cmd, GlassShine::pressedExposure);
        if (cmd.hdrDisplayHeadroom > 1.02f && ctx.hdrRestingExposure <= 1.f) {
            cmd.hdrRestingExposure = GlassShine::restingExposure;
            cmd.hdrRestingRimStrength = shine.rim;
        }
    }
    if (ctx.custom) {
        applyGlassOverride(cmd, ctx.custom->globalGlass, isLens);
    }
    return cmd;
}

inline UIRectCmdGPU makeRectCmd(const ElementContext& ctx, const Rect& r, float radius,
                                Vec4 fill, Vec4 border = {}, float borderW = 0.0f,
                                Vec4 shadow = {}, float shadowBlur = 0.0f, float shadowOffY = 0.0f,
                                Vec4 clip = {}, float mode = 0.0f) {
    UIRectCmdGPU cmd{};
    cmd.x = r.x; cmd.y = r.y; cmd.w = r.w; cmd.h = r.h;
    cmd.radius = radius;
    cmd.borderWidth = borderW;
    cmd.shadowBlur = shadowBlur;
    cmd.shadowOffsetY = shadowOffY;
    cmd.fillColor = fill;
    cmd.borderColor = border;
    cmd.shadowColor = shadow;
    cmd.clipRect = clip;
    cmd.viewportW = ctx.vpW;
    cmd.viewportH = ctx.vpH;
    cmd.isCircleOrSoft = mode;
    return cmd;
}

inline void putTextCmd(const ElementContext& ctx, DrawList& out, const std::string& text,
                       float x, float y, float sizePt, FontWeight weight, Vec4 color,
                       int align = 0, int tier = 1, Vec4 clip = {}, float drawScale = 1.0f) {
    float fontScale = ctx.custom ? std::clamp(ctx.custom->theme.fontScale, 0.5f, 2.5f) : 1.0f;
    out.texts.push_back({text, x, y, sizePt * fontScale, weight, color, align, tier, clip, drawScale});
}

// --- Glass Surface ---
inline void drawGlassSurface(const ElementContext& ctx, DrawList& out, const Rect& r, float radius,
                             GlassVariant variant, Vec4 tint = {}, Vec4 clip = {},
                             bool overlay = false, float hoverAmt = 0.0f, float pressAmt = 0.0f,
                             float scale = 1.0f, float sx = 1.0f, float sy = 1.0f) {
    auto cmd = makeGlassCmd(ctx, r, radius, variant, tint, clip, hoverAmt, pressAmt, 0.0f, scale, sx, sy);
    if (overlay) out.glassOverlay.push_back(cmd);
    else         out.glassMain.push_back(cmd);
}

// --- Capsule Liquid Glass Button ---
inline void drawGlassButton(const ElementContext& ctx, DrawList& out, const Rect& r,
                            const std::string& label, const std::string& sfIcon,
                            GlassVariant variant, Vec4 tint, Vec4 textColor,
                            Vec4 clip = {}, bool overlay = false,
                            float hoverAmt = -1.0f, float pressAmt = -1.0f, float scale = -1.0f,
                            float sx = 1.0f, float sy = 1.0f) {
    bool inBtn = ctx.windowActive && r.contains(ctx.mouse);
    float effHover = (hoverAmt >= 0.0f) ? clampf(hoverAmt, 0.0f, 1.0f) : (inBtn ? 1.0f : 0.0f);
    float effPress = (pressAmt >= 0.0f) ? clampf(pressAmt, 0.0f, 1.0f) : ((inBtn && ctx.pointerDown) ? 1.0f : 0.0f);
    float effScale = (scale > 0.0f) ? scale : (effPress > 0.5f ? 0.965f : 1.0f);
    float radius = r.h * 0.5f;
    drawGlassSurface(ctx, out, r, radius, variant, tint, clip, overlay, effHover, effPress, effScale, sx, sy);
    int tier = overlay ? 2 : 1;
    if (!sfIcon.empty()) {
        putTextCmd(ctx, out, sfIcon, r.x + 17.0f, r.center().y, 13.0f, FontWeight::Medium, textColor, 1, tier, clip, effScale);
        putTextCmd(ctx, out, label,  r.x + 29.0f, r.center().y, 13.0f, FontWeight::Semibold, textColor, 0, tier, clip, effScale);
    } else {
        putTextCmd(ctx, out, label,  r.center().x, r.center().y, 13.0f, FontWeight::Medium, textColor, 1, tier, clip, effScale);
    }
}

// --- Native Content-Area Push Button (macOS 27 3 Rg: 24pt tall, 6pt corners) ---
inline void drawPushButton(const ElementContext& ctx, DrawList& out, const Rect& r,
                           const std::string& label, Vec4 bg, Vec4 textColor,
                           Vec4 clip = {}, bool overlay = false, float cornerRadius = 6.0f,
                           const PushButtonConfig* cfg = nullptr, ControlState state = {}) {
    if (!cfg && ctx.custom) cfg = &ctx.custom->controls.pushButton;
    const bool dark = ctx.darkMode;
    Vec4 pressedBg = dark ? Vec4::rgba(1, 1, 1, .24f) : Vec4::rgba(0, 0, 0, .145f);
    if (cfg) {
        bg = cfg->idleColor.value_or(bg);
        if (state.enabled && state.hovered && cfg->hoverColor) bg = *cfg->hoverColor;
        if (state.enabled && state.pressed) bg = cfg->pressedColor.value_or(pressedBg);
        textColor = cfg->textColor.value_or(textColor);
        cornerRadius = resolveCornerRadius(cfg->cornerRadius, r.h);
    } else {
        if (state.enabled && state.pressed) bg = lerp4(bg, pressedBg, .55f);
        cornerRadius = resolveCornerRadius(cornerRadius, r.h);
    }
    if (!state.enabled) { bg.w *= .5f; textColor.w *= .42f; }
    else if (state.pressed) textColor.w *= .76f;
    Vec4 border = cfg ? cfg->borderColor.value_or(Vec4{}) : Vec4{};
    float borderW = cfg ? std::max(0.f, cfg->borderWidth) : 0.f;
    if (!state.enabled) border.w *= .5f;
    auto& rects = overlay ? out.uiOverlayRects : out.uiMainRects;
    rects.push_back(makeRectCmd(ctx, r, cornerRadius, bg, border, borderW,
                                {}, 0, 0, clip));
    if (ctx.showButtonFocusRings && state.enabled && state.focused)
        rects.push_back(makeRectCmd(ctx, r.inset(-2), cornerRadius + 2, {}, themeFor(ctx).focusRing,
                                    2, {}, 0, 0, clip));
    if (!label.empty())
        putTextCmd(ctx, out, label, r.center().x, r.center().y, cfg ? cfg->fontSize : 13.f,
                   cfg ? cfg->fontWeight : FontWeight::Medium, textColor, 1, overlay ? 2 : 1, clip);
}

inline void drawPopUpButtonBackground(const ElementContext& ctx, DrawList& out,
                                      const Rect& r, const PushButtonConfig* cfg,
                                      ControlState state, Vec4 clip = {}, bool overlay = false) {
    PushButtonConfig surface = cfg ? *cfg : PushButtonConfig{};
    if (!cfg) surface.cornerRadius = -1.f;
    const auto idle = Vec4::hex(ctx.darkMode ? 0x3b3b3b : 0xeaeaea);
    const auto pressed = Vec4::hex(ctx.darkMode ? 0x505050 : 0xd6d6d6);
    surface.idleColor = surface.idleColor.value_or(idle);
    surface.pressedColor = surface.pressedColor.value_or(pressed);
    if (!state.enabled) {
        // Disabled dropdowns use an opaque neutral surface as well.
        surface.idleColor = Vec4::hex(ctx.darkMode ? 0x303030 : 0xf0f0f0);
        state.enabled = true;
        state.hovered = state.pressed = state.focused = false;
    }
    drawPushButton(ctx, out, r, {}, idle, themeFor(ctx).textPrimary,
                   clip, overlay, surface.cornerRadius, &surface, state);
}

inline void drawPopUpButton(const ElementContext& ctx, DrawList& out, const ThemeColors& tc,
                            const Rect& r, const std::string& selectedLabel, bool pressed = false,
                            Vec4 clip = {}, const PushButtonConfig* cfg = nullptr, ControlState state = {},
                            const std::string& indicator = "sf:chevron.up.chevron.down", bool overlay = false) {
    if (!cfg && ctx.custom) cfg = &ctx.custom->controls.pushButton;
    state.pressed |= pressed;
    drawPopUpButtonBackground(ctx, out, r, cfg, state, clip, overlay);
    auto color = cfg ? cfg->textColor.value_or(tc.textPrimary) : tc.textPrimary;
    if (!state.enabled) color.w *= .42f;
    float pad = cfg ? cfg->padX : 12.f;
    putTextCmd(ctx, out, selectedLabel, r.x + pad, r.center().y, cfg ? cfg->fontSize : 13.f,
               cfg ? cfg->fontWeight : FontWeight::Medium, color, 0, overlay ? 2 : 1, clip);
    if (!indicator.empty())
        putTextCmd(ctx, out, indicator, r.right() - pad - 1, r.center().y, 10.5f,
                   FontWeight::Semibold, color, 1, overlay ? 2 : 1, clip);
}

inline void drawPopoverButton(const ElementContext& ctx, DrawList& out, const ThemeColors& tc,
                              const Rect& r, bool isOpen, bool pressed = false, Vec4 clip = {},
                              const PushButtonConfig* cfg = nullptr, ControlState state = {},
                              const std::string& title = "Open Popover",
                              const std::string& alternateTitle = "Close Popover", bool overlay = false) {
    state.pressed |= pressed;
    drawPushButton(ctx, out, r, isOpen ? alternateTitle : title,
                   state.pressed ? tc.borderedClicked : tc.borderedIdle, tc.textPrimary, clip, overlay, 6, cfg, state);
}

// --- Crystal Lens Switch (uses canonical default LiquidGelWobble) ---
inline void drawLensSwitch(const ElementContext& ctx, DrawList& out, const ThemeColors& tc,
                           const Rect& sr, float animT, float lensT, Vec4 clip = {}) {
    float t = clampf(animT, 0.0f, 1.0f);
    Vec4 col = {lerpf(tc.controlOffIdle.x, tc.systemGreen.x, t), lerpf(tc.controlOffIdle.y, tc.systemGreen.y, t),
                lerpf(tc.controlOffIdle.z, tc.systemGreen.z, t), lerpf(tc.controlOffIdle.w, tc.systemGreen.w, t)};
    out.uiMainRects.push_back(makeRectCmd(ctx, sr, sr.h * 0.5f, col, {}, 0.0f, {}, 0.0f, 0.0f, clip));
    float lt = clampf(lensT, 0.0f, 1.0f);
    float effWob = defaultLiquidGelValue(ctx, lt > 0.08f);
    float knobW = lerpf(32.0f, 50.0f, lt);
    float knobH = lerpf(20.0f, 31.0f, lt);
    float kcx = lerpf(sr.x + 2.0f + 16.0f, sr.right() - 2.0f - 16.0f, t);
    Rect knobR = {kcx - knobW * 0.5f, sr.center().y - knobH * 0.5f, knobW, knobH};
    if (lt > 0.02f) {
        float wob = clampf(effWob, -0.14f, 0.22f);
        float vx = (lt > 0.08f) ? (1.0f + wob * lt) : 1.0f;
        float vy = 1.0f / std::sqrt(std::max(0.75f, vx));
        GlassCmdGPU lc = makeGlassCmd(ctx, knobR, knobH * 0.5f, GlassVariant::LensKnob, {}, clip,
                                      0.0f, 0.0f, 0.0f, 1.0f, vx, vy);
        lc.refractionAmount = 6.0f * ctx.optRefract * lt;
        lc.refractionHeight = 4.8f;
        lc.dispersion *= lt;
        lc.rimHighlightAmount *= lt;
        lc.shadowAlpha *= lt;
        out.glassOverlay.push_back(lc);
    }
    if (lt < 0.96f) {
        float wa = 1.0f - lt;
        auto& dst = (lt > 0.02f) ? out.uiOverlayRects : out.uiMainRects;
        dst.push_back(makeRectCmd(ctx, knobR, knobH * 0.5f, Vec4::rgba(1, 1, 1, wa),
                                  {}, 0.0f, Vec4::rgba(0, 0, 0, 0.12f * wa), 6.0f, 0.5f, clip));
    }
}

// Maps pointer X into [0, 1] matching drawLensSlider's flush-inset knob travel range.
inline float sliderValueFromX(const Rect& tr, float x) {
    float halfKnob = std::min(14.0f, tr.w * 0.5f);
    float travel = tr.w - halfKnob * 2.0f;
    if (travel <= 1.0f) return clampf((x - tr.x) / std::max(1.0f, tr.w), 0.0f, 1.0f);
    return clampf((x - (tr.x + halfKnob)) / travel, 0.0f, 1.0f);
}

// --- Crystal Lens Slider (uses canonical default LiquidGelWobble) ---
inline void drawLensSlider(const ElementContext& ctx, DrawList& out, const ThemeColors& tc,
                           const Rect& tr, float normT, float lensT,
                           int ticks = 0, bool centered = false, Vec4 clip = {},
                           bool overlay = false) {
    auto& baseRects = overlay ? out.uiOverlayRects : out.uiMainRects;
    baseRects.push_back(makeRectCmd(ctx, tr, tr.h * 0.5f,
                                    ctx.darkMode ? Vec4::rgba(1, 1, 1, 0.16f) : Vec4::rgba(0, 0, 0, 0.12f),
                                    {}, 0.0f, {}, 0.0f, 0.0f, clip));
    float t = clampf(normT, 0.0f, 1.0f);
    float halfKnob = std::min(14.0f, tr.w * 0.5f);
    float minX = tr.x + halfKnob;
    float maxX = tr.right() - halfKnob;
    float kx = lerpf(minX, maxX, t);

    if (centered) {
        float mid = tr.x + tr.w * 0.5f;
        float fw = std::fabs(kx - mid);
        if (fw > 0.25f) {
            baseRects.push_back(makeRectCmd(ctx, {std::min(mid, kx), tr.y, fw, tr.h},
                                            tr.h * 0.5f, tc.accentBlue, {}, 0.0f, {}, 0.0f, 0.0f, clip));
        }
    } else if (t > 0.001f) {
        float fillW = (t >= 0.999f) ? tr.w : (kx - tr.x);
        baseRects.push_back(makeRectCmd(ctx, {tr.x, tr.y, fillW, tr.h},
                                        tr.h * 0.5f, tc.accentBlue, {}, 0.0f, {}, 0.0f, 0.0f, clip));
    }
    if (ticks > 1) {
        for (int i = 0; i < ticks; ++i) {
            float u = (float)i / (float)(ticks - 1);
            float tx = lerpf(minX, maxX, u);
            baseRects.push_back(makeRectCmd(ctx, {tx - 1.0f, tr.y + tr.h + 4.0f, 2.0f, 5.0f},
                                            1.0f, tc.separator, {}, 0.0f, {}, 0.0f, 0.0f, clip));
        }
    }
    float lt = clampf(lensT, 0.0f, 1.0f);
    float effWob = defaultLiquidGelValue(ctx, lt > 0.08f);
    float lw = lerpf(28.0f, 44.0f, lt), lh = lerpf(18.0f, 28.0f, lt);
    Rect knobR = {kx - lw * 0.5f, tr.center().y - lh * 0.5f, lw, lh};
    if (lt > 0.02f) {
        float wob = clampf(effWob, -0.16f, 0.24f);
        float vx = (lt > 0.08f) ? (1.0f + wob * lt) : 1.0f;
        float vy = 1.0f / std::sqrt(std::max(0.75f, vx));
        GlassCmdGPU lc = makeGlassCmd(ctx, knobR, lh * 0.5f, GlassVariant::LensKnob, {}, clip,
                                      0.0f, 0.0f, 0.0f, 1.0f, vx, vy);
        lc.refractionAmount *= lt;
        lc.dispersion *= lt;
        lc.rimHighlightAmount *= lt;
        lc.shadowAlpha *= lt;
        out.glassOverlay.push_back(lc);
    }
    if (lt < 0.96f) {
        float wa = 1.0f - lt;
        auto& dst = (overlay || lt > 0.02f) ? out.uiOverlayRects : out.uiMainRects;
        dst.push_back(makeRectCmd(ctx, knobR, lh * 0.5f, Vec4::rgba(1, 1, 1, wa),
                                  Vec4::rgba(0, 0, 0, 0.10f * wa), 0.5f,
                                  Vec4::rgba(0, 0, 0, 0.16f * wa), 5.0f, 1.5f, clip));
    }
}

// --- Toolbar Segmented Liquid Glass Pill with Exact Calibrated macOS 27 LiftLayer Crystal Lens ---
// Uses exact 2x Retina LiftLayer ratios (h=45pt, refract=0.148*h, bevelHeight=0.102*h) so the
// underlying 36pt ControlPill top/bottom edges stay continuous and crisp right inside the bubble.
inline void drawToolbarSegmented(const ElementContext& ctx, DrawList& out, const ThemeColors& tc,
                                 const Rect& r, const std::vector<std::string>& labels,
                                 int activeIdx, float animPos, float lensT,
                                 bool showHoverOnContainer = false) {
    if (labels.empty()) return;
    float hoverContainer = (showHoverOnContainer && r.contains(ctx.mouse)) ? 0.35f : 0.0f;
    out.glassOverlay.push_back(makeGlassCmd(ctx, r, r.h * 0.5f, GlassVariant::ControlPill,
                                            {}, {}, hoverContainer, 0.0f));
    float sw = (r.w - 8.0f) / (float)labels.size();
    float lt = clampf(lensT, 0.0f, 1.0f);
    Rect thumbR = {r.x + 4.0f + animPos * sw, r.y + 4.0f, sw, r.h - 8.0f};
    if (lt < 0.95f) {
        float a = (1.0f - lt) * (ctx.darkMode ? 0.14f : 0.065f);
        out.uiOverlayRects.push_back(makeRectCmd(ctx, thumbR, thumbR.h * 0.5f,
                                                 ctx.darkMode ? Vec4::rgba(1, 1, 1, a) : Vec4::rgba(0, 0, 0, a)));
    }
    for (int i = 0; i < (int)labels.size(); ++i) {
        Rect sr = {r.x + 4.0f + i * sw, r.y + 4.0f, sw, r.h - 8.0f};
        bool sel = (activeIdx == i);
        putTextCmd(ctx, out, labels[i], sr.center().x, sr.center().y, 13.0f,
                   sel ? FontWeight::Semibold : FontWeight::Medium, tc.textPrimary, 1, 2);
    }
    if (lt > 0.02f) {
        // Exact 2x Retina measured native macOS 27.3 LiftLayer: 45.0pt body, 0.148*h refract, 0.102*h bevel height
        float targetW = std::max(72.0f, sw + 21.5f);
        float lw = lerpf(sw, targetW, lt);
        float lh = lerpf(r.h - 8.0f, 45.0f, lt);
        float wob = clampf(defaultLiquidGelValue(ctx, lt > 0.08f), -0.14f, 0.20f);
        float vx = 1.0f + wob * lt;
        float vy = 1.0f / std::sqrt(std::max(0.75f, vx));
        Rect lR = {thumbR.center().x - lw * 0.5f, r.center().y - lh * 0.5f, lw, lh};
        GlassCmdGPU lc = makeGlassCmd(ctx, lR, lh * 0.5f, GlassVariant::LensKnob,
                                      {}, {}, 0.0f, 0.0f, 0.0f, 1.0f, vx, vy);
        lc.refractionAmount   = lh * 0.148f * ctx.optRefract * lt;
        lc.refractionHeight   = lh * 0.102f;
        lc.rimHighlightAmount *= lt;
        lc.dispersion         *= lt;
        lc.shadowAlpha        *= lt;
        lc.shadowOffsetY      = lh * 0.12f;
        lc.shadowBlur         = lh * 0.24f;
        lc.bleedAmount        = 0.0f;
        out.glassTopLens.push_back(lc);
    }
}

// --- Glass & Native Segmented Controls ---
inline void drawGlassSegmented(const ElementContext& ctx, DrawList& out, const ThemeColors& tc,
                               const Rect& r, const std::vector<std::string>& labels,
                               int selectedIdx, float animPos, Vec4 clip = {}) {
    if (labels.empty()) return;
    out.glassMain.push_back(makeGlassCmd(ctx, r, r.h * 0.5f, GlassVariant::ControlPill, {}, clip));
    float sw = (r.w - 8.0f) / (float)labels.size();
    out.uiMainRects.push_back(makeRectCmd(ctx, {r.x + 4.0f + animPos * sw, r.y + 4.0f, sw, r.h - 8.0f},
                                          (r.h - 8.0f) * 0.5f, tc.accentBlue, {}, 0.0f, {}, 0.0f, 0.0f, clip));
    for (int i = 0; i < (int)labels.size(); ++i) {
        Rect sr = {r.x + 4.0f + i * sw, r.y + 4.0f, sw, r.h - 8.0f};
        putTextCmd(ctx, out, labels[i], sr.center().x, sr.center().y, 12.5f, FontWeight::Medium,
                   (selectedIdx == i) ? Vec4::rgba(1, 1, 1, 1) : tc.textPrimary, 1, 1, clip);
    }
}

inline void drawNativeSegmented(const ElementContext& ctx, DrawList& out, const ThemeColors& tc,
                                const Rect& r, const std::vector<std::string>& labels,
                                int selectedIdx, float animPos, Vec4 clip = {}, bool overlay = false) {
    if (labels.empty()) return;
    auto& dst = overlay ? out.uiOverlayRects : out.uiMainRects;
    int tier = overlay ? 2 : 1;
    dst.push_back(makeRectCmd(ctx, r, 7.0f, tc.borderedIdle, {}, 0.0f, {}, 0.0f, 0.0f, clip));
    float sw = r.w / (float)labels.size();
    dst.push_back(makeRectCmd(ctx, {r.x + animPos * sw, r.y, sw, r.h}, 7.0f, tc.accentBlue, {}, 0.0f, {}, 0.0f, 0.0f, clip));
    for (int i = 0; i < (int)labels.size(); ++i) {
        Rect sr = {r.x + i * sw, r.y, sw, r.h};
        putTextCmd(ctx, out, labels[i], sr.center().x, sr.center().y, 12.0f, FontWeight::Medium,
                   (selectedIdx == i) ? Vec4::rgba(1, 1, 1, 1) : tc.textPrimary, 1, tier, clip);
    }
}

// --- Reusable macOS-Native Single-Line Text Editor State (selection, word/line navigation,
//     Cmd+A/C/X/V/Z, Option/Cmd delete, Cocoa Ctrl bindings, click/drag/double/triple-click) ---
enum class TextEditAction {
    None = 0,
    Handled = 1,
    Submitted = 2,
    Cancelled = 3,
};

// Store the light in local coordinates so a moving tab carries its exit point.
struct GlassShineAnchor {
    Vec2 unit{.5f, .5f};
    bool tracking = false, outside = false;

    static Vec2 exitPoint(Vec2 from, Vec2 to, Rect bounds) {
        const Vec2 d = to - from;
        float t = 1.f;
        if (d.x != 0) t = std::min(t, ((d.x > 0 ? bounds.right() : bounds.x) - from.x) / d.x);
        if (d.y != 0) t = std::min(t, ((d.y > 0 ? bounds.bottom() : bounds.y) - from.y) / d.y);
        return from + d * t;
    }
    Vec2 point(Rect r) const { return {r.x + unit.x * r.w, r.y + unit.y * r.h}; }
    void update(Rect r, Vec2 p) {
        if (r.w <= 0 || r.h <= 0) return;
        bool left = !r.contains(p);
        if (left && outside) return;
        if (left) p = exitPoint(point(r), p, r);
        unit = {clampf((p.x-r.x)/r.w, 0, 1), clampf((p.y-r.y)/r.h, 0, 1)};
        outside = left;
        tracking = true;
    }
    void apply(GlassCmdGPU& glass, Rect r) const {
        if (!tracking) return;
        const auto p = point(r);
        glass.pointerX = p.x;
        glass.pointerY = p.y;
    }
};

struct TextEditState {
private:
    bool secureEntry_ = false;
public:
    std::string text;
    size_t caret = 0;
    size_t selAnchor = 0;
    float scrollX = 0.0f;
    float lastEditTime = -10.0f;
    bool mouseSelecting = false;
    GlassShineAnchor pressShine;
    float fieldPress(const ElementContext& ctx, Rect r, float amount) {
        if (amount >= 0) return clampf(amount, 0, 1);
        if (!ctx.pointerDown || !ctx.windowActive) {
            pressShine = {};
            return 0;
        }
        if (!pressShine.tracking && !mouseSelecting && !r.contains(ctx.mouse)) return 0;
        pressShine.update(r, ctx.mouse);
        return 1;
    }

    // These policies govern interactive edits. The host can still bind a
    // value with setText(). A nonselectable field is also read-only.
    bool isEditable = true, isSelectable = true, allowsUndo = true;
    bool allowsNewlines = false;
    enum class Alignment { Left, Center, Right };
    Alignment alignment = Alignment::Left;
    bool centersPlaceholder = false;
    size_t maximumCharacters = 0; // Unicode scalars in UTF-8, zero means unlimited
    std::function<std::string(const std::string&)> inputFilter;
    // UTF-8 byte offset, byte count, replacement. Return false to veto an edit.
    std::function<bool(size_t, size_t, const std::string&)> shouldChangeText;

    bool canEdit() const { return isEditable && isSelectable; }
    bool isSecureEntry() const { return secureEntry_; }
    // Enable before supplying a secret. The setting is intentionally one-way
    // for this editor's lifetime, so a later style or redraw cannot reveal it.
    void enableSecureEntry() {
        if (secureEntry_) return;
        secureEntry_ = true;
        allowsNewlines = false;
        clearHistory();
        cachedMeasureText.clear();
        cachedMeasureWeight = -1;
        charBoundaries = {0}; charXs = {0.f};
    }
    std::string displayRange(size_t first, size_t last, bool preserveLineBreaks = false) const {
        first = std::min(first,text.size());
        last = std::clamp(last,first,text.size());
        if (!secureEntry_) return text.substr(first,last-first);
        std::string masked;
        for (size_t i=first; i<last; i=nextChar(i)) {
            if (preserveLineBreaks && text[i]=='\n') masked += '\n';
            else masked += "\xe2\x80\xa2";
        }
        return masked;
    }
    std::string displayText(bool preserveLineBreaks = false) const { return displayRange(0,text.size(),preserveLineBreaks); }
    void clearSecureValue() {
        if (!secureEntry_) return;
        text.clear(); caret = selAnchor = 0; scrollX = 0;
        mouseSelecting = false;
        cachedMeasureText.clear(); cachedMeasureWeight = -1;
        charBoundaries = {0}; charXs = {0.f};
        clearHistory();
    }

    // Cached layout metrics updated automatically by drawTextField / drawGlassSearchBar
    float lastTextOriginX = 0.0f;
    float lastTextAreaW = 0.0f;
    std::string cachedMeasureText;
    float cachedMeasureSize = 0.0f;
    int cachedMeasureWeight = -1;
    std::vector<size_t> charBoundaries{0};
    std::vector<float> charXs{0.0f};

    // Undo / redo history
    struct Snapshot { std::string text; size_t caret; size_t anchor; };
    std::vector<Snapshot> undoStack;
    std::vector<Snapshot> redoStack;
    bool typingBurst = false;

    TextEditState() = default;
    explicit TextEditState(std::string initial) : text(std::move(initial)) {
        caret = selAnchor = text.size();
    }

    void setText(const std::string& s, bool selectAll = false) {
        text = s;
        if (secureEntry_) clearHistory();
        if (selectAll) { selAnchor = 0; caret = text.size(); }
        else           { selAnchor = caret = text.size(); }
        scrollX = 0.0f;
        typingBurst = false;
    }

    bool empty() const { return text.empty(); }
    bool hasSelection() const { return caret != selAnchor; }
    size_t selMin() const { return std::min(caret, selAnchor); }
    size_t selMax() const { return std::max(caret, selAnchor); }
    std::string selectedText() const {
        return !secureEntry_ && hasSelection() ? text.substr(selMin(), selMax() - selMin()) : std::string{};
    }

    void clampOffsets() {
        caret = std::min(caret, text.size());
        selAnchor = std::min(selAnchor, text.size());
        while (caret > 0 && caret < text.size() && ((unsigned char)text[caret] & 0xC0) == 0x80) --caret;
        while (selAnchor > 0 && selAnchor < text.size() && ((unsigned char)text[selAnchor] & 0xC0) == 0x80) --selAnchor;
    }

    static bool isWordByte(unsigned char c) {
        return std::isalnum(c) != 0 || c == '_' || c >= 0x80;
    }

    size_t prevChar(size_t p) const {
        if (p == 0) return 0;
        --p;
        while (p > 0 && ((unsigned char)text[p] & 0xC0) == 0x80) --p;
        return p;
    }

    size_t nextChar(size_t p) const {
        if (p >= text.size()) return text.size();
        ++p;
        while (p < text.size() && ((unsigned char)text[p] & 0xC0) == 0x80) ++p;
        return p;
    }

    size_t prevWord(size_t p) const {
        if (secureEntry_) return 0;
        while (p > 0 && !isWordByte((unsigned char)text[prevChar(p)])) p = prevChar(p);
        while (p > 0 &&  isWordByte((unsigned char)text[prevChar(p)])) p = prevChar(p);
        return p;
    }

    size_t nextWord(size_t p) const {
        if (secureEntry_) return text.size();
        while (p < text.size() && !isWordByte((unsigned char)text[p])) p = nextChar(p);
        while (p < text.size() &&  isWordByte((unsigned char)text[p])) p = nextChar(p);
        return p;
    }

    void setSelectedRange(size_t location, size_t length) {
        if (!isSelectable) return;
        selAnchor = std::min(location, text.size());
        caret = selAnchor + std::min(length, text.size() - selAnchor);
        clampOffsets();
        breakUndoCoalescing();
    }

    void selectWordAt(size_t p) {
        if (!isSelectable) return;
        clampOffsets();
        if (text.empty()) { selAnchor = caret = 0; return; }
        if (secureEntry_) { selAnchor = 0; caret = text.size(); return; }
        size_t idx = (p >= text.size()) ? prevChar(text.size()) : p;
        unsigned char c = (unsigned char)text[idx];
        if (isWordByte(c)) {
            size_t a = idx;
            while (a > 0 && isWordByte((unsigned char)text[prevChar(a)])) a = prevChar(a);
            size_t b = nextChar(idx);
            while (b < text.size() && isWordByte((unsigned char)text[b])) b = nextChar(b);
            selAnchor = a;
            caret = b;
        } else if (std::isspace(c)) {
            size_t a = idx;
            while (a > 0 && std::isspace((unsigned char)text[prevChar(a)])) a = prevChar(a);
            size_t b = nextChar(idx);
            while (b < text.size() && std::isspace((unsigned char)text[b])) b = nextChar(b);
            selAnchor = a;
            caret = b;
        } else {
            selAnchor = idx;
            caret = nextChar(idx);
        }
    }

    void selectAll(float nowTime = 0.0f) {
        if (!isSelectable) return;
        selAnchor = 0;
        caret = text.size();
        lastEditTime = nowTime;
        typingBurst = false;
    }

    void breakUndoCoalescing() { typingBurst = false; }
    void clearHistory() {
        undoStack.clear();
        redoStack.clear();
        breakUndoCoalescing();
    }
    void pushUndo() {
        if (!allowsUndo || secureEntry_) { clearHistory(); return; }
        redoStack.clear();
        if (!undoStack.empty() && undoStack.back().text == text && undoStack.back().caret == caret &&
            undoStack.back().anchor == selAnchor) return;
        undoStack.push_back({text, caret, selAnchor});
        if (undoStack.size() > 64) undoStack.erase(undoStack.begin());
    }

    void deleteSelectionRaw() {
        if (!hasSelection()) return;
        size_t a = selMin(), b = selMax();
        text.erase(a, b - a);
        caret = selAnchor = a;
    }

    bool acceptsReplacement(size_t first, size_t last, const std::string& replacement) const {
        if (!canEdit() || first > last || last > text.size()) return false;
        auto boundary = [&](size_t p) { return p == text.size() || (text[p] & 0xc0) != 0x80; };
        if (!boundary(first) || !boundary(last)) return false;
        if (maximumCharacters && !replacement.empty()) {
            auto start = [](unsigned char c) { return (c & 0xc0) != 0x80; };
            size_t count = std::count_if(text.begin(), text.begin() + first, start) +
                           std::count_if(text.begin() + last, text.end(), start) +
                           std::count_if(replacement.begin(), replacement.end(), start);
            if (count > maximumCharacters) return false;
        }
        return !shouldChangeText || shouldChangeText(first, last - first, replacement);
    }

    // Half-open UTF-8 byte range. Rejection leaves selection and history intact.
    bool replaceRange(size_t first, size_t last, std::string replacement, float nowTime = 0,
                      bool typing = false) {
        if (!canEdit()) return false;
        if (!replacement.empty()) {
            if (inputFilter) replacement = inputFilter(replacement);
            replacement = filterPrintableUTF8(replacement, !typing, allowsNewlines && !secureEntry_);
            if (replacement.empty()) return false;
        } else if (first == last) return false;
        if (!acceptsReplacement(first, last, replacement)) return false;
        const bool group = typing && replacement != " " && allowsUndo && !secureEntry_;
        if (!group || !typingBurst || first != last) pushUndo();
        text.replace(first, last - first, replacement);
        caret = selAnchor = first + replacement.size();
        lastEditTime = nowTime;
        typingBurst = group;
        return true;
    }

    bool restoreHistory(bool redo, float nowTime) {
        auto& source = redo ? redoStack : undoStack;
        auto& target = redo ? undoStack : redoStack;
        if (secureEntry_ || !allowsUndo || source.empty() || !acceptsReplacement(0, text.size(), source.back().text))
            return false;
        target.push_back({text, caret, selAnchor});
        text = std::move(source.back().text);
        caret = source.back().caret;
        selAnchor = source.back().anchor;
        source.pop_back();
        clampOffsets();
        lastEditTime = nowTime;
        breakUndoCoalescing();
        return true;
    }
    bool undo(float nowTime = 0) { return restoreHistory(false, nowTime); }
    bool redo(float nowTime = 0) { return restoreHistory(true, nowTime); }

    void clear(float nowTime = 0.0f) {
        if (replaceRange(0, text.size(), {}, nowTime)) scrollX = 0;
    }

    void updateLayoutCache(MetalRenderer& renderer, float textOriginX, float textAreaW,
                           float fontSize, FontWeight weight) {
        lastTextOriginX = textOriginX;
        lastTextAreaW = std::max(1.0f, textAreaW);
        int wInt = (int)weight;
        // Cache the visible text, never the secret. Rebuild real UTF-8 byte
        // boundaries when the masked length is unchanged but characters differ.
        const std::string visible = displayText();
        if (cachedMeasureText == visible && std::fabs(cachedMeasureSize - fontSize) < 0.05f &&
            cachedMeasureWeight == wInt) {
            if (secureEntry_) {
                charBoundaries = {0};
                for (size_t p=0; p<text.size();) { p=nextChar(p); charBoundaries.push_back(p); }
            }
            return;
        }
        cachedMeasureText = visible;
        cachedMeasureSize = fontSize;
        cachedMeasureWeight = wInt;
        charBoundaries.clear();
        charXs.clear();
        charBoundaries.push_back(0);
        charXs.push_back(0.0f);
        size_t p = 0;
        while (p < text.size()) {
            p = nextChar(p);
            charBoundaries.push_back(p);
            size_t visibleEnd = secureEntry_ ? 3 * (charBoundaries.size()-1) : p;
            charXs.push_back(renderer.measureTextWidth(visible.substr(0, visibleEnd), fontSize, weight));
        }
    }

    float xAtByte(size_t bytePos) const {
        if (charBoundaries.empty() || charXs.empty()) return 0.0f;
        auto it = std::lower_bound(charBoundaries.begin(), charBoundaries.end(), bytePos);
        if (it == charBoundaries.end()) return charXs.back();
        size_t idx = (size_t)(it - charBoundaries.begin());
        return charXs[std::min(idx, charXs.size() - 1)];
    }

    size_t byteAtLocalX(float localX) const {
        if (charBoundaries.size() <= 1) return 0;
        if (localX <= 0.0f) return 0;
        for (size_t i = 0; i + 1 < charXs.size(); ++i) {
            float mid = (charXs[i] + charXs[i + 1]) * 0.5f;
            if (localX < mid) return charBoundaries[i];
        }
        return charBoundaries.back();
    }

    void handleMouseDown(float mouseX, int clickCount, bool shiftHeld, float nowTime) {
        pressShine = {};
        if (!isSelectable) return;
        clampOffsets();
        float localX = mouseX - lastTextOriginX + scrollX;
        size_t pos = std::min(text.size(), byteAtLocalX(localX));
        if (clickCount >= 3) {
            selectAll(nowTime);
            mouseSelecting = false;
        } else if (clickCount == 2) {
            selectWordAt(pos);
            mouseSelecting = false;
        } else {
            caret = pos;
            if (!shiftHeld) selAnchor = pos;
            mouseSelecting = true;
        }
        lastEditTime = nowTime;
        typingBurst = false;
    }

    void handleMouseDrag(float mouseX, float nowTime) {
        if (!mouseSelecting) return;
        if (!isSelectable) return;
        clampOffsets();
        float localX = mouseX - lastTextOriginX + scrollX;
        caret = std::min(text.size(), byteAtLocalX(localX));
        lastEditTime = nowTime;
    }

    void handleMouseUp() {
        pressShine = {};
        mouseSelecting = false;
    }

    static std::string filterPrintableUTF8(const std::string& raw, bool replaceNewlinesWithSpace, bool preserveNewlines = false) {
        std::string out;
        out.reserve(raw.size());
        size_t i = 0;
        while (i < raw.size()) {
            unsigned char b0 = (unsigned char)raw[i];
            if (b0 < 0x80) {
                if (b0 == '\r' || b0 == '\n') {
                    if (preserveNewlines) out.push_back('\n');
                    else if (replaceNewlinesWithSpace) out.push_back(' ');
                    if (b0 == '\r' && i + 1 < raw.size() && raw[i + 1] == '\n') ++i;
                } else if (b0 >= 0x20 && b0 != 0x7F) {
                    out.push_back((char)b0);
                }
                ++i;
            } else {
                size_t len = 1;
                uint32_t cp = 0;
                if ((b0 & 0xE0) == 0xC0 && i + 1 < raw.size()) {
                    len = 2;
                    cp = ((b0 & 0x1F) << 6) | ((unsigned char)raw[i + 1] & 0x3F);
                } else if ((b0 & 0xF0) == 0xE0 && i + 2 < raw.size()) {
                    len = 3;
                    cp = ((b0 & 0x0F) << 12) | (((unsigned char)raw[i + 1] & 0x3F) << 6) |
                         ((unsigned char)raw[i + 2] & 0x3F);
                } else if ((b0 & 0xF8) == 0xF0 && i + 3 < raw.size()) {
                    len = 4;
                    cp = ((b0 & 0x07) << 18) | (((unsigned char)raw[i + 1] & 0x3F) << 12) |
                         (((unsigned char)raw[i + 2] & 0x3F) << 6) | ((unsigned char)raw[i + 3] & 0x3F);
                }
                // Reject malformed sequences, surrogate code points and overlong encodings.
                bool valid = len > 1 && cp <= 0x10ffff && !(cp >= 0xd800 && cp <= 0xdfff) &&
                             cp >= (len == 2 ? 0x80u : len == 3 ? 0x800u : 0x10000u);
                for (size_t j = 1; j < len && valid; ++j)
                    valid = (raw[i + j] & 0xc0) == 0x80;
                if (!valid) { ++i; continue; }
                // Filter out macOS NSEvent function-key private-use codepoints (U+F700..U+F8FF)
                if (!(cp >= 0xF700 && cp <= 0xF8FF)) {
                    out.append(raw, i, len);
                }
                i += len;
            }
        }
        return out;
    }

    TextEditAction handleKey(const InputEvent& ev, float nowTime) {
        if (!isSelectable) return TextEditAction::None;
        clampOffsets();
        char low = (ev.ch >= 'A' && ev.ch <= 'Z') ? (char)(ev.ch - 'A' + 'a') : ev.ch;

        if (ev.keyCode == 53) { // Escape
            typingBurst = false;
            return TextEditAction::Cancelled;
        }
        if (ev.keyCode == 36 || ev.keyCode == 76) { // Return / Enter
            typingBurst = false;
            return TextEditAction::Submitted;
        }

        // Standard primary editing shortcuts (Cmd on macOS, Ctrl or Cmd on Windows/Linux)
#if defined(__APPLE__)
        const bool primaryMod = ev.cmd && !ev.ctrl;
        const bool wordMod    = ev.alt || ev.ctrl;
        const bool lineMod    = ev.cmd;
#else
        const bool primaryMod = (ev.ctrl || ev.cmd) && !ev.alt;
        const bool wordMod    = ev.ctrl || ev.alt;
        const bool lineMod    = ev.cmd;
#endif
        if (primaryMod) {
            if (low == 'a' && !ev.alt) {
                selectAll(nowTime);
                return TextEditAction::Handled;
            }
            if (low == 'c' && !ev.alt) {
                if (!secureEntry_ && hasSelection()) setClipboardText(selectedText());
                return TextEditAction::Handled;
            }
            if (low == 'x' && !ev.alt) {
                if (secureEntry_) return TextEditAction::Handled;
                auto cut = selectedText();
                if (!cut.empty() && replaceRange(selMin(), selMax(), {}, nowTime)) setClipboardText(cut);
                return TextEditAction::Handled;
            }
            if (low == 'v' && !ev.alt) {
                if (canEdit()) replaceRange(selMin(), selMax(), getClipboardText(), nowTime);
                return TextEditAction::Handled;
            }
            if (!ev.alt && (low == 'z' || (low == 'y' && !ev.shift))) {
                restoreHistory(low == 'y' || ev.shift, nowTime);
                return TextEditAction::Handled;
            }
        }

        // Cursor & selection movement: Left(123), Right(124), Down(125), Up(126), Home(115), End(119)
        auto moveTo = [&](size_t target, bool extend) {
            caret = std::min(target, text.size());
            if (!extend) selAnchor = caret;
            lastEditTime = nowTime;
            typingBurst = false;
        };

        if (ev.keyCode == 123) { // Left Arrow
            if (lineMod)                        moveTo(0, ev.shift);
            else if (wordMod)                   moveTo(prevWord(caret), ev.shift);
            else if (!ev.shift && hasSelection()) moveTo(selMin(), false);
            else                                moveTo(prevChar(caret), ev.shift);
            return TextEditAction::Handled;
        }
        if (ev.keyCode == 124) { // Right Arrow
            if (lineMod)                        moveTo(text.size(), ev.shift);
            else if (wordMod)                   moveTo(nextWord(caret), ev.shift);
            else if (!ev.shift && hasSelection()) moveTo(selMax(), false);
            else                                moveTo(nextChar(caret), ev.shift);
            return TextEditAction::Handled;
        }
        if (ev.keyCode == 126 || ev.keyCode == 115) { // Up Arrow / Home -> start of line
            moveTo(0, ev.shift);
            return TextEditAction::Handled;
        }
        if (ev.keyCode == 125 || ev.keyCode == 119) { // Down Arrow / End -> end of line
            moveTo(text.size(), ev.shift);
            return TextEditAction::Handled;
        }

#if defined(__APPLE__)
        // Standard macOS Cocoa/Emacs Ctrl bindings (on Windows/Linux Ctrl+A/C/X/V/Z are primary shortcuts above)
        if (ev.ctrl && !ev.cmd && !ev.alt) {
            if (low == 'a') { moveTo(0, ev.shift); return TextEditAction::Handled; }
            if (low == 'e') { moveTo(text.size(), ev.shift); return TextEditAction::Handled; }
            if (low == 'b') { moveTo(prevChar(caret), ev.shift); return TextEditAction::Handled; }
            if (low == 'f') { moveTo(nextChar(caret), ev.shift); return TextEditAction::Handled; }
            if (low == 'k') {
                auto cut = text.substr(caret);
                if (replaceRange(caret, text.size(), {}, nowTime)) setClipboardText(cut);
                return TextEditAction::Handled;
            }
            if (low == 'u' || low == 'w') {
                replaceRange(low == 'u' ? 0 : prevWord(caret), caret, {}, nowTime);
                return TextEditAction::Handled;
            }
            if (low == 'h' || low == 'd' ||
                ev.keyCode == KeyCode::Backspace || ev.keyCode == KeyCode::ForwardDelete) {
                // Fall through to backspace / forward delete below
            } else {
                return TextEditAction::None;
            }
        }
#endif

        bool backward = ev.keyCode == KeyCode::Backspace || (ev.ctrl && !ev.cmd && low == 'h');
        bool forward = ev.keyCode == KeyCode::ForwardDelete || (ev.ctrl && !ev.cmd && low == 'd');
        if (backward || forward) {
            size_t first = selMin(), last = selMax();
            if (!hasSelection()) {
                if (backward) first = lineMod ? 0 : wordMod ? prevWord(caret) : prevChar(caret);
                else last = lineMod ? text.size() : wordMod ? nextWord(caret) : nextChar(caret);
            }
            replaceRange(first, last, {}, nowTime);
            return TextEditAction::Handled;
        }

        // Printable text insertion
        if (!ev.cmd && !ev.ctrl) {
            std::string raw = !ev.text.empty() ? ev.text : (ev.ch ? std::string(1, ev.ch) : std::string{});
            std::string ins = filterPrintableUTF8(raw, false, allowsNewlines && !secureEntry_);
            if (!ins.empty()) {
                replaceRange(selMin(), selMax(), std::move(ins), nowTime, true);
                return TextEditAction::Handled;
            }
        }
        return TextEditAction::None;
    }
};

// Internal helper rendering scrollable text, Apple Blue selection highlight, and blinking caret
inline void drawEditableTextContent(const ElementContext& ctx, DrawList& out, MetalRenderer& renderer,
                                    const ThemeColors& tc, const Rect& r, TextEditState& state,
                                    const std::string& placeholder, bool focused,
                                    float textOriginX, float fontSize, FontWeight valueWeight,
                                    Vec4 valueCol, Vec4 placeholderCol, Vec4 innerClip, int tier,
                                    bool overlay, const Vec4* selectionColor = nullptr,
                                    const Vec4* caretColor = nullptr) {
    state.clampOffsets();
    float fontScale = ctx.custom ? clampf(ctx.custom->theme.fontScale, .5f, 2.5f) : 1.f;
    state.updateLayoutCache(renderer, textOriginX, innerClip.z, fontSize * fontScale, valueWeight);

    float totalW = state.charXs.empty() ? 0.0f : state.charXs.back();
    float viewW = std::max(8.0f, innerClip.z - 4.0f);
    if (focused) {
        float caretLocal = state.xAtByte(state.caret);
        if (caretLocal - state.scrollX > viewW) state.scrollX = caretLocal - viewW;
        if (caretLocal - state.scrollX < 0.0f)  state.scrollX = caretLocal;
    }
    state.scrollX = clampf(state.scrollX, 0.0f, std::max(0.0f, totalW - viewW));

    auto& dstRects = overlay ? out.uiOverlayRects : out.uiMainRects;
    auto alignment = state.empty() && state.centersPlaceholder && !focused
                   ? TextEditState::Alignment::Center : state.alignment;
    float factor = alignment == TextEditState::Alignment::Center ? .5f :
                   alignment == TextEditState::Alignment::Right ? 1.f : 0.f;
    state.lastTextOriginX += factor * std::max(0.f, viewW - totalW);
    float drawX = state.lastTextOriginX - state.scrollX;

    // Selection highlight behind text (exact translucent Apple Blue)
    if (focused && state.isSelectable && state.hasSelection()) {
        float x0 = drawX + state.xAtByte(state.selMin());
        float x1 = drawX + state.xAtByte(state.selMax());
        float selH = clampf(r.h - 10.0f, 15.0f, 20.0f);
        Vec4 selCol = Vec4::rgba(tc.accentBlue.x, tc.accentBlue.y, tc.accentBlue.z,
                                 ctx.darkMode ? 0.44f : 0.26f);
        if (selectionColor) selCol = *selectionColor;
        dstRects.push_back(makeRectCmd(ctx, {x0 - 1.0f, r.center().y - selH * 0.5f,
                                             std::max(3.0f, x1 - x0 + 2.0f), selH},
                                       selectionColor ? 0.f : 4.f, selCol, {}, 0.0f, {}, 0.0f, 0.0f, innerClip));
    }

    putTextCmd(ctx, out, state.text.empty() ? placeholder : state.displayText(),
               drawX, r.center().y, fontSize,
               state.text.empty() ? FontWeight::Regular : valueWeight,
               state.text.empty() ? placeholderCol : valueCol,
               state.empty() ? int(alignment) : 0, tier, innerClip);

    // Caret (solid immediately after key/mouse edit, then crisp macOS blink; hidden while selection active)
    if (focused && state.canEdit() && !state.hasSelection()) {
        float sinceEdit = ctx.time - state.lastEditTime;
        bool visible = (sinceEdit >= 0.0f && sinceEdit < 0.55f) || (std::fmod(std::max(0.0f, sinceEdit), 1.0f) < 0.55f);
        if (visible) {
            float caretH = clampf(r.h - 12.0f, 13.0f, 18.0f);
            float caretX = drawX + state.xAtByte(state.caret);
            caretX = clampf(caretX, innerClip.x, innerClip.x + innerClip.z - 2.0f);
            dstRects.push_back(makeRectCmd(ctx, {caretX, r.center().y - caretH * 0.5f, 2.0f, caretH},
                                           1.0f, caretColor ? *caretColor : tc.accentBlue, {}, 0.0f, {}, 0.0f, 0.0f, innerClip));
        }
    }
}

// --- Toolbar Liquid Glass Search Bar (XL 36pt capsule, HDR touch shine, full TextEditState editing) ---
inline Rect drawGlassSearchBar(const ElementContext& ctx, DrawList& out, MetalRenderer& renderer,
                               const ThemeColors& tc, const Rect& r, TextEditState& state,
                               bool focused, float focusAmt, const std::string& placeholder = "Search",
                               bool overlay = true, const SearchBarConfig* cfg = nullptr,
                               float hoverAmt = -1.0f, float pressAmt = -1.0f, float scale = -1.0f) {
    if (!cfg && ctx.custom) cfg = &ctx.custom->searchBar;
    if ((cfg && !cfg->visible) || r.w <= 0 || r.h <= 0) return {};
    float cr = (cfg && cfg->cornerRadius >= 0.0f) ? resolveCornerRadius(cfg->cornerRadius, r.h) : (r.h * 0.5f);
    float fontSize = cfg ? cfg->fontSize : 13.5f;
    std::string icon = cfg ? cfg->icon : "sf:magnifyingglass";
    std::string ph = (cfg && !cfg->placeholder.empty()) ? cfg->placeholder : placeholder;
    bool inBar = r.contains(ctx.mouse);
    float effHover = (hoverAmt >= 0.0f) ? clampf(hoverAmt, 0.0f, 1.0f) : (inBar ? 1.0f : 0.0f);
    float effPress = state.fieldPress(ctx, r, pressAmt);
    float effScale = (scale > 0.0f) ? scale
                                    : ((effPress > 0.01f) ? lerpf(1.0f, 1.032f, effPress)
                                                          : lerpf(1.0f, 1.012f, effHover));
    auto variant = cfg ? cfg->glass.variant.value_or(GlassVariant::ControlPill) : GlassVariant::ControlPill;
    if (cfg && cfg->glass.effectIsInteractive == false) effScale = 1;
    GlassCmdGPU g = makeGlassCmd(ctx, r, cr, variant, {}, {},
                                 effHover, effPress, clampf(focusAmt, 0.0f, 1.0f), effScale);
    if (effPress > 0) state.pressShine.apply(g, r);
    g.shadowOffsetY = 0.f;
    g.shadowBlur = 0.f;
    g.shadowAlpha = 0.f;
    if (cfg) applyGlassOverride(g, cfg->glass, variant == GlassVariant::LensKnob && ctx.windowActive);
    if (cfg && cfg->focusRingWidth <= 0) g.focusAmount = 0;
    if (cfg && cfg->focusRingColor && cfg->focusRingWidth > 0 && focusAmt > 0) {
        g.focusAmount = 0;
        Vec4 color = *cfg->focusRingColor;
        color.w *= clampf(focusAmt, 0, 1);
        float width = cfg->focusRingWidth;
        (overlay ? out.uiOverlayRects : out.uiMainRects).push_back(
            makeRectCmd(ctx, r.inset(-width), g.shapes[0].radius + width, {}, color, width));
    }
    if (overlay) out.glassOverlay.push_back(g);
    else         out.glassMain.push_back(g);

    int tier = overlay ? 2 : 1;
    Vec4 icCol = (cfg && cfg->iconColor) ? *cfg->iconColor : tc.textSecondary;
    Vec4 phCol = (cfg && cfg->placeholderColor) ? *cfg->placeholderColor : tc.textSecondary;
    Vec4 txCol = (cfg && cfg->textColor) ? *cfg->textColor : tc.textPrimary;
    float leading = cfg ? std::max(0.f, cfg->leadingInset) : 0.f;
    float trailing = cfg ? std::max(0.f, cfg->trailingInset) : 0.f;
    float textOriginX = r.x + leading + (icon.empty() ? 12.f : 33.f);
    bool showClear = state.canEdit() && (!cfg || cfg->showClearButton) && !state.text.empty() && r.right() - trailing - textOriginX >= 38;
    float rightPad = showClear ? 31.f : 12.f;
    if (textOriginX + rightPad >= r.right() - trailing) return {};
    Vec4 innerClip = {textOriginX - 2.0f, r.y, std::max(4.0f, r.right() - trailing - rightPad - (textOriginX - 2.0f)), r.h};

    if (!icon.empty()) putTextCmd(ctx, out, icon, r.x + leading + 19.0f, r.center().y, fontSize, FontWeight::Medium, icCol, 1, tier);
    drawEditableTextContent(ctx, out, renderer, tc, r, state, ph, focused,
                            textOriginX, fontSize, cfg ? cfg->fontWeight : FontWeight::Regular,
                            txCol, phCol, innerClip, tier, overlay,
                            cfg && cfg->selectionColor ? &*cfg->selectionColor : nullptr,
                            cfg && cfg->caretColor ? &*cfg->caretColor : nullptr);

    Rect clrR{};
    if (showClear) {
        clrR = {r.right() - trailing - 25.0f, r.center().y - 9.0f, 18.0f, 18.0f};
        bool clrHov = clrR.inset(-3.0f).contains(ctx.mouse);
        auto& dst = overlay ? out.uiOverlayRects : out.uiMainRects;
        dst.push_back(makeRectCmd(ctx, clrR, 9.0f, clrHov ? tc.borderedClicked : tc.borderedIdle));
        putTextCmd(ctx, out, "×", clrR.center().x, clrR.center().y - 0.5f, 12.0f, FontWeight::Bold,
                   clrHov ? tc.textPrimary : tc.textSecondary, 1, tier);
    }
    return clrR;
}

// Backward-compatible string overload for drawGlassSearchBar
inline Rect drawGlassSearchBar(const ElementContext& ctx, DrawList& out, MetalRenderer& renderer,
                               const ThemeColors& tc, const Rect& r, const std::string& text,
                               bool focused, float focusAmt, const std::string& placeholder = "Search",
                               bool overlay = true, const SearchBarConfig* cfg = nullptr,
                               float hoverAmt = -1.0f, float pressAmt = -1.0f, float scale = -1.0f) {
    TextEditState tmp(text);
    return drawGlassSearchBar(ctx, out, renderer, tc, r, tmp, focused, focusAmt, placeholder,
                              overlay, cfg, hoverAmt, pressAmt, scale);
}

// --- Liquid Glass Text Field (frosted squircle glass well, HDR hover/touch shine,
//     dual-layer macOS 27 focus ring, full TextEditState selection/navigation, inline clear button) ---
inline Rect drawTextField(const ElementContext& ctx, DrawList& out, MetalRenderer& renderer,
                          const ThemeColors& tc, const Rect& r, TextEditState& state,
                          const std::string& placeholder, bool focused, Vec4 clip = {},
                          float focusAmt = -1.0f, float cornerRadius = -1.0f,
                          float hoverAmt = -1.0f, float pressAmt = -1.0f, float scale = -1.0f,
                          bool overlay = false, const std::string& leadingIcon = "",
                          const TextFieldConfig* cfg = nullptr) {
    if (r.w <= 0 || r.h <= 0) return {};
    if (!cfg && ctx.custom) cfg = &ctx.custom->controls.textField;
    float fa = (focusAmt >= 0.0f) ? clampf(focusAmt, 0.0f, 1.0f) : (focused ? 1.0f : 0.0f);
    float cr = (cornerRadius >= 0.0f) ? resolveCornerRadius(cornerRadius, r.h)
                                      : std::min(10.0f, r.h * 0.34f);

    if (cfg) cr = resolveCornerRadius(cfg->cornerRadius, r.h);
    bool inField = r.contains(ctx.mouse);
    float effHover = (hoverAmt >= 0.0f) ? clampf(hoverAmt, 0.0f, 1.0f) : (inField ? 1.0f : 0.0f);
    float effPress = state.fieldPress(ctx, r, pressAmt);
    float effScale = (scale > 0.0f) ? scale
                                    : ((effPress > 0.01f) ? lerpf(1.0f, 1.022f, effPress)
                                                          : lerpf(1.0f, 1.008f, effHover));

    if (!cfg || cfg->useGlassSurface) {
        auto variant = cfg ? cfg->glass.variant.value_or(GlassVariant::ControlPill) : GlassVariant::ControlPill;
        // Keep the focused outline, text and selection aligned with the input surface.
        if (cfg) effScale = 1.f;
        const float glassFocus = (cfg && !cfg->showFocusRing) ? 0.f : (cfg ? 0.f : fa);
        auto g = makeGlassCmd(ctx, r, cr, variant, {}, clip, effHover, effPress, glassFocus, effScale);
        if (effPress > 0) state.pressShine.apply(g, r);
        if (!cfg || !cfg->glass.variant) {
            g.refractionAmount = std::min(11.f, cr * .95f) * ctx.optRefract;
            g.refractionHeight = std::min(7.5f, cr * .65f) * ctx.optBevel;
            g.blurMix = clampf(.46f * ctx.optBlur, 0.f, 1.f);
            g.rimHighlightAmount = (ctx.darkMode ? .46f : .68f) * ctx.optRim;
            g.shadowOffsetY = 0.f;
            g.shadowBlur = 0.f;
            g.shadowAlpha = 0.f;
            g.fillColor = ctx.darkMode ? Vec4::rgba(.18f, .19f, .22f, lerpf(.46f, .62f, fa))
                                       : Vec4::rgba(1.f, 1.f, 1.f, lerpf(.62f, .84f, fa));
        } else {
            g.shadowOffsetY = 0.f;
            g.shadowBlur = 0.f;
            g.shadowAlpha = 0.f;
        }
        if (cfg) {
            if (cfg->fillColor) g.fillColor = *cfg->fillColor;
            applyGlassOverride(g, cfg->glass, variant == GlassVariant::LensKnob && ctx.windowActive);
            cr = g.shapes[0].radius;
        }
        (overlay ? out.glassOverlay : out.glassMain).push_back(g);
    }

    auto& dstRects = overlay ? out.uiOverlayRects : out.uiMainRects;
    int tier = overlay ? 2 : 1;

    // Subtle crisp hairline frame (transitions smoothly to inner Apple Blue focus accent)
    const float ringFa = (cfg && !cfg->showFocusRing) ? 0.f : fa;
    Vec4 idleBorder = ctx.darkMode ? Vec4::rgba(1.0f, 1.0f, 1.0f, lerpf(0.11f, 0.18f, effHover))
                                   : Vec4::rgba(0.0f, 0.0f, 0.0f, lerpf(0.09f, 0.15f, effHover));
    Vec4 focusBorder = Vec4::rgba(tc.accentBlue.x, tc.accentBlue.y, tc.accentBlue.z, 0.58f);
    Vec4 fill{};
    float width = 1.f;
    if (cfg) {
        if (!cfg->useGlassSurface) fill = cfg->fillColor.value_or(tc.fieldBg);
        idleBorder = cfg->borderColor.value_or(idleBorder);
        focusBorder = cfg->focusBorderColor.value_or(focusBorder);
        width = std::max(0.f, lerpf(cfg->borderWidth, cfg->focusBorderWidth, ringFa));
    }
    if (cfg && cfg->showFocusRing && cfg->focusHaloWidth > 0.f && ringFa > 0.01f) {
        Vec4 halo = cfg->focusHaloColor.value_or(Vec4::rgba(tc.accentBlue.x, tc.accentBlue.y, tc.accentBlue.z, 0.28f));
        halo.w *= ringFa;
        float hw = cfg->focusHaloWidth;
        dstRects.push_back(makeRectCmd(ctx, r.inset(-hw), cr + hw, {}, halo, hw, {}, 0.0f, 0.0f, clip));
    }
    dstRects.push_back(makeRectCmd(ctx, r, cr, fill, lerp4(idleBorder, focusBorder, ringFa), width,
                                   {}, 0.0f, 0.0f, clip));

    float leading = cfg ? std::max(0.f, cfg->leadingInset) : 0.f;
    float trailing = cfg ? std::max(0.f, cfg->trailingInset) : 0.f;
    bool showClear = state.canEdit() && (!cfg || cfg->showClearButton) && !state.text.empty() && r.w - leading - trailing >= 72;
    float leftPad = leading + (cfg ? std::max(0.f, cfg->padX) : 11.f) + (leadingIcon.empty() ? 0.f : 20.f);
    float rightPad = trailing + (cfg ? std::max(0.f, cfg->padX) : 10.f) + (showClear ? 19.f : 0.f);
    if (leftPad + rightPad >= r.w) return {};
    if (!leadingIcon.empty()) {
        Vec4 icCol = (focused && (!cfg || cfg->showFocusRing)) ? tc.accentBlue : tc.textSecondary;
        putTextCmd(ctx, out, leadingIcon, r.x + leading + 17.0f, r.center().y, 12.5f, FontWeight::Medium, icCol, 1, tier, clip);
    }

    // Intersect field inner clip with caller clip so long text stays neatly bounded
    Vec4 innerClip = {r.x + leftPad - 2.0f, r.y, std::max(4.0f, r.w - leftPad - rightPad + 2.0f), r.h};
    if (clip.z > 0.0f && clip.w > 0.0f) {
        float x0 = std::max(innerClip.x, clip.x);
        float y0 = std::max(innerClip.y, clip.y);
        float x1 = std::min(innerClip.x + innerClip.z, clip.x + clip.z);
        float y1 = std::min(innerClip.y + innerClip.w, clip.y + clip.w);
        innerClip = {x0, y0, std::max(1.0f, x1 - x0), std::max(1.0f, y1 - y0)};
    }

    float fontSize = (r.h <= 22.0f) ? 11.5f : 13.0f;
    drawEditableTextContent(ctx, out, renderer, tc, r, state, placeholder, focused,
                            r.x + leftPad, cfg ? cfg->fontSize : fontSize, cfg ? cfg->fontWeight : FontWeight::Medium,
                            cfg && cfg->textColor ? *cfg->textColor : tc.textPrimary,
                            cfg && cfg->placeholderColor ? *cfg->placeholderColor : tc.textTertiary,
                            innerClip, tier, overlay, cfg && cfg->selectionColor ? &*cfg->selectionColor : nullptr,
                            cfg && cfg->caretColor ? &*cfg->caretColor : nullptr);

    Rect clrR{};
    if (showClear) {
        float cs = std::min(16.0f, std::max(13.0f, r.h - 12.0f));
        clrR = {r.right() - trailing - cs - 7.0f, r.center().y - cs * 0.5f, cs, cs};
        bool clrHov = clrR.inset(-3.0f).contains(ctx.mouse);
        dstRects.push_back(makeRectCmd(ctx, clrR, cs * 0.5f, clrHov ? tc.borderedClicked : tc.borderedIdle,
                                       {}, 0.0f, {}, 0.0f, 0.0f, clip));
        putTextCmd(ctx, out, "×", clrR.center().x, clrR.center().y - 0.5f, 11.0f,
                   FontWeight::Bold, clrHov ? tc.textPrimary : tc.textSecondary, 1, tier, clip);
    }
    return clrR;
}

// Backward-compatible string overload for drawTextField
inline Rect drawTextField(const ElementContext& ctx, DrawList& out, MetalRenderer& renderer,
                          const ThemeColors& tc, const Rect& r, const std::string& text,
                          const std::string& placeholder, bool focused, Vec4 clip = {},
                          float focusAmt = -1.0f, float cornerRadius = -1.0f,
                          float hoverAmt = -1.0f, float pressAmt = -1.0f, float scale = -1.0f,
                          bool overlay = false, const std::string& leadingIcon = "",
                          const TextFieldConfig* cfg = nullptr) {
    TextEditState tmp(text);
    return drawTextField(ctx, out, renderer, tc, r, tmp, placeholder, focused, clip,
                         focusAmt, cornerRadius, hoverAmt, pressAmt, scale, overlay, leadingIcon, cfg);
}

// --- Checkbox & Radio Button ---
namespace detail {
inline float stepCheckboxAnim(float& progress, bool checked, float dt,
                              float duration = 0.14f, bool animate = true) {
    const float target = checked ? 1.f : 0.f;
    if (!animate || duration <= 0.001f || dt <= 0.f) {
        progress = target;
    } else {
        const float step = dt / duration;
        progress = progress < target ? std::min(target, progress + step)
                                     : std::max(target, progress - step);
    }
    return progress * progress * (3.f - 2.f * progress);
}

inline void drawChoice(const ElementContext& ctx, DrawList& out, const ThemeColors& tc,
                       float x, float y, bool checked, const std::string& label, Vec4 clip,
                       const CheckboxRadioConfig* cfg, ControlState state, bool mixed, bool radio, bool overlay,
                       float checkProgress = -1.f) {
    if (!cfg && ctx.custom) cfg = &ctx.custom->controls.checkboxRadio;
    const CheckboxRadioConfig defaults;
    const auto& style = cfg ? *cfg : defaults;
    float size = style.size;
    if (size <= 0) return;
    Rect box{x, y, size, size};
    bool on = checked || mixed;
    float t = checkProgress >= 0.f ? clampf(checkProgress, 0.f, 1.f) : (on ? 1.f : 0.f);
    Vec4 defaultUnchecked = ctx.darkMode ? Vec4::rgba(1, 1, 1, .10f) : Vec4::rgba(0, 0, 0, .055f);
    Vec4 defaultBorder = ctx.darkMode ? Vec4::rgba(1, 1, 1, .28f) : Vec4::rgba(0, 0, 0, .26f);
    Vec4 uncheckedFill = style.uncheckedColor.value_or(defaultUnchecked);
    Vec4 checkedFill = style.checkedColor.value_or(tc.accentBlue);
    Vec4 fill = lerp4(uncheckedFill, checkedFill, t);
    Vec4 border = style.borderColor.value_or(defaultBorder);
    border.w *= (1.f - t);
    Vec4 glyph = style.glyphColor.value_or(Vec4::hex(0xffffff));
    auto text = style.labelColor.value_or(tc.textPrimary);
    if (!state.enabled) { fill.w *= .5f; border.w *= .5f; glyph.w *= .5f; text.w *= .42f; }
    else if (state.pressed) fill = lerp4(fill, on ? tc.accentBlueClicked : tc.borderedClicked, .45f);
    float radius = radio ? size * .5f : resolveCornerRadius(style.checkboxRadius, size);
    auto& rects = overlay ? out.uiOverlayRects : out.uiMainRects;
    if (ctx.showButtonFocusRings && state.enabled && state.focused)
        rects.push_back(makeRectCmd(ctx, box.inset(-2), radius + 2, {}, tc.focusRing, 2, {}, 0, 0, clip));
    rects.push_back(makeRectCmd(ctx, box, radius, fill, border, border.w > .005f ? 1.f : 0.f, {}, 0, 0, clip));
    if (t > .08f) {
        float gAlpha = clampf((t - .08f) / .84f, 0.f, 1.f);
        float gScale = lerpf(.55f, 1.f, gAlpha);
        if (radio) {
            float dot = (size * 6.f / 16.f) * gScale;
            Vec4 dotCol = glyph; dotCol.w *= gAlpha;
            rects.push_back(makeRectCmd(ctx, {box.center().x - dot * .5f, box.center().y - dot * .5f, dot, dot},
                                        dot * .5f, dotCol, {}, 0, {}, 0, 0, clip));
        } else {
            Vec4 gCol = glyph; gCol.w *= gAlpha;
            putTextCmd(ctx, out, mixed ? "−" : "✓", box.center().x, box.center().y, size * 11 / 16,
                       FontWeight::Bold, gCol, 1, overlay ? 2 : 1, clip, gScale);
        }
    }
    putTextCmd(ctx, out, label, box.right() + style.labelGap, box.center().y,
               style.labelFontSize, FontWeight::Regular, text, 0, overlay ? 2 : 1, clip);
}

} // namespace detail

inline float stepCheckboxAnim(float& progress, bool checked, float dt,
                              float duration = 0.14f, bool animate = true) {
    return detail::stepCheckboxAnim(progress, checked, dt, duration, animate);
}

inline void drawCheckbox(const ElementContext& ctx, DrawList& out, const ThemeColors& tc,
                         float x, float y, bool checked, const std::string& label, Vec4 clip = {},
                         const CheckboxRadioConfig* cfg = nullptr, ControlState state = {}, bool mixed = false,
                         bool overlay = false, float checkProgress = -1.f) {
    detail::drawChoice(ctx, out, tc, x, y, checked, label, clip, cfg, state, mixed, false, overlay, checkProgress);
}

inline void drawRadioButton(const ElementContext& ctx, DrawList& out, const ThemeColors& tc,
                            float x, float y, bool selected, const std::string& label, Vec4 clip = {},
                            const CheckboxRadioConfig* cfg = nullptr, ControlState state = {}, bool overlay = false) {
    detail::drawChoice(ctx, out, tc, x, y, selected, label, clip, cfg, state, false, true, overlay);
}

// --- Multi-Shape SDF Liquid Morphing Container (NSGlassEffectContainerView) ---
inline void drawMorphContainer(const ElementContext& ctx, DrawList& out,
                               const std::vector<GlassShapeGPU>& shapes, float mergeSmoothness,
                               GlassVariant variant, Vec4 tint = {}, Vec4 clip = {}) {
    for (size_t first = 0; first < shapes.size(); first += kMaxShapesPerGroup) {
        const auto& s = shapes[first];
        auto cmd = makeGlassCmd(ctx, {s.cx - s.hx, s.cy - s.hy, 2*s.hx, 2*s.hy},
                                s.radius, variant, tint, clip);
        cmd.shapeCount = uint32_t(std::min<size_t>(shapes.size() - first, kMaxShapesPerGroup));
        cmd.mergeSmoothness = mergeSmoothness;
        std::copy_n(shapes.begin() + first, cmd.shapeCount, cmd.shapes);
        out.glassMain.push_back(cmd);
    }
}

// --- Liquid Glass Pop-up Menu (aligned directly OVER Pop-up button, 24pt rows, 14/9pt concentric) ---
inline Rect computePopUpMenuRect(const Rect& popBtn, int itemCount, int selectedIdx,
                                 float vpH, float menuW = 214.0f, float topMinY = 58.0f) {
    float rowH = 24.0f;
    float padM = 5.0f;
    float menuH = padM * 2.0f + std::max(1, itemCount) * rowH;
    int sel = std::clamp(selectedIdx, 0, std::max(0, itemCount - 1));
    float menuY = clampf(popBtn.y - padM - sel * rowH, topMinY, std::max(topMinY, vpH - menuH - 12.0f));
    return {popBtn.x - 10.0f, menuY, std::max(menuW, popBtn.w + 18.0f), menuH};
}

// Context menus and beaked popovers share one shadow profile.
// Keep explicit global overrides and scale the footprint with the reveal.
inline void applyMenuShadow(const ElementContext& ctx, GlassCmdGPU& cmd, float scale = 1.f) {
    const auto* style = ctx.custom ? &ctx.custom->globalGlass : nullptr;
    if (!style || !style->shadowAlpha) cmd.shadowAlpha = clampf(cmd.shadowAlpha * (ctx.darkMode ? 1.15f : 1.75f), 0.f, 1.f);
    if (!style || !style->shadowBlur) cmd.shadowBlur = 32.f;
    if (!style || !style->shadowOffsetY) cmd.shadowOffsetY = 9.f;
    cmd.shadowBlur *= scale;
    cmd.shadowOffsetY *= scale;
}

inline void drawGlassMenu(const ElementContext& ctx, DrawList& out, const ThemeColors& tc,
                          const Rect& mR, const std::vector<std::string>& labels,
                          const std::vector<std::string>& shortcuts,
                          int selectedIdx, int hoveredIdx) {
    auto menu = makeGlassCmd(ctx, mR, 14.0f, GlassVariant::Menu);
    menu.menuSurface = 1;
    applyMenuShadow(ctx, menu);
    DrawList::ScopedOverlayGroup menuScope(out, DrawList::OverlayLayer::Menu);
    out.glassOverlay.push_back(menu);
    float padM = 5.0f;
    float rowH = labels.empty() ? 24.0f : (mR.h - padM * 2.0f) / (float)labels.size();
    int act = (hoveredIdx >= 0) ? hoveredIdx : selectedIdx;
    for (int i = 0; i < (int)labels.size(); ++i) {
        Rect ir = {mR.x + padM, mR.y + padM + i * rowH, mR.w - padM * 2.0f, rowH};
        bool hi = (i == act);
        if (hi) out.uiOverlayRects.push_back(makeRectCmd(ctx, ir, 9.0f, tc.accentBlue)); // concentric: 14 - 5 = 9pt
        Vec4 tCol = hi ? Vec4::rgba(1, 1, 1, 1) : tc.textPrimary;
        Vec4 kCol = hi ? Vec4::rgba(1, 1, 1, 0.82f) : tc.textTertiary;
        if (selectedIdx == i) putTextCmd(ctx, out, "✓", ir.x + 11.0f, ir.center().y, 11.5f, FontWeight::Bold, tCol, 1, 2);
        putTextCmd(ctx, out, labels[i], ir.x + 22.0f, ir.center().y, 13.0f, FontWeight::Regular, tCol, 0, 2);
        if (i < (int)shortcuts.size() && !shortcuts[i].empty()) {
            putTextCmd(ctx, out, shortcuts[i], ir.right() - 8.0f, ir.center().y, 11.5f, FontWeight::Regular, kCol, 2, 2);
        }
    }
}

// --- Native macOS 27 NSPopover Spring & Anchor-Scaled Transform ---
inline void stepPopoverSpring(Spring1D& anim, bool open, float dt) {
    if (dt <= 0.0f) return;
    // Starts at the beak tip and grows through full size with subtle overshoot on open
    // (0.31s / 0.74 damping), and retracts smoothly back into the beak on close (0.32s / 0.89).
    anim.target = open ? 1.0f : 0.0f;
    anim.response = open ? 0.31f : 0.32f;
    anim.dampingRatio = open ? 0.74f : 0.89f;
    int steps = std::clamp(int(std::ceil(dt * 240.0f)), 1, 12);
    float sub = dt / float(steps);
    for (int i = 0; i < steps; ++i)
        anim.step(sub);
}

struct PopoverTransform {
    Vec2 anchor{};
    float scale = 1.0f;
    float opacity = 1.0f;

    Vec2 pt(float px, float py) const {
        return {anchor.x + (px - anchor.x) * scale, anchor.y + (py - anchor.y) * scale};
    }
    Rect rect(const Rect& r) const {
        Vec2 tl = pt(r.x, r.y);
        return {tl.x, tl.y, r.w * scale, r.h * scale};
    }
    Vec4 fade(const Vec4& c) const {
        return {c.x, c.y, c.z, c.w * opacity};
    }
    Vec4 clip(const Vec4& c) const {
        if (c.z <= 0.0f || c.w <= 0.0f) return c;
        Rect r = rect({c.x, c.y, c.z, c.w});
        return {r.x, r.y, r.w, r.h};
    }
};

inline PopoverTransform makePopoverTransform(Vec2 anchor, float animT, float initialScale = 0.62f) {
    return {anchor, lerpf(initialScale, 1.0f, animT), clampf(animT * 1.45f, 0.0f, 1.0f)};
}

// --- Liquid Glass SDF-Beak Popover ---
inline PopoverTransform drawGlassPopoverFrame(const ElementContext& ctx, DrawList& out,
                                              const Rect& box, Vec2 anchor, float animT,
                                              float initialScale = 0.62f, GlassVariant variant = GlassVariant::Menu) {
    const bool downward = anchor.y > box.center().y;
    const float minBeakX = box.x + std::min(26.f, box.w * 0.5f);
    const float maxBeakX = box.right() - std::min(26.f, box.w * 0.5f);
    const float beakX = clampf(anchor.x, minBeakX, maxBeakX);
    PopoverTransform xf = makePopoverTransform({beakX, anchor.y}, animT, initialScale);
    if (animT <= 0.02f) return xf;
    Rect pR = xf.rect(box);
    GlassCmdGPU pc = makeGlassCmd(ctx, pR, 23.5f * xf.scale, variant);
    applyMenuShadow(ctx, pc, xf.scale);
    pc.transparency = 1.0f - xf.opacity;
    pc.shapeCount = 2;
    pc.mergeSmoothness = 9.0f * xf.scale;
    Vec2 beak = xf.pt(beakX, downward ? (box.bottom() + 2.0f) : (box.y - 2.0f));
    pc.shapes[1] = {beak.x, beak.y, 12.5f * xf.scale, 10.0f * xf.scale, downward ? -2.0f : -1.0f, 1.0f, 1.0f, 1.0f};
    out.beginOverlayGroup(DrawList::OverlayLayer::Popover);
    out.glassOverlay.push_back(pc);
    return xf;
}

// --- Soft Scroll-Under-Toolbar Edge Blur (macOS 26/27 NSScrollEdgeEffect) ---
// Renders a full-width blurred toolbar band that dissolves smoothly over `edgeHeight`
// with a C2 quintic falloff so scrolled content flows seamlessly under floating toolbar pills.
inline void drawScrollEdgeEffect(const ElementContext& ctx, DrawList& out, Rect frame,
                                 float edgeHeight = 22.0f, Vec4 tint = {}, float blurMix = 0.90f,
                                 float opacity = 1.0f) {
    opacity = clampf(opacity, 0.0f, 1.0f);
    if (frame.w <= 0.f || frame.h <= 0.f || opacity <= 0.002f) return;
    float effEdge = edgeHeight > 0.5f ? std::min(frame.h, std::max(6.0f, edgeHeight)) : 0.f;
    GlassCmdGPU cmd = makeGlassCmd(ctx, frame, effEdge, GlassVariant::Regular);
    cmd.refractionHeight = 0.0f; // Activates Frosted Top Bar / Soft Scroll Edge shader mode
    cmd.refractionAmount = 0.0f;
    cmd.shapes[0].radius = effEdge;
    cmd.blurMix = clampf(blurMix * ctx.optBlur, 0.0f, 1.0f);
    cmd.saturation = ctx.darkMode ? 1.12f : 1.14f;
    cmd.faceWhite = 1.0f;
    cmd.faceBlack = 0.0f;
    cmd.rimHighlightAmount = 0.0f;
    cmd.shadowAlpha = 0.0f;
    cmd.bleedAmount = 0.0f;
    cmd.fillColor = tint;
    cmd.transparency = 1.0f - opacity;
    out.glassMain.push_back(cmd);
}

// --- Canonical Sidebar Surface (macOS 27 Edge-to-Edge Docked & macOS 26 Full-Height Floating) ---
// Respects SidebarConfig insets, side (Left/Right), corner radius, divider, and surfaceGlass override.
inline Rect drawSidebarSurface(const ElementContext& ctx, DrawList& out, const ThemeColors& tc,
                               float width, float visibleT, bool floating, float windowCornerRadius = 26.0f,
                               const SidebarConfig* cfg = nullptr) {
    if (visibleT <= 0.01f) return {0, 0, 0, 0};
    bool rightSide = (cfg && cfg->side == SidebarConfig::Side::Right);
    if (!floating) {
        float visW = width * visibleT;
        float sbX = rightSide ? (ctx.vpW - visW) : (-width * (1.0f - visibleT));
        Rect sbR = {sbX, 0.0f, width, ctx.vpH};
        Vec4 sbClip = rightSide ? Vec4{ctx.vpW - visW, 0.0f, visW, ctx.vpH}
                                : Vec4{0.0f, 0.0f, visW, ctx.vpH};
        float r = (cfg && cfg->dockedCornerRadius) ? *cfg->dockedCornerRadius : 0.0f;
        GlassCmdGPU sbGlass = makeGlassCmd(ctx, sbR, r, GlassVariant::Menu, {}, sbClip);
        sbGlass.refractionAmount = 0.0f;
        sbGlass.blurMix = 1.0f;
        sbGlass.fillColor = tc.sidebarBg;
        sbGlass.shadowAlpha = 0.0f;
        sbGlass.rimHighlightAmount = 0.0f;
        if (cfg) {
            const auto& style = cfg->surfaceGlass;
            if (style.variant) sbGlass = makeGlassCmd(ctx, sbR, r, *style.variant, {}, sbClip);
            applyGlassOverride(sbGlass, style, ctx.windowActive && style.variant == GlassVariant::LensKnob);
        }
        out.glassChrome.push_back(sbGlass);
        Vec4 divCol = (cfg && cfg->dividerColor) ? *cfg->dividerColor : tc.separator;
        float divW = cfg ? cfg->dividerWidth : 0.5f;
        float divX = rightSide ? sbR.x : (sbR.right() - divW);
        out.uiOverlayRects.push_back(makeRectCmd(ctx, {divX, 0.0f, divW, ctx.vpH}, 0.0f, divCol, {}, 0.0f, {}, 0.0f, 0.0f, sbClip));
        return sbR;
    }
    // macOS 26 Floating Liquid Glass Sidebar (matched to native Finder floating sidebar):
    // 10pt inset, 18pt concentric corners, delicate translucent off-white/smoked frost, whisper-soft shadow.
    float fInsetL = (cfg && cfg->insetLeft)   ? *cfg->insetLeft   : 10.0f;
    float fInsetR = (cfg && cfg->insetRight)  ? *cfg->insetRight  : 10.0f;
    float fInsetT = (cfg && cfg->insetTop)    ? *cfg->insetTop    : 10.0f;
    float fInsetB = (cfg && cfg->insetBottom) ? *cfg->insetBottom : 10.0f;
    float slide = (width + (rightSide ? fInsetR : fInsetL) + 20.0f) * (1.0f - visibleT);
    float sbX = rightSide ? (ctx.vpW - fInsetR - width + slide) : (fInsetL - slide);
    Rect sbR = {sbX, fInsetT, width, std::max(80.0f, ctx.vpH - fInsetT - fInsetB)};
    float cr = std::max(18.0f, concentricRadius(windowCornerRadius, std::min(fInsetL, fInsetT), 16.0f));
    GlassCmdGPU sbGlass = makeGlassCmd(ctx, sbR, cr, GlassVariant::Regular);
    sbGlass.refractionAmount   = 14.0f;
    sbGlass.refractionHeight   = 12.0f;
    sbGlass.blurMix            = 0.96f;
    sbGlass.saturation         = ctx.darkMode ? 1.18f : 1.08f;
    sbGlass.faceBlack          = ctx.darkMode ? 0.04f : 0.16f;
    sbGlass.rimHighlightAmount = ctx.darkMode ? 0.42f : 0.48f;
    sbGlass.fillColor          = ctx.darkMode ? Vec4::rgba(0.155f, 0.160f, 0.175f, 0.86f)
                                              : Vec4::rgba(0.968f, 0.970f, 0.976f, 0.86f);
    sbGlass.shadowOffsetY      = 4.0f;
    sbGlass.shadowBlur         = 22.0f;
    sbGlass.shadowAlpha        = ctx.darkMode ? 0.36f : 0.09f;
    sbGlass.bleedAmount        = -1.0f; // suppress harsh outer dark ring; draw clean 0.6pt hairline below
    if (cfg) {
        const auto& style = cfg->surfaceGlass;
        if (style.variant) sbGlass = makeGlassCmd(ctx, sbR, cr, *style.variant);
        applyGlassOverride(sbGlass, style, ctx.windowActive && style.variant == GlassVariant::LensKnob);
        cr = sbGlass.shapes[0].radius;
    }
    out.glassOverlay.push_back(sbGlass);
    out.uiOverlayRects.push_back(makeRectCmd(ctx, sbR, cr, {},
                                             ctx.darkMode ? Vec4::rgba(1, 1, 1, 0.025f) : Vec4::rgba(0, 0, 0, 0.055f),
                                             0.6f));
    return sbR;
}

// --- Sidebar-Owned Hide/Show Toggle Button Geometry (smoothly animated across hide/show & docked/floating) ---
inline Rect computeSidebarToggleRect(float vpW, float sidebarWidth, float visibleT, float floatingT,
                                     float toolbarY = 10.0f, const SidebarConfig* cfg = nullptr) {
    SidebarToggleButtonConfig defTb{};
    const SidebarToggleButtonConfig& tb = cfg ? cfg->toggleButton : defTb;
    if (!tb.visible) return {0, 0, 0, 0};
    float sz = tb.size;
    float vt = clampf(visibleT, 0.0f, 1.0f);
    float ft = clampf(floatingT, 0.0f, 1.0f);
    float fInsetL = (cfg && cfg->insetLeft)  ? *cfg->insetLeft  : 10.0f;
    float fInsetR = (cfg && cfg->insetRight) ? *cfg->insetRight : 10.0f;
    float fInsetT = (cfg && cfg->insetTop)   ? *cfg->insetTop   : 10.0f;
    bool rightSide = (cfg && cfg->side == SidebarConfig::Side::Right);

    switch (tb.placement) {
        case SidebarToggleButtonConfig::Placement::Custom:
            return tb.customRect;
        case SidebarToggleButtonConfig::Placement::ToolbarRight:
            return {vpW - 140.0f, toolbarY, sz, sz};
        case SidebarToggleButtonConfig::Placement::ToolbarLeft: {
            float shownX = rightSide ? 98.0f : lerpf(sidebarWidth + 12.0f, fInsetL + sidebarWidth + 12.0f, ft);
            float hiddenX = 98.0f;
            return {lerpf(hiddenX, shownX, vt), toolbarY, sz, sz};
        }
        case SidebarToggleButtonConfig::Placement::InsideSidebarTopLeft: {
            float shownX = rightSide ? lerpf(vpW - sidebarWidth + 10.0f, vpW - fInsetR - sidebarWidth + 10.0f, ft)
                                     : lerpf(10.0f, fInsetL + 10.0f, ft);
            float shownY = lerpf(toolbarY, fInsetT + 6.0f, ft);
            float hiddenX = rightSide ? (vpW - sz - 12.0f) : 98.0f;
            return {lerpf(hiddenX, shownX, vt), lerpf(toolbarY, shownY, vt), sz, sz};
        }
        case SidebarToggleButtonConfig::Placement::InsideSidebarTopRight:
        default: {
            // Belongs inside the sidebar's top-right when shown; smoothly glides to next to traffic lights when hidden!
            float shownDockedX   = rightSide ? (vpW - sz - 10.0f) : (sidebarWidth - sz - 10.0f);
            float shownFloatingX = rightSide ? (vpW - fInsetR - sz - 8.0f) : (fInsetL + sidebarWidth - sz - 8.0f);
            float shownX  = lerpf(shownDockedX, shownFloatingX, ft);
            float shownY  = lerpf(toolbarY, fInsetT + 6.0f, ft);
            float hiddenX = rightSide ? (vpW - sz - 12.0f) : 98.0f;
            return {lerpf(hiddenX, shownX, vt), lerpf(toolbarY, shownY, vt), sz, sz};
        }
    }
}

// --- Draw Sidebar-Owned Toggle Button (honors SidebarToggleButtonConfig icon, glass override, customRender) ---
inline Rect drawSidebarToggleButton(const ElementContext& ctx, DrawList& out, const ThemeColors& tc,
                                    float sidebarWidth, float visibleT, float floatingT,
                                    float toolbarY = 10.0f, const SidebarConfig* cfg = nullptr,
                                    float hoverAmt = -1.0f, float pressAmt = -1.0f, float scale = -1.0f) {
    SidebarToggleButtonConfig defTb{};
    const SidebarToggleButtonConfig& tb = cfg ? cfg->toggleButton : defTb;
    if (!tb.visible) return {0, 0, 0, 0};
    Rect r = computeSidebarToggleRect(ctx.vpW, sidebarWidth, visibleT, floatingT, toolbarY, cfg);
    bool inBtn = r.contains(ctx.mouse);
    float effHover = (hoverAmt >= 0.0f) ? clampf(hoverAmt, 0.0f, 1.0f) : (inBtn ? 1.0f : 0.0f);
    float effPress = (pressAmt >= 0.0f) ? clampf(pressAmt, 0.0f, 1.0f) : ((inBtn && ctx.pointerDown) ? 1.0f : 0.0f);
    float effScale = (scale > 0.0f) ? scale
                                    : ((effPress > 0.01f) ? lerpf(1.0f, 1.042f, effPress)
                                                          : lerpf(1.0f, 1.016f, effHover));
    float cr = resolveCornerRadius(tb.cornerRadius, r.h);
    if (tb.glass.effectIsInteractive == false) effScale = 1;
    auto variant = tb.glass.variant.value_or(GlassVariant::ControlPill);
    GlassCmdGPU g = makeGlassCmd(ctx, r, cr, variant, {}, {}, effHover, effPress, 0.0f, effScale);
    applyGlassOverride(g, tb.glass, variant == GlassVariant::LensKnob && ctx.windowActive);
    out.glassOverlay.push_back(g);

    if (tb.customRender) {
        SidebarCustomContext sc{out, r, {}, 2, ctx.darkMode, floatingT > 0.5f, false, inBtn, effPress > 0.5f};
        tb.customRender(sc);
    } else {
        Vec4 icCol = tb.iconColor ? *tb.iconColor : tc.textPrimary;
        putTextCmd(ctx, out, tb.icon, r.center().x, r.center().y, tb.iconSize,
                   FontWeight::Medium, icCol, 1, 2);
    }
    return r;
}

// --- Window Titlebar & macOS Traffic Lights (honors WindowConfig & TrafficLightsConfig) ---
inline void drawWindowTitlebar(const ElementContext& ctx, DrawList& out, float vpW, float scrollY,
                               bool darkMode, const WindowConfig& wc) {
    if (wc.titlebarBlur && scrollY > 3.0f) {
        float fade = clampf((scrollY - 3.0f) / 36.0f, 0.0f, 1.0f);
        GlassCmdGPU bar = makeGlassCmd(ctx, {0.0f, 0.0f, vpW, wc.titlebarHeight}, 0.0f,
                                       wc.titlebarGlass.variant.value_or(GlassVariant::Regular));
        bar.refractionHeight = 0.0f;
        bar.blurMix = 0.85f * fade;
        bar.fillColor = darkMode ? Vec4::rgba(0.10f, 0.11f, 0.15f, 0.42f * fade)
                                 : Vec4::rgba(1.00f, 1.00f, 1.00f, 0.52f * fade);
        applyGlassOverride(bar, wc.titlebarGlass);
        out.glassChrome.push_back(bar);
    }
    if (wc.customTitlebarContent) {
        SidebarCustomContext cctx{out, {0.0f, 0.0f, vpW, wc.titlebarHeight}, {}, 2, darkMode};
        wc.customTitlebarContent(cctx);
    }
}

inline int hitTestTrafficLights(Vec2 p, float x0, float y0, const TrafficLightsConfig* cfg = nullptr) {
    TrafficLightsConfig def{};
    const TrafficLightsConfig& c = cfg ? *cfg : def;
    if (!c.visible) return -1;
    bool enabled[3] = {c.showClose, c.showMinimize, c.showZoom};
    float step = c.spacing > 0.0f ? c.spacing : 23.0f;
    float d = c.diameter > 0.0f ? c.diameter : 14.0f;
    for (int i = 0; i < 3; ++i) {
        if (!enabled[i]) continue;
        Rect tr = {x0 + i * step, y0, d, d};
        if (c.hitTest ? c.hitTest(i, tr, p) : tr.inset(-3.0f).contains(p)) return i;
    }
    return -1;
}

inline void drawTrafficLights(const ElementContext& ctx, DrawList& out, float x0, float y0, bool hovered,
                              const TrafficLightsConfig* cfg = nullptr, bool windowActive = true,
                              int pressed = -1, bool overlay = true) {
    TrafficLightsConfig def{};
    const TrafficLightsConfig& c = cfg ? *cfg : def;
    if (!c.visible) return;
    bool enabled[3] = {c.showClose, c.showMinimize, c.showZoom};
    windowActive = (windowActive && ctx.windowActive) || hovered;
    Vec4 inactiveCol = c.inactiveColor.value_or(ctx.darkMode ? Vec4::hex(0x535357) : Vec4::hex(0xE9E9EB));
    if (!windowActive && ctx.darkMode && ctx.blackBackdrop && !c.inactiveColor)
        inactiveCol = Vec4::hex(0x313131);
    Vec4 cols[3] = {
        windowActive ? c.closeColor.value_or(Vec4::hex(0xff655a)) : inactiveCol,
        windowActive ? c.minimizeColor.value_or(Vec4::hex(0xffba20)) : inactiveCol,
        windowActive ? c.zoomColor.value_or(Vec4::hex(0x55ce21)) : inactiveCol
    };
    float step = c.spacing > 0.0f ? c.spacing : 23.0f;
    float d = c.diameter > 0.0f ? c.diameter : 14.0f;
    for (int i = 0; i < 3; ++i) {
        if (!enabled[i]) continue;
        Rect tr = {x0 + i * step, y0, d, d};
        if (c.drawLight) {
            c.drawLight(i, {out, tr, {}, overlay ? 2 : 1, ctx.darkMode, false, false, hovered, pressed == i});
            continue;
        }
        // Modes 4..7 use the same circular edge and glyph geometry on every GPU.
        float mode = !windowActive ? 10.0f : hovered && c.showGlyphsOnHover ? 5.0f + i : 4.0f;
        Vec4 fill = cols[i];
        if (i == pressed) fill = lerp4(fill, Vec4::hex(0), 0.23f);
        auto& layer = overlay ? out.uiOverlayRects : out.uiMainRects;
        Vec4 edge = lerp4(fill, Vec4::hex(0xffffff), windowActive ? .10f : .18f);
        if (windowActive) {
            const Vec4 defaults[] = {Vec4::hex(0xf98981), Vec4::hex(0xffd33c), Vec4::hex(0x96de74)};
            const bool custom[] = {bool(c.closeColor), bool(c.minimizeColor), bool(c.zoomColor)};
            if (c.lowerColors[i] || !custom[i]) {
                edge = c.lowerColors[i].value_or(defaults[i]);
                if (i == pressed) edge = lerp4(edge, Vec4::hex(0), .23f);
            }
        }
        if (ctx.darkMode && !windowActive && !c.inactiveColor)
            edge = Vec4::hex(ctx.blackBackdrop ? 0x262626 : 0x737376);
        layer.push_back(makeRectCmd(ctx, tr, d * 0.5f, fill, edge, ctx.darkMode ? .5f : 0.f, {}, 0, 0, {}, mode));
    }
}

} // namespace lg

#include "control_elements.inl"
#include "toolbar_elements.inl"
#include "tab_elements.inl"
#include "popover_elements.inl"
#include "menu_elements.inl"
#include "tab.inl"

#include "value_elements.inl"
#include "field_elements.inl"
#include "sidebar_elements.inl"
#include "layout_elements.inl"
#include "view_elements.inl"
#include "glass_group.inl"
#include "toolbar_model.inl"
#include "preference_toolbar.inl"
#include "popup_button.inl"
#include "text_area.inl"
#include "scroll_view.inl"
#include "presentation.inl"
#include "alert_presenter.inl"
#include "date_picker.inl"
#include "table_outline.inl"
#include "menu_bar_view.inl"
