#pragma once
#include "math_types.hpp"

namespace lg {

enum class GlassVariant : uint32_t {
    Regular = 0,       // NSGlassEffectViewStyleRegular (Large/Medium: radius 30 silky frosted)
    Clear = 1,         // NSGlassEffectViewStyleClear   (refract -39, height 20, crystal clear)
    Tinted = 2,        // Regular + tintColor
    Menu = 3,          // Liquid Glass/Menus (corners 12, blur 20, shadow y4 b24)
    Dock = 4,          // Liquid Glass/Dock  (corners 18, crisp rim, subtle blur)
    LensKnob = 5,      // macOS 27 clicked Switch (50x31) / Slider (36x24) crystal-clear lens (blur 0!)
    ControlPill = 6,   // Toolbar XL 36pt / Regular-Small pill (blur 6, crisp bevel)
    Inactive = 7,      // Inactive window state
};

// Calibrated directly to live macOS 27.3 NSGlassEffectView + Apple macOS 27 UI Kit (v27.0.3)
struct GlassOpticalParams {
    float refractionAmount;   // pt inward bevel displacement
    float refractionHeight;   // pt bevel rim width
    float blurMix;            // 0 = sharp (LensKnob), 0.35 = Small (6pt), 0.85+ = Large (30pt)
    float saturation;         // Color matrix saturation
    float faceWhite;          // White point scale
    float faceBlack;          // Black lift
    float maxLuma;            // SDR headroom clamp
    float rimHighlightAmount; // Razor-thin directional Fresnel rim strength
    float rimSpreadRad;       // Angular spread (Regular: 2.094, Clear: 1.309)
    float bleedAmount;        // Subtle edge internal bleed
    float dispersion;         // Chromatic aberration along steep bevel (pt)
    float shadowOffsetY;      // Drop shadow Y offset (pt)
    float shadowBlur;         // Drop shadow radius (pt)
    float shadowAlpha;        // Drop shadow opacity
    Vec4  fillColor;          // Face tint overlay (RGBA)
    Vec4  tintColor;          // Optional vibrant tintColor
};

inline GlassOpticalParams makeGlassParams(GlassVariant variant, bool darkMode, Vec4 tint = {0, 0, 0, 0}) {
    GlassOpticalParams p{};
    p.tintColor = tint;
    switch (variant) {
        case GlassVariant::Regular:
            // MATCHED 1:1 TO NATIVE SCREENSHOT (C7089FB3):
            // Silky uniform pastel frost all the way to the rim (zero smeared stripe blobs!), vivid vibrant saturation, crisp 1pt luminous rim!
            p.refractionAmount   = 18.0f;
            p.refractionHeight   = 14.0f;
            p.blurMix            = 0.98f;
            p.saturation         = darkMode ? 1.48f : 1.52f;
            p.faceWhite          = 1.00f;
            p.faceBlack          = darkMode ? 0.08f : 0.38f;
            p.maxLuma            = darkMode ? 0.82f : 0.99f;
            p.rimHighlightAmount = darkMode ? 0.56f : 0.78f;
            p.rimSpreadRad       = 2.15f;
            p.bleedAmount        = 0.0f;
            p.dispersion         = 0.0f;
            p.shadowOffsetY      = 3.0f;
            p.shadowBlur         = 12.0f;
            p.shadowAlpha        = darkMode ? 0.16f : 0.045f;
            p.fillColor          = darkMode ? Vec4::rgba(0.16f, 0.18f, 0.22f, 0.16f)
                                            : Vec4::rgba(1.00f, 1.00f, 1.00f, 0.18f);
            break;

        case GlassVariant::Clear:
            // MATCHED 1:1 TO NATIVE SCREENSHOT (BAB5EC15):
            // 100% crystal-clear sharp interior (ZERO milky fog!), dramatic S-curve stripe bending at 18pt rim, bright 1.5pt white rim!
            p.refractionAmount   = 38.0f;
            p.refractionHeight   = 18.0f;
            p.blurMix            = 0.02f;
            p.saturation         = 1.06f;
            p.faceWhite          = darkMode ? 0.94f : 1.00f;
            p.faceBlack          = 0.0f;
            p.maxLuma            = 1.00f;
            p.rimHighlightAmount = darkMode ? 0.26f : 0.46f;
            p.rimSpreadRad       = 1.60f;
            p.bleedAmount        = 0.0f;
            p.dispersion         = 0.0f;
            p.shadowOffsetY      = 3.0f;
            p.shadowBlur         = 12.0f;
            p.shadowAlpha        = darkMode ? 0.15f : 0.045f;
            p.fillColor          = darkMode ? Vec4::rgba(0.0f, 0.0f, 0.0f, 0.06f)
                                            : Vec4::rgba(1.0f, 1.0f, 1.0f, 0.03f);
            break;

        case GlassVariant::Tinted:
            p = makeGlassParams(GlassVariant::Regular, darkMode, tint);
            p.blurMix = 0.92f;
            if (p.tintColor.w < 0.01f) p.tintColor = Vec4::hex(darkMode ? 0x0A99FF : 0x0088FF, 0.80f);
            break;

        case GlassVariant::Menu:
            // Silky translucent Liquid Glass matched to macOS 27 NSGlassEffectView:
            // 100% deep Gaussian blur (zero sharp ghosting), deep smoked translucent glass, crisp rim.
            p.refractionAmount   = 22.0f;
            p.refractionHeight   = 11.0f;
            p.blurMix            = 1.00f;
            p.saturation         = darkMode ? 1.28f : 1.24f;
            p.faceWhite          = darkMode ? 0.58f : 1.00f;
            p.faceBlack          = darkMode ? 0.00f : 0.18f;
            p.maxLuma            = darkMode ? 0.36f : 0.99f;
            p.rimHighlightAmount = darkMode ? 0.68f : 0.78f;
            p.rimSpreadRad       = 2.0943951f;
            p.bleedAmount        = darkMode ? 0.14f : 0.14f;
            p.dispersion         = 0.0f;
            p.shadowOffsetY      = 8.0f;
            p.shadowBlur         = 24.0f;
            p.shadowAlpha        = darkMode ? 0.36f : 0.11f;
            p.fillColor          = darkMode ? Vec4::rgba(0.03f, 0.032f, 0.04f, 0.28f)
                                            : Vec4::rgba(0.985f, 0.985f, 0.995f, 0.36f);
            break;

        case GlassVariant::Dock:
            // Matches Liquid Glass/Dock (subtle blur, bright thin rim, clean capsule)
            p.refractionAmount   = 22.0f;
            p.refractionHeight   = 12.0f;
            p.blurMix            = 0.42f;
            p.saturation         = darkMode ? 1.15f : 1.18f;
            p.faceWhite          = darkMode ? 0.95f : 0.98f;
            p.faceBlack          = darkMode ? 0.04f : 0.22f;
            p.maxLuma            = darkMode ? 0.60f : 0.95f;
            p.rimHighlightAmount = darkMode ? 0.44f : 0.56f;
            p.rimSpreadRad       = 2.15f;
            p.bleedAmount        = 0.12f;
            p.dispersion         = 0.70f;
            p.shadowOffsetY      = 5.0f;
            p.shadowBlur         = 16.0f;
            p.shadowAlpha        = darkMode ? 0.22f : 0.08f;
            p.fillColor          = darkMode ? Vec4::rgba(0.14f, 0.14f, 0.16f, 0.36f)
                                            : Vec4::rgba(1.00f, 1.00f, 1.00f, 0.34f);
            break;

        case GlassVariant::LensKnob:
            // Calibrated to live macOS 27.3 LiftLayer glassBackground/glassForeground CAFilter ratios:
            // blur=0, fillColor alpha=0 (crystal clear), smooth 5-tap spectral dispersion (~0.85pt peak).
            p.refractionAmount   = 5.2f;
            p.refractionHeight   = 4.2f;
            p.blurMix            = 0.0f;
            p.saturation         = 1.04f;
            p.faceWhite          = 1.00f;
            p.faceBlack          = 0.00f;
            p.maxLuma            = 1.00f;
            p.rimHighlightAmount = darkMode ? 0.34f : 0.48f;
            p.rimSpreadRad       = 1.57f;
            p.bleedAmount        = 0.0f;
            p.dispersion         = darkMode ? 0.85f : 0.85f;
            p.shadowOffsetY      = 5.0f;
            p.shadowBlur         = 10.5f;
            p.shadowAlpha        = darkMode ? 0.42f : 0.048f;
            p.fillColor          = Vec4::rgba(1.0f, 1.0f, 1.0f, 0.0f);
            break;

        case GlassVariant::ControlPill:
            // CALIBRATED 1:1 TO SIDE-BY-SIDE NATIVE MACOS 27.3 PILLS (CCD5257C bottom):
            // Translucent glass body letting scrolled colors bloom through + soft 4.5pt caustic bevel glow + single seamless edge!
            p.refractionAmount   = 18.0f;
            p.refractionHeight   = 9.0f;
            p.blurMix            = 0.36f;
            p.saturation         = darkMode ? 1.24f : 1.18f;
            p.faceWhite          = darkMode ? 0.96f : 1.00f;
            p.faceBlack          = darkMode ? 0.04f : 0.08f;
            p.maxLuma            = darkMode ? 0.78f : 1.00f;
            p.rimHighlightAmount = darkMode ? 0.40f : 0.46f;
            p.rimSpreadRad       = 2.0943951f;
            p.bleedAmount        = darkMode ? 0.74f : 0.14f;
            p.dispersion         = 0.0f;
            p.shadowOffsetY      = darkMode ? 1.5f : 1.0f;
            p.shadowBlur         = darkMode ? 5.0f : 4.0f;
            p.shadowAlpha        = darkMode ? 0.06f : 0.02f;
            p.fillColor          = darkMode ? Vec4::rgba(0.20f, 0.20f, 0.24f, 0.28f)
                                            : Vec4::rgba(1.00f, 1.00f, 1.00f, 0.22f);
            break;

        case GlassVariant::Inactive:
            // Liquid Glass/Regular - Small - Inactive (flat translucent neutral, no refraction)
            p.refractionAmount   = 0.0f;
            p.refractionHeight   = 1.0f;
            p.blurMix            = 0.80f;
            p.saturation         = 0.95f;
            p.faceWhite          = darkMode ? 0.85f : 0.98f;
            p.faceBlack          = darkMode ? 0.10f : 0.50f;
            p.maxLuma            = darkMode ? 0.46f : 0.96f;
            p.rimHighlightAmount = 0.08f;
            p.rimSpreadRad       = 2.094f;
            p.bleedAmount        = 0.0f;
            p.dispersion         = 0.0f;
            p.shadowOffsetY      = 1.0f;
            p.shadowBlur         = 3.0f;
            p.shadowAlpha        = darkMode ? 0.10f : 0.025f;
            p.fillColor          = darkMode ? Vec4::rgba(0.18f, 0.18f, 0.19f, 0.78f)
                                            : Vec4::rgba(0.95f, 0.95f, 0.96f, 0.82f);
            break;
    }
    return p;
}

// Exact macOS 27 UI Kit Colors (from colors.md, buttons.md, control-styles-content-area.md)
struct ThemeColors {
    Vec4 accentBlue;
    Vec4 accentBlueClicked;
    Vec4 destructiveRed;
    Vec4 destructiveRedClicked;
    Vec4 systemGreen;
    Vec4 systemOrange;
    Vec4 systemPurple;
    Vec4 textPrimary;
    Vec4 textSecondary;
    Vec4 textTertiary;
    Vec4 textDisabled;
    // Content Area exact fills
    Vec4 borderedIdle;
    Vec4 borderedClicked;
    Vec4 borderedDisabled;
    Vec4 controlOffIdle;
    Vec4 controlOffClicked;
    Vec4 controlOffDisabled;
    Vec4 tintedBgIdle;
    Vec4 tintedBgClicked;
    Vec4 destructiveBgIdle;
    Vec4 destructiveBgClicked;
    Vec4 fieldBg;
    Vec4 fieldBorder;
    Vec4 separator;
    Vec4 focusRing;
    Vec4 windowBg;
    Vec4 sidebarBg;
    Vec4 groupBoxBg;
    Vec4 groupBoxBorder;
};

inline ThemeColors makeThemeColors(bool dark) {
    if (!dark) {
        return {
            .accentBlue            = Vec4::hex(0x0088FF, 1.0f),
            .accentBlueClicked     = Vec4::hex(0x0074DC, 1.0f),
            .destructiveRed        = Vec4::hex(0xFF383C, 1.0f),
            .destructiveRedClicked = Vec4::hex(0xDF282C, 1.0f),
            .systemGreen           = Vec4::hex(0x28CD41, 1.0f),
            .systemOrange          = Vec4::hex(0xFF9500, 1.0f),
            .systemPurple          = Vec4::hex(0xAF52DE, 1.0f),
            .textPrimary           = Vec4::rgba(0.0f, 0.0f, 0.0f, 0.85f),
            .textSecondary         = Vec4::rgba(0.0f, 0.0f, 0.0f, 0.50f),
            .textTertiary          = Vec4::rgba(0.0f, 0.0f, 0.0f, 0.28f),
            .textDisabled          = Vec4::rgba(0.0f, 0.0f, 0.0f, 0.25f),
            .borderedIdle          = Vec4::rgba(0.0f, 0.0f, 0.0f, 0.08f),
            .borderedClicked       = Vec4::rgba(0.0f, 0.0f, 0.0f, 0.16f),
            .borderedDisabled      = Vec4::rgba(0.0f, 0.0f, 0.0f, 0.04f),
            .controlOffIdle        = Vec4::rgba(0.0f, 0.0f, 0.0f, 0.10f),
            .controlOffClicked     = Vec4::rgba(0.0f, 0.0f, 0.0f, 0.19f),
            .controlOffDisabled    = Vec4::rgba(0.0f, 0.0f, 0.0f, 0.05f),
            .tintedBgIdle          = Vec4::hex(0x0088FF, 0.15f),
            .tintedBgClicked       = Vec4::hex(0x0088FF, 0.24f),
            .destructiveBgIdle     = Vec4::hex(0xFF383C, 0.15f),
            .destructiveBgClicked  = Vec4::hex(0xFF383C, 0.24f),
            .fieldBg               = Vec4::hex(0xFFFFFF, 1.0f),
            .fieldBorder           = Vec4::rgba(0.0f, 0.0f, 0.0f, 0.08f),
            .separator             = Vec4::rgba(0.0f, 0.0f, 0.0f, 0.09f),
            .focusRing             = Vec4::hex(0x0088FF, 0.50f),
            .windowBg              = Vec4::hex(0xFFFFFF, 1.0f),
            .sidebarBg             = Vec4::rgba(0.925f, 0.927f, 0.935f, 0.94f),
            .groupBoxBg            = Vec4::rgba(0.0f, 0.0f, 0.0f, 0.025f),
            .groupBoxBorder        = Vec4::rgba(0.0f, 0.0f, 0.0f, 0.06f),
        };
    } else {
        return {
            .accentBlue            = Vec4::hex(0x0091FF, 1.0f),
            .accentBlueClicked     = Vec4::hex(0x28A6FF, 1.0f),
            .destructiveRed        = Vec4::hex(0xFF4245, 1.0f),
            .destructiveRedClicked = Vec4::hex(0xFF6669, 1.0f),
            .systemGreen           = Vec4::hex(0x32D74B, 1.0f),
            .systemOrange          = Vec4::hex(0xFF9F0A, 1.0f),
            .systemPurple          = Vec4::hex(0xBF5AF2, 1.0f),
            .textPrimary           = Vec4::rgba(1.0f, 1.0f, 1.0f, 0.92f),
            .textSecondary         = Vec4::rgba(1.0f, 1.0f, 1.0f, 0.55f),
            .textTertiary          = Vec4::rgba(1.0f, 1.0f, 1.0f, 0.30f),
            .textDisabled          = Vec4::rgba(1.0f, 1.0f, 1.0f, 0.25f),
            .borderedIdle          = Vec4::rgba(1.0f, 1.0f, 1.0f, 0.14f),
            .borderedClicked       = Vec4::rgba(1.0f, 1.0f, 1.0f, 0.22f),
            .borderedDisabled      = Vec4::rgba(1.0f, 1.0f, 1.0f, 0.06f),
            .controlOffIdle        = Vec4::rgba(1.0f, 1.0f, 1.0f, 0.10f),
            .controlOffClicked     = Vec4::rgba(1.0f, 1.0f, 1.0f, 0.19f),
            .controlOffDisabled    = Vec4::rgba(1.0f, 1.0f, 1.0f, 0.05f),
            .tintedBgIdle          = Vec4::hex(0x0091FF, 0.20f),
            .tintedBgClicked       = Vec4::hex(0x0091FF, 0.28f),
            .destructiveBgIdle     = Vec4::hex(0xFF4245, 0.22f),
            .destructiveBgClicked  = Vec4::hex(0xFF4245, 0.28f),
            .fieldBg               = Vec4::hex(0x1E1E1E, 1.0f),
            .fieldBorder           = Vec4::rgba(1.0f, 1.0f, 1.0f, 0.08f),
            .separator             = Vec4::rgba(1.0f, 1.0f, 1.0f, 0.10f),
            .focusRing             = Vec4::hex(0x0091FF, 0.50f),
            .windowBg              = Vec4::hex(0x1E1E1E, 1.0f),
            .sidebarBg             = Vec4::rgba(0.21f, 0.21f, 0.22f, 0.94f),
            .groupBoxBg            = Vec4::rgba(1.0f, 1.0f, 1.0f, 0.035f),
            .groupBoxBorder        = Vec4::rgba(1.0f, 1.0f, 1.0f, 0.07f),
        };
    }
}

} // namespace lg
