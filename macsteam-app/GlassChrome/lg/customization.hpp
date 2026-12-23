#pragma once
#include "renderer.hpp"
#include <optional>
#include <string>
#include <vector>
#include <functional>
#include <algorithm>

namespace lg {

// Shared style input. Window activation is a separate ElementContext property.
struct ControlState {
    bool selected = false;
    bool hovered = false;
    bool pressed = false;
    bool focused = false;
    bool enabled = true;
};

// ============================================================================
// UNIVERSAL LIQUID GLASS OPTICAL OVERRIDE
// Attach to ANY glass surface (sidebar, item bubble, button, card, pill, etc.)
// Every field is optional; unset fields inherit the active theme/variant default.
// ============================================================================
struct GlassStyleOverride {
    std::optional<GlassVariant> variant;
    std::optional<float> cornerRadius;
    std::optional<float> refractionAmount;
    std::optional<float> refractionHeight;
    std::optional<float> blurMix;
    std::optional<float> saturation;
    std::optional<float> faceWhite;
    std::optional<float> faceBlack;
    std::optional<float> maxLuma;
    std::optional<float> rimHighlightAmount;
    std::optional<float> rimSpreadRad;
    std::optional<float> bleedAmount;
    std::optional<float> dispersion;
    std::optional<float> shadowAlpha;
    std::optional<float> shadowBlur;
    std::optional<float> shadowOffsetY;
    std::optional<float> mergeSmoothness;
    std::optional<Vec4>  fillColor;         // Arbitrary RGBA frosted/crystal fill
    std::optional<Vec4>  tintColor;         // Arbitrary RGBA tint (works on BOTH LensKnob & standard glass!)
    std::optional<bool>  suppressOutline;   // true => hides 0.5pt dark contact hairline (bleedAmount = -1.0f)
    std::optional<bool>  enableHoverHdrShine; // false => disables hover pointer-following shine
    std::optional<bool>  enablePressHdrShine; // false => disables mouse-down/touch pointer-following shine
    std::optional<float> hdrHoverShine;       // Hover HDR shine intensity (0 = off, ~0.16 subtle, 1.0 strong)
    std::optional<float> hdrPressShine;       // Touch/press HDR shine intensity (0 = off, ~0.24 subtle, 1.0 strong)
    std::optional<float> hoverRimBias;
    std::optional<bool> effectIsInteractive; // Set false to disable material hover, press and lift
    std::optional<float> opacity; // Final surface alpha, independent of fill and tint
    std::optional<float> hdrMaxHeadroom;      // Max extended-sRGB headroom (>= 1.0; 1.0 = pure SDR)
    std::optional<float> hdrRestingExposure;  // Linear SDR-relative exposure; 1.0 disables resting sheen
    std::optional<float> hdrRestingRimStrength; // 0..1, only effective with actual display headroom
    std::optional<float> hdrRestingSheenOpacity; // 0..1, Optional low-opacity body sheen
};

inline void applyGlassOverride(GlassCmdGPU& cmd, const GlassStyleOverride& ov, bool isLens = false) {
    if (ov.opacity) cmd.transparency = 1.f - clampf(*ov.opacity, 0, 1);
    if (ov.hoverRimBias) cmd.hoverRimBias = std::clamp(*ov.hoverRimBias, 0.f, 1.f);
    if (ov.effectIsInteractive == false) {
        cmd.hoverAmount = cmd.pressAmount = 0;
    }
    if (ov.cornerRadius && cmd.shapeCount >= 1u) {
        float maxR = std::min(cmd.shapes[0].hx, cmd.shapes[0].hy);
        cmd.shapes[0].radius = std::clamp(*ov.cornerRadius, 0.0f, maxR);
    }
    if (ov.refractionAmount)   cmd.refractionAmount   = *ov.refractionAmount;
    if (ov.refractionHeight)   cmd.refractionHeight   = *ov.refractionHeight;
    if (ov.blurMix)            cmd.blurMix            = std::clamp(*ov.blurMix, 0.0f, 1.0f);
    if (ov.saturation)         cmd.saturation         = *ov.saturation;
    if (ov.faceWhite)          cmd.faceWhite          = *ov.faceWhite;
    if (ov.faceBlack)          cmd.faceBlack          = *ov.faceBlack;
    if (ov.maxLuma)            cmd.maxLuma            = *ov.maxLuma;
    if (ov.rimHighlightAmount) cmd.rimHighlightAmount = *ov.rimHighlightAmount;
    if (ov.rimSpreadRad)       cmd.rimSpreadRad       = *ov.rimSpreadRad;
    if (ov.bleedAmount)        cmd.bleedAmount        = *ov.bleedAmount;
    if (ov.dispersion)         cmd.dispersion         = *ov.dispersion;
    if (ov.shadowAlpha)        cmd.shadowAlpha        = std::clamp(*ov.shadowAlpha, 0.0f, 1.0f);
    if (ov.shadowBlur)         cmd.shadowBlur         = *ov.shadowBlur;
    if (ov.shadowOffsetY)      cmd.shadowOffsetY      = *ov.shadowOffsetY;
    if (ov.mergeSmoothness)    cmd.mergeSmoothness    = *ov.mergeSmoothness;
    if (ov.fillColor)          cmd.fillColor          = *ov.fillColor;
    if (ov.tintColor) {
        cmd.tintColor = *ov.tintColor;
        // LensKnob shader blends cmd.fillColor (shaders.metal:461), so mirror tintColor when fillColor isn't explicitly set
        if (isLens && !ov.fillColor && ov.tintColor->w > 0.001f) {
            cmd.fillColor = *ov.tintColor;
        }
    }
    if (ov.suppressOutline) {
        cmd.bleedAmount = *ov.suppressOutline ? -1.0f : std::max(0.0f, cmd.bleedAmount);
    }
    if (ov.hdrHoverShine)       cmd.hdrHoverShine  = std::max(0.0f, *ov.hdrHoverShine);
    if (ov.hdrPressShine)       cmd.hdrPressShine  = std::max(0.0f, *ov.hdrPressShine);
    if (ov.hdrMaxHeadroom)      cmd.hdrMaxHeadroom = std::max(1.0f, *ov.hdrMaxHeadroom);
    if (ov.hdrRestingExposure) cmd.hdrRestingExposure = std::max(1.0f, *ov.hdrRestingExposure);
    if (ov.hdrRestingRimStrength) cmd.hdrRestingRimStrength = clampf(*ov.hdrRestingRimStrength,0,1);
    if (ov.hdrRestingSheenOpacity) cmd.hdrRestingSheenOpacity = clampf(*ov.hdrRestingSheenOpacity,0,1);
    if (ov.enableHoverHdrShine && !*ov.enableHoverHdrShine) cmd.hdrHoverShine = 0.0f;
    if (ov.enablePressHdrShine && !*ov.enablePressHdrShine) cmd.hdrPressShine = 0.0f;
}

// ============================================================================
// SIDEBAR CUSTOMIZATION & COMPOSABLE ELEMENT ARCHITECTURE
// ============================================================================
struct SidebarCustomContext {
    DrawList& drawList;
    Rect rect;
    Vec4 clip;
    int tier = 1;
    bool darkMode = false;
    bool floating = false;
    bool selected = false;
    bool hovered = false;
    bool pressed = false;
};

using SidebarRenderFn = std::function<void(const SidebarCustomContext&)>;

struct SidebarToggleButtonConfig {
    enum class Placement { InsideSidebarTopRight, InsideSidebarTopLeft, ToolbarLeft, ToolbarRight, Custom };
    bool visible = true;
    Placement placement = Placement::InsideSidebarTopRight;
    Rect customRect = {0, 0, 36.0f, 36.0f};
    float size = 36.0f;
    float cornerRadius = 18.0f;
    std::string icon = "sf:sidebar.left";
    float iconSize = 17.0f;
    std::optional<Vec4> iconColor;
    GlassStyleOverride glass;
    SidebarRenderFn customRender;
};

struct SidebarSelectionConfig {
    enum class Mode { Auto = 0, Subtle = 1, Accent = 2, LiquidGlassBubble = 3, None = 4 };
    Mode mode = Mode::Auto;
    std::optional<Vec4> fillColor;
    std::optional<Vec4> hoverColor;
    std::optional<Vec4> pressColor;
    std::optional<Vec4> borderColor;
    float borderWidth = 0.0f;
    std::optional<float> cornerRadius;
    bool animateSlide = true;
    bool enableDragGlide = true;
    float liftExpandW = 10.0f;
    float liftExpandH = 8.0f;
    GlassStyleOverride bubbleGlass; // Full glass tint/refraction/blur/rim/dispersion/shadow for Glass bubble
};

struct SidebarItemStyle {
    // Geometry & spacing
    std::optional<float> height;
    std::optional<float> cornerRadius;
    std::optional<float> padLeft;
    std::optional<float> padRight;
    std::optional<float> indentWidth;
    std::optional<float> iconSize;
    std::optional<float> iconGap;
    std::optional<float> fontSize;
    std::optional<float> subtitleFontSize;
    std::optional<FontWeight> fontWeight;
    std::optional<FontWeight> selectedFontWeight;

    // Per-state colors (arbitrary RGBA)
    std::optional<Vec4> fillColor;
    std::optional<Vec4> hoverFillColor;
    std::optional<Vec4> selectedFillColor;
    std::optional<Vec4> borderColor;
    float borderWidth = 0.0f;

    std::optional<Vec4> iconColor;
    std::optional<Vec4> selectedIconColor;
    std::optional<Vec4> labelColor;
    std::optional<Vec4> selectedLabelColor;
    std::optional<Vec4> subtitleColor;

    // Badge styling
    std::optional<Vec4>  badgeBgColor;
    std::optional<Vec4>  badgeTextColor;
    std::optional<float> badgeCornerRadius;

    // Per-item Liquid Glass material (works for both alwaysGlass and active Glass bubble!)
    bool alwaysGlass = false;
    GlassStyleOverride itemGlass;
    float bubbleLiftExpandW = 10.0f;
    float bubbleLiftExpandH = 8.0f;
};

struct SidebarItem {
    std::string id;
    std::string label;
    std::string subtitle;
    std::string glyph;
    std::string sfIcon;
    std::string badge;
    Vec4  dotColor = {0.20f, 0.78f, 0.35f, 1.0f};
    bool  toggleOn = true;
    float progress = -1.0f;         // >= 0.0f renders a subtle inline progress bar inside the row
    int   indentLevel = 0;          // Tree / nested folder indentation (0 = root)
    bool  enabled = true;
    bool  selectable = true;
    bool  hidden = false;
    bool  isSectionHeader = false;
    bool  isSeparator = false;
    float scrollTarget = 0.0f;
    bool  isCustom = false;

    SidebarItemStyle style;

    // Arbitrary custom element render callbacks INSIDE this item
    SidebarRenderFn customBackground;
    SidebarRenderFn customLeading;
    SidebarRenderFn customContent;
    SidebarRenderFn customTrailing;
    SidebarRenderFn customOverlay;

    // Interaction callbacks
    std::function<void()> onSelect;
    std::function<void(bool)> onToggle;

    static SidebarItem make(std::string lbl, std::string gl, std::string sf,
                            std::string bdg, Vec4 dot, bool tog, float scrollT, bool custom = false) {
        SidebarItem it;
        it.id = lbl;
        it.label = std::move(lbl);
        it.glyph = std::move(gl);
        it.sfIcon = std::move(sf);
        it.badge = std::move(bdg);
        it.dotColor = dot;
        it.toggleOn = tog;
        it.scrollTarget = scrollT;
        it.isCustom = custom;
        return it;
    }

    static SidebarItem sectionHeader(std::string title) {
        SidebarItem it;
        it.id = "hdr:" + title;
        it.label = std::move(title);
        it.isSectionHeader = true;
        it.selectable = false;
        return it;
    }

    static SidebarItem separator() {
        SidebarItem it;
        it.id = "sep";
        it.isSeparator = true;
        it.selectable = false;
        return it;
    }
};

struct SidebarWidgetSlot {
    enum class Position { Top, AboveItems, BelowItems, Bottom, CustomOverlay };
    Position position = Position::BelowItems;
    float height = 42.0f;
    float marginBottom = 8.0f;
    Rect  customRect = {0, 0, 0, 0}; // Used when position == CustomOverlay
    SidebarRenderFn render;
};

struct SidebarConfig {
    enum class Side { Left, Right };
    Side  side = Side::Left;
    bool  resizable = true;
    float minWidth = 160.0f;
    float maxWidth = 380.0f;

    // Independent 4-sided insets (for Floating) & optional corner radius for Docked too
    std::optional<float> insetTop;
    std::optional<float> insetBottom;
    std::optional<float> insetLeft;
    std::optional<float> insetRight;
    std::optional<float> dockedCornerRadius;

    // Divider & resize handle customization
    std::optional<Vec4> dividerColor;
    float dividerWidth = 0.5f;
    std::optional<Vec4> resizeHandleColor;
    float resizeHandleWidth = 3.0f;
    float resizeHandleHeight = 56.0f;

    // Header & footer text + style overrides
    std::string headerText = "COMPONENTS";
    std::optional<Vec4> headerColor;
    std::string dockedFooterTitle = "macOS 27 Sidebar";
    std::string dockedFooterSubtitle = "Edge-to-Edge Docked";
    std::string floatingFooterTitle = "macOS 26 Sidebar";
    std::string floatingFooterSubtitle = "Floating Liquid Glass";

    // Sub-configs & full glass overrides
    SidebarToggleButtonConfig toggleButton;
    SidebarSelectionConfig    selection;
    GlassStyleOverride        surfaceGlass; // Overrides the sidebar card glass (tint, fill, blur, rim, shadow, etc.)

    // Arbitrary custom elements anywhere in the sidebar
    std::vector<SidebarWidgetSlot> widgets;
    SidebarRenderFn customBackdrop;
    SidebarRenderFn customHeader;
    SidebarRenderFn customFooter;
    SidebarRenderFn customOverlay;
};

// Helper: negative cornerRadius means full capsule (height * 0.5f)
inline float resolveCornerRadius(float r, float height) {
    float maxR = height * 0.5f;
    return (r < 0.0f) ? maxR : std::clamp(r, 0.0f, maxR);
}

// ============================================================================
// MOTION, THEME & WINDOW-WIDE CUSTOMIZATION
// Every UI element in the window—including the window itself—is customizable.
// ============================================================================
struct SpringConfig {
    float response   = 0.24f;
    float damping    = 0.78f;
    float hoverScale = 1.02f;
    float pressScale = 0.96f;
};

struct ThemeOverrides {
    std::optional<Vec4> windowBackground;
    std::optional<Vec4> contentBackground;
    std::optional<Vec4> cardBackground;
    std::optional<Vec4> cardBorder;
    std::optional<Vec4> separator;
    std::optional<Vec4> accentColor;
    std::optional<Vec4> destructiveColor;
    std::optional<Vec4> textPrimary;
    std::optional<Vec4> textSecondary;
    std::optional<Vec4> textDisabled;
    std::optional<Vec4> borderedIdle;
    std::optional<Vec4> borderedClicked;
    std::optional<Vec4> trackOff;
    std::optional<Vec4> trackOn;
    float fontScale = 1.0f;
    std::optional<BackdropStyle> backdropOverride;
};

struct TrafficLightsConfig {
    bool  visible           = true;
    bool  showClose         = true;
    bool  showMinimize      = true;
    bool  showZoom          = true;
    float diameter          = 14.0f;
    float spacing           = 23.0f;
    float offsetX           = 19.0f;
    float offsetY           = 19.0f;
    std::optional<Vec4> closeColor;
    std::optional<Vec4> minimizeColor;
    std::optional<Vec4> zoomColor;
    std::optional<Vec4> inactiveColor;
    bool  showGlyphsOnHover = true;
    // Optional lower hemisphere colors, ordered close, minimize, zoom.
    std::optional<Vec4> lowerColors[3]{};
    std::function<bool(int, Rect, Vec2)> hitTest;
    std::function<void(int, const SidebarCustomContext&)> drawLight;
};

struct WindowConfig {
    std::string title             = "Liquid Glass Demo";
    bool        showTitle         = true;
    float       titleFontSize     = 13.5f;
    FontWeight  titleFontWeight   = FontWeight::Semibold;
    std::optional<Vec4> titleColor;
    float       titlebarHeight    = 56.0f;
    bool        titlebarBlur      = true;
    float       cornerRadius      = 26.0f;  // macOS 26/27 concentric window corner radius
    float       defaultWidth      = 1280.0f;
    float       defaultHeight     = 840.0f;
    float       minWidth          = 860.0f;
    float       minHeight         = 600.0f;
    bool        resizable         = true;
    bool        hasShadow         = true;
    bool        movableByTitlebar = true;
    std::optional<Vec4> backgroundFill;
    TrafficLightsConfig trafficLights;
    GlassStyleOverride  titlebarGlass;
    SidebarRenderFn     customTitlebarContent;
    SidebarRenderFn     customWindowOverlay;
    bool forwardCloseShortcut = false; // Deliver Cmd+W to a tabbed host.
    bool animateWindowVisibility = true; // Let the native host animate window show and hide.
    bool openAtCursor = false; // Place new window titlebar at cursor (clamped to screen) instead of centering.
    bool macOSNativeWindowButtons = false; // AppKit owns the titlebar buttons and window management menu.
};

struct SearchBarConfig {
    bool        visible         = true;
    float       width           = 188.0f;
    float       focusedWidth    = 228.0f;
    float       height          = 36.0f;
    float       cornerRadius    = -1.0f; // < 0 => full capsule
    std::string placeholder     = "Search";
    std::string icon            = "sf:magnifyingglass";
    float       fontSize        = 13.0f;
    std::optional<Vec4> textColor;
    std::optional<Vec4> placeholderColor;
    std::optional<Vec4> iconColor;
    std::optional<Vec4> focusRingColor;
    float       focusRingWidth  = 2.0f;
    bool        showClearButton = true;
    GlassStyleOverride glass;
    std::optional<Vec4> selectionColor{};
    float leadingInset = 0, trailingInset = 0;
    FontWeight fontWeight = FontWeight::Regular;
    std::optional<Vec4> caretColor{};
};

struct ToolbarConfig {
    bool  visible                 = true;
    float height                  = 36.0f;
    float topInset                = 10.0f;
    float rightInset              = 18.0f;
    float itemGap                 = 8.0f;
    float pillCornerRadius        = -1.0f; // < 0 => full capsule
    bool  showBackdropSegmented   = true;
    bool  showAppearanceToggle    = true;
    bool  showWindowTypeToggle    = true;
    bool  showSearchBar           = true;
    GlassStyleOverride pillGlass;
    GlassStyleOverride activePillBubbleGlass;
    std::vector<SidebarWidgetSlot> customItems;
};

struct CardConfig {
    float cornerRadius    = 16.0f;
    float padding         = 18.0f;
    float borderWidth     = 1.0f;
    std::optional<Vec4> fillColor;
    std::optional<Vec4> borderColor;
    std::optional<Vec4> titleColor;
    std::optional<Vec4> subtitleColor;
    bool  useGlassSurface = false;
    GlassStyleOverride glass;
};

struct PushButtonConfig {
    float height        = 24.0f;
    float cornerRadius  = 6.0f;  // < 0 => full capsule
    float padX          = 12.0f;
    float fontSize      = 13.0f;
    FontWeight fontWeight = FontWeight::Medium;
    std::optional<Vec4> idleColor;
    std::optional<Vec4> pressedColor;
    std::optional<Vec4> hoverColor;
    std::optional<Vec4> textColor;
    std::optional<Vec4> borderColor;
    float borderWidth   = 0.0f;
    SpringConfig spring;
};

struct GlassButtonConfig {
    std::string label        = "Button";
    std::string icon;                   // Optional leading glyph or "sf:..." symbol
    float height             = 36.0f;
    float cornerRadius       = -1.0f;   // < 0 => full capsule pill (height * 0.5f), or explicit radius
    float padX               = 18.0f;
    float fontSize           = 13.5f;
    FontWeight fontWeight    = FontWeight::Semibold;
    std::optional<Vec4> labelColor;
    GlassStyleOverride glass;           // Full tint/fill/refraction/blur/rim/dispersion/shadow control
    SpringConfig spring;
    std::function<void()> onClick;
};

struct SegmentedControlConfig {
    float height        = 28.0f;
    float outerRadius   = -1.0f; // < 0 => full capsule
    float thumbRadius   = -1.0f; // < 0 => full capsule
    std::optional<Vec4> trackColor;
    std::optional<Vec4> activeColor;
    std::optional<Vec4> textColor;
    std::optional<Vec4> activeTextColor;
    std::optional<Vec4> separatorColor;
    bool  useGlassThumb = false;
    GlassStyleOverride trackGlass;
    GlassStyleOverride thumbGlass;
    SpringConfig spring;
};

struct SwitchConfig {
    float trackWidth    = 54.0f;
    float trackHeight   = 24.0f;
    float trackRadius   = -1.0f; // < 0 => full capsule
    float knobWidth     = 32.0f;
    float knobHeight    = 20.0f;
    float lensWidth     = 50.0f;
    float lensHeight    = 31.0f;
    std::optional<Vec4> onTrackColor;
    std::optional<Vec4> offTrackColor;
    std::optional<Vec4> knobColor;
    bool showOnOffLabels = false;
    GlassStyleOverride lensGlass;
    SpringConfig spring;
};

struct SliderConfig {
    float trackHeight     = 5.0f;
    float trackRadius     = -1.0f;
    float thumbWidth      = 28.0f;
    float thumbHeight     = 18.0f;
    float lensWidth       = 42.0f;
    float lensHeight      = 26.0f;
    std::optional<Vec4> fillColor;
    std::optional<Vec4> trackColor;
    std::optional<Vec4> thumbColor;
    std::optional<Vec4> tickColor;
    bool  enableGelWobble = true;
    GlassStyleOverride lensGlass;
    SpringConfig spring;
};

struct CheckboxRadioConfig {
    float size           = 16.0f;
    float checkboxRadius = 4.5f;
    std::optional<Vec4> checkedColor;
    std::optional<Vec4> uncheckedColor;
    std::optional<Vec4> borderColor;
    std::optional<Vec4> glyphColor;
    std::optional<Vec4> labelColor;
    float labelFontSize  = 13.0f;
    float labelGap       = 8.0f;
    bool animate         = false;
    float animationDuration = 0.14f;
};

struct TextFieldConfig {
    float height           = 30.0f;
    float cornerRadius     = 8.0f;
    float padX             = 10.0f;
    float fontSize         = 13.0f;
    std::optional<Vec4> fillColor;
    std::optional<Vec4> borderColor;
    std::optional<Vec4> focusBorderColor;
    std::optional<Vec4> textColor;
    std::optional<Vec4> placeholderColor;
    std::optional<Vec4> caretColor;
    float borderWidth      = 1.0f;
    float focusBorderWidth = 2.0f;
    bool  showFocusRing    = true;
    float focusHaloWidth   = 0.0f;
    std::optional<Vec4> focusHaloColor;
    bool  useGlassSurface  = false;
    GlassStyleOverride glass;
    std::optional<Vec4> selectionColor{};
    float leadingInset = 0, trailingInset = 0;
    FontWeight fontWeight = FontWeight::Medium;
    bool showClearButton = true;
};

struct OverlayConfig {
    float menuCornerRadius    = 14.0f;
    float menuItemHeight      = 28.0f;
    float menuPadX            = 6.0f;
    std::optional<Vec4> menuHoverColor;
    std::optional<Vec4> menuTextColor;
    std::optional<Vec4> menuHoverTextColor;
    GlassStyleOverride menuGlass;
    float popoverCornerRadius = 18.0f;
    float popoverPadding      = 16.0f;
    GlassStyleOverride popoverGlass;
};

struct DockConfig {
    bool  visible      = true;
    float height       = 64.0f;
    float bottomInset  = 12.0f;
    float cornerRadius = 22.0f;
    float iconSize     = 46.0f;
    float iconGap      = 10.0f;
    float bounceHeight = 14.0f;
    GlassStyleOverride glass;
    SidebarRenderFn customOverlay;
};

struct ControlsConfig {
    CardConfig             card;
    PushButtonConfig       pushButton;
    GlassButtonConfig      glassButton;
    SegmentedControlConfig segmented;
    SwitchConfig           toggleSwitch;
    SliderConfig           slider;
    CheckboxRadioConfig    checkboxRadio;
    TextFieldConfig        textField;
};

struct AppCustomization {
    WindowConfig       window;
    ToolbarConfig      toolbar;
    SearchBarConfig    searchBar;
    ThemeOverrides     theme;
    ControlsConfig     controls;
    OverlayConfig      overlays;
    DockConfig         dock;
    SidebarConfig      sidebar;
    GlassStyleOverride globalGlass;
};

} // namespace lg
