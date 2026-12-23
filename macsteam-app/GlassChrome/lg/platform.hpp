#pragma once
#include "renderer.hpp"
#include "customization.hpp"
#include <functional>
#include <memory>
#include <vector>
#include <optional>
#include <utility>
#include <cstdint>
#include <string>
#include <atomic>
#include <mutex>
#include <algorithm>

namespace lg {

enum class ScrollPhase {
    Unspecified, MayBegin, Began, Changed, Ended, Cancelled,
    MomentumBegan, MomentumChanged, MomentumEnded
};

// PhysicalIndirect counts actual indirect touches. GestureParticipants is
// the compositor's gesture participant count and does not establish that
// those fingers are still physically down after a gesture ends.
enum class GestureContactSource { Unknown, PhysicalIndirect, GestureParticipants };

struct InputEvent {
    enum Type {
        MouseMove,
        MouseDown,
        MouseUp,
        Scroll,
        KeyDown,
        ContextMenu,
        FocusLost,
        FocusGained,
        PointerLeave,
        Cancel,
        MiddleMouseDown,
        MiddleMouseUp,
        Magnify,
        Swipe,
        SmartMagnify,
        GestureContacts,
    };
    Type type;
    float x = 0.0f, y = 0.0f;
    float dx = 0.0f, dy = 0.0f;
    uint32_t keyCode = 0;
    char ch = 0;
    bool cmd = false;
    bool shift = false;
    bool alt = false;
    bool ctrl = false;
    int clickCount = 1;
    std::string text;
    ScrollPhase phase = ScrollPhase::Unspecified;
    bool precise = false;
    float magnification = 0; // Relative zoom delta, +0.1 means 10% larger.
    int contactCount = -1;   // -1 means the current count is unknown
    GestureContactSource contactSource = GestureContactSource::Unknown;

    static InputEvent signal(Type type) {
        InputEvent e{};
        e.type = type;
        return e;
    }
};

// Cross-platform unified virtual key codes (mapped identically on macOS, Windows, and Linux)
namespace KeyCode {
    inline constexpr uint32_t Tab = 48;
    inline constexpr uint32_t Return        = 36;
    inline constexpr uint32_t Backspace     = 51;
    inline constexpr uint32_t Escape        = 53;
    inline constexpr uint32_t KeypadEnter   = 76;
    inline constexpr uint32_t Home          = 115;
    inline constexpr uint32_t ForwardDelete = 117;
    inline constexpr uint32_t End           = 119;
    inline constexpr uint32_t LeftArrow     = 123;
    inline constexpr uint32_t RightArrow    = 124;
    inline constexpr uint32_t DownArrow     = 125;
    inline constexpr uint32_t UpArrow       = 126;
} // namespace KeyCode

// Native OS clipboard helpers (macOS NSPasteboard / Windows Win32 / Linux X11).
std::string getClipboardText();
void setClipboardText(const std::string& text);

// Native desktop services. Paths are full local filesystem paths in UTF-8.
enum class FileDialogMode { OpenFiles, OpenFolders, OpenFilesAndFolders, SaveFile };
enum class FileDialogStatus { Accepted, Cancelled, Unavailable, Failed };
struct FileDialogCapabilities {
    bool openFiles = false;
    bool openFolders = false;
    bool openFilesAndFolders = false;
    bool saveFile = false;
};
FileDialogCapabilities queryFileDialogCapabilities();
struct FileTypeFilter {
    std::string label;
    std::vector<std::string> extensions; // e.g. "html", "png" (without leading dot)
};
struct FileDialogOptions {
    FileDialogMode mode = FileDialogMode::OpenFiles;
    std::string title, acceptLabel, initialDirectory, suggestedName;
    std::vector<FileTypeFilter> filters;
    bool multiple = false;
};
struct FileDialogResult {
    FileDialogStatus status = FileDialogStatus::Failed;
    std::vector<std::string> paths;
    std::string message;
};
using FileDialogCompletion = std::function<void(FileDialogResult)>;

struct SystemPreferences {
    std::optional<bool> reduceMotion; // unset when the desktop cannot report it
    bool operator==(const SystemPreferences&) const = default;
};
// Query the operating system. Live windows also receive preference changes.
SystemPreferences querySystemPreferences();

// Native application / window menu bar.
// Currently integrated with native AppKit menus on macOS; Windows and Linux report unsupported.
enum class MenuBarRole {
    None,
    AppMenu,
    ServicesSubmenu,
    WindowsMenu,
    HelpMenu,
    About,
    HideApp,
    HideOthers,
    ShowAll,
    QuitApp,
    CloseWindow,
    MinimizeWindow,
    ZoomWindow,
    MergeAllWindows,
    BringAllToFront,
    ToggleFullScreen,
    Undo,
    Redo,
    Cut,
    Copy,
    Paste,
    SelectAll,
};

struct MenuBarShortcut {
    std::string key;       // Single key equivalent (e.g. ",", "n", "[", "\t", "\x19")
    bool primary = true;   // Maps to Command on macOS, Ctrl on Windows/Linux when explicitModifiers == false
    bool explicitModifiers = false;
    bool cmd = false;
    bool shift = false;
    bool alt = false;
    bool ctrl = false;

    static MenuBarShortcut primaryKey(std::string k, bool shift = false, bool alt = false, bool ctrl = false) {
        MenuBarShortcut s;
        s.key = std::move(k);
        s.primary = true;
        s.explicitModifiers = true;
        s.cmd = true;
        s.shift = shift;
        s.alt = alt;
        s.ctrl = ctrl;
        return s;
    }
    static MenuBarShortcut custom(std::string k, bool cmd, bool shift, bool alt, bool ctrl) {
        MenuBarShortcut s;
        s.key = std::move(k);
        s.primary = false;
        s.explicitModifiers = true;
        s.cmd = cmd;
        s.shift = shift;
        s.alt = alt;
        s.ctrl = ctrl;
        return s;
    }
};

struct AppMenuItemState {
    std::string title;
    bool enabled = true;
    bool checked = false;
    bool mixed = false;
    bool hidden = false;
};

struct AppMenuItem {
    std::string id;
    std::string title;
    std::string symbol; // Optional SF Symbol name (e.g. "gearshape")
    bool separator = false;
    bool enabled = true;
    bool checked = false;
    bool mixed = false;
    bool hidden = false;
    int indentationLevel = 0;
    MenuBarRole role = MenuBarRole::None;
    MenuBarShortcut shortcut;
    std::vector<AppMenuItem> submenu;
    std::function<void()> onAction;
    std::function<void(AppMenuItemState&)> onValidate;
    std::function<void(std::vector<AppMenuItem>&)> onWillOpen;

    static AppMenuItem makeSeparator() {
        AppMenuItem item;
        item.separator = true;
        return item;
    }
};

struct AppMenu {
    std::string id;
    std::string title;
    MenuBarRole role = MenuBarRole::None;
    std::vector<AppMenuItem> items;
    std::function<void(std::vector<AppMenuItem>&)> onWillOpen;
};

struct AppMenuBar {
    std::vector<AppMenu> menus;
};

struct MenuBarCapabilities {
    bool supported = false;
    bool nativeAppMenu = false;
    bool dynamicValidation = false;
    bool systemSymbols = false;
    bool inWindowStrip = false;
    bool globalMenuSupported = false;
    bool globalMenuActive = false;
};

enum class MenuBarVisibility {
    AutoToggle,    // Default: hidden until toggled (e.g. Alt key); hides again after action or Escape
    AlwaysVisible, // Always shown inside the window (unless deferred to active Linux global menu)
    AlwaysHidden,  // Never shown in-window (shortcuts and native/global menu still work)
};

struct MenuBarToggleBinding {
    bool standaloneAlt = true; // Default: press-and-release Alt without another key
    uint32_t keyCode = 0;      // Custom virtual KeyCode (used when standaloneAlt == false)
    char ch = 0;               // Optional ASCII character (e.g. 'm')
    bool ctrl = false;
    bool alt = false;
    bool shift = false;
    bool cmd = false;

    static MenuBarToggleBinding altKey() { return MenuBarToggleBinding{}; }
    static MenuBarToggleBinding customKey(uint32_t code, bool ctrl = false, bool alt = false, bool shift = false, bool cmd = false) {
        MenuBarToggleBinding b;
        b.standaloneAlt = false;
        b.keyCode = code;
        b.ctrl = ctrl; b.alt = alt; b.shift = shift; b.cmd = cmd;
        return b;
    }
    static MenuBarToggleBinding customChar(char c, bool ctrl = false, bool alt = false, bool shift = false, bool cmd = false) {
        MenuBarToggleBinding b;
        b.standaloneAlt = false;
        b.ch = c;
        b.ctrl = ctrl; b.alt = alt; b.shift = shift; b.cmd = cmd;
        return b;
    }
};

struct MenuBarStyleConfig {
    float height = 28.0f;
    float horizontalPadding = 10.0f;
    float itemPaddingX = 9.0f;
    float itemPaddingY = 3.0f;
    float itemGap = 2.0f;
    float itemCornerRadius = 6.0f;
    float dropdownCornerRadius = 12.0f;
    float dropdownMinWidth = 216.0f;
    float dropdownRowHeight = 26.0f;
    float dropdownItemRadius = 7.0f;
    float dropdownPadding = 5.0f;
    float separatorHeight = 9.0f;
    float fontSize = 13.0f;
    FontWeight fontWeight = FontWeight::Regular;
    float dropdownFontSize = 13.0f;
    float shortcutFontSize = 12.0f;

    // Bar & dropdown menu animations (menu items themselves highlight instantaneously, zero transition!)
    float barRevealDuration = 0.14f;
    float dropdownOpenDuration = 0.12f;
    bool preferGlobalMenuOnLinux = true; // Defer in-window bar when Linux global menu registrar is active

    // Optional full color & glass customization (unset uses adaptive light/dark LiquidGlass defaults)
    std::optional<Vec4> barBackground;
    std::optional<Vec4> barTopBorder;
    std::optional<Vec4> barBottomBorder;
    std::optional<Vec4> itemTextColor;
    std::optional<Vec4> itemHoverBackground;
    std::optional<Vec4> itemHoverTextColor;
    std::optional<Vec4> itemActiveBackground;
    std::optional<Vec4> itemActiveTextColor;
    std::optional<Vec4> dropdownBackground;
    std::optional<Vec4> dropdownBorder;
    std::optional<Vec4> dropdownTextColor;
    std::optional<Vec4> dropdownDisabledTextColor;
    std::optional<Vec4> dropdownHoverBackground;
    std::optional<Vec4> dropdownHoverTextColor;
    std::optional<Vec4> dropdownShortcutColor;
    std::optional<Vec4> dropdownSeparatorColor;
    GlassStyleOverride barGlass;
    GlassStyleOverride dropdownGlass;
};

MenuBarCapabilities queryMenuBarCapabilities();
bool setApplicationMenuBar(AppMenuBar menuBar);
void clearApplicationMenuBar();
void refreshApplicationMenuBar();
void setMenuBarVisibility(MenuBarVisibility visibility);
MenuBarVisibility menuBarVisibility();
void setMenuBarToggleBinding(MenuBarToggleBinding binding);
MenuBarToggleBinding menuBarToggleBinding();
void setMenuBarStyle(MenuBarStyleConfig style);
const MenuBarStyleConfig& menuBarStyle();
void setMenuBarRevealed(bool revealed);
bool isMenuBarRevealed();
void toggleMenuBar();

// Portable native desktop notifications.
enum class NotificationPermission { Unavailable, NotDetermined, Denied, Authorized, Provisional };
enum class NotificationPostStatus { Posted, Denied, Unavailable, Failed };

struct NotificationCapabilities {
    bool supported = false;
    bool supportsPermissionQuery = false;
    bool supportsPermissionRequest = false;
    bool supportsActivationCallbacks = false;
    bool supportsForegroundPolicy = false;
};

struct ForegroundNotificationPolicy {
    bool showBanner = true;
    bool showInList = true;
    bool playSound = true;
};

struct DesktopNotificationRequest {
    std::string id;       // Optional; auto-generated if empty
    std::string title;
    std::string subtitle;
    std::string body;
    bool playSound = true;
};

struct DesktopNotificationResult {
    NotificationPostStatus status = NotificationPostStatus::Failed;
    std::string id;
    std::string message;
};

struct DesktopNotificationActivation {
    std::string id;
    std::string actionId;
};

NotificationCapabilities queryNotificationCapabilities();
void queryNotificationPermission(std::function<void(NotificationPermission, std::string)> completion);
void requestNotificationPermission(std::function<void(NotificationPermission, std::string)> completion);
void setForegroundNotificationPolicy(ForegroundNotificationPolicy policy);
void setNotificationActivationCallback(std::function<void(DesktopNotificationActivation)> callback);
void postDesktopNotification(DesktopNotificationRequest request,
                             std::function<void(DesktopNotificationResult)> completion);
void removeDesktopNotification(const std::string& id);

// Native biometric and device-owner authentication.
enum class DeviceAuthStatus { Matched, Cancelled, Failed, FallbackRequested, Unavailable };

struct DeviceAuthCapabilities {
    bool biometricsOrCompanion = false;
    bool deviceOwnerAuth = false;
    bool embeddedViewSupported = false;
    std::string biometryLabel;
    bool inlinePasswordVerification = false;
    std::string currentUserDisplayName;
};

struct DeviceAuthRequest {
    std::string reason;
    bool allowPasswordFallback = false;
    std::string fallbackTitle;
    std::string cancelTitle;
};

struct DeviceAuthResult {
    DeviceAuthStatus status = DeviceAuthStatus::Unavailable;
    std::string message;
};
using DeviceAuthCompletion = std::function<void(DeviceAuthResult)>;

DeviceAuthCapabilities queryDeviceAuthCapabilities();

// Platform session lock, sleep, and resume notifications.
enum class SystemSessionEvent {
    ScreenLocked,
    ScreenUnlocked,
    ScreenSaverStarted,
    ScreenSaverStopped,
    SessionResigned,
    SessionActivated,
    WillSleep,
    DidWake,
    DisplaysDidSleep,
    DisplaysDidWake,
};

struct SystemSessionCapabilities {
    bool screenLockEvents = false;
    bool sleepWakeEvents = false;
    bool sessionSwitchEvents = false;
};

using SystemSessionHandler = std::function<void(SystemSessionEvent)>;

SystemSessionCapabilities querySystemSessionCapabilities();
uint64_t addSystemSessionListener(SystemSessionHandler handler);
void removeSystemSessionListener(uint64_t listenerId);

// Immediate UI-thread frame submission.
// Rebuilds the window DrawList from updated state and submits a replacement frame
// without waiting for the next periodic frame tick. Note: even Presented / GpuCompleted
// / CompositorHandedOff does not guarantee that physical display scanout or an OS-level
// screenshot/sleep capture has already observed the new pixels.
enum class FrameSubmissionStatus {
    Submitted,          // Rebuilt and submitted to the backend GPU/compositor queue
    Presented,          // Backend reported GPU completion or compositor presentation handoff
    DeferredReentrancy, // Called reentrantly during an active frame; coalesced and run immediately after it finishes
    WindowHidden,       // Window is hidden, minimized, unmapped, or zero-sized
    WindowUnavailable,  // Window/renderer is detached, closed, or destroyed
    Failed,             // Backend failed to acquire a drawable/surface or submit the frame
};

enum class FrameSubmissionGuarantee {
    Unconfirmed,
    QueueSubmitted,      // Command buffer / swapchain present / swap buffers queued on UI thread
    GpuCompleted,        // Backend waited for or observed GPU completion (Metal completed handler / waitUntilCompleted / glFinish)
    CompositorHandedOff, // Surface committed/flushed to OS compositor (CATransaction flush / D3D11 Present + DwmFlush / XSync)
};

struct FrameSubmissionOptions {
    bool waitForCompletion = false; // Synchronously wait for GPU/compositor submission completion where supported
    bool allowWhileHidden = false;  // When false, hidden/minimized/unmapped windows return WindowHidden
};

struct FrameSubmissionResult {
    FrameSubmissionStatus status = FrameSubmissionStatus::WindowUnavailable;
    FrameSubmissionGuarantee guarantee = FrameSubmissionGuarantee::Unconfirmed;
    std::string message;
    bool ok() const {
        return status == FrameSubmissionStatus::Submitted ||
               status == FrameSubmissionStatus::Presented ||
               status == FrameSubmissionStatus::DeferredReentrancy;
    }
};

using FrameSubmissionCompletion = std::function<void(FrameSubmissionResult)>;

// Native sharing presenter.
enum class ShareItemKind { URL, Text, FilePath };
enum class SharePreferredEdge { MinY, MaxY, MinX, MaxX };
enum class ShareStatus { Shared, Cancelled, Unavailable, Failed };

struct ShareItem {
    ShareItemKind kind = ShareItemKind::Text;
    std::string value;
    std::string title;
};

struct ShareRequest {
    std::vector<ShareItem> items;
    Rect anchorRect{};
    SharePreferredEdge preferredEdge = SharePreferredEdge::MaxY;
};

struct ShareResult {
    ShareStatus status = ShareStatus::Unavailable;
    std::string serviceName;
    std::string message;
};
using ShareCompletion = std::function<void(ShareResult)>;

struct ShareCapabilities {
    bool supported = false;
    bool supportsAnchorRect = false;
    bool supportsCompletion = false;
};

ShareCapabilities queryShareCapabilities();

// Native accessibility integration.
struct AccessibilityNode {
    std::string identifier;
    std::string role;
    std::string label;
    std::string value;
    std::string hint;
    Rect frame{};
    bool enabled = true;
    bool focused = false;
    bool selected = false;
    bool expanded = false;
    bool secureEntry = false;
    std::function<void()> onActivate;
    std::function<void()> onIncrement;
    std::function<void()> onDecrement;
    std::function<void()> onFocus;
};

struct AccessibilityCapabilities {
    bool supported = false;
    bool supportsTreeExport = false;
    bool supportsAnnouncements = false;
    bool supportsActions = false;
    bool supportsSecureRedaction = true;
};

AccessibilityCapabilities queryAccessibilityCapabilities();

enum class WindowKind { Independent, Sheet };
struct WindowResizeOptions {
    bool animated = false;
    bool preserveTopEdge = true;
    float durationSeconds = 0.0f; // <= 0 uses platform default
};

struct PopupCanvasCapabilities {
    bool supported = false;
    bool pointerTransparent = false;
    bool preservesCaptureOnZeroAlpha = false;
};
PopupCanvasCapabilities queryPopupCanvasCapabilities();

// Native OS drag-and-drop (inbound destination and outbound source).
namespace DragOperation {
    inline constexpr uint32_t None    = 0;
    inline constexpr uint32_t Copy    = 1u << 0;
    inline constexpr uint32_t Link    = 1u << 1;
    inline constexpr uint32_t Generic = 1u << 2;
    inline constexpr uint32_t Private = 1u << 3;
    inline constexpr uint32_t Move    = 1u << 4;
    inline constexpr uint32_t Delete  = 1u << 5;
    inline constexpr uint32_t Every   = 0xFFFFFFFFu;
}

struct DragData {
    std::vector<std::string> filePaths; // Full local UTF-8 filesystem paths
    std::string url;                    // Link URL (http/https/file/etc.)
    std::string urlTitle;               // Optional title for link URL
    std::string text;                   // Plain text fragment
    std::string html;                   // Optional HTML fragment
    std::string htmlBaseUrl;
    bool isFile = false;
    bool isLink = false;
    bool isFragment = false;
    bool hasImageData = false;
};

struct DragEvent {
    float x = 0.0f, y = 0.0f; // Top-left window-local points
    uint32_t allowedOps = DragOperation::Copy;
    bool cmd = false;
    bool shift = false;
    bool alt = false;
    bool ctrl = false;
};

using DragSourceCompletion = std::function<void(uint32_t performedOp)>;
namespace detail {
struct WindowAccess;
inline void secureZeroBuffer(void* data, size_t size) {
    if (!data || size == 0) return;
    volatile unsigned char* p = static_cast<volatile unsigned char*>(data);
    while (size--) *p++ = 0;
    std::atomic_signal_fence(std::memory_order_seq_cst);
}
inline void secureZeroString(std::string& s) {
    if (!s.empty()) secureZeroBuffer(s.data(), s.size());
    s.clear();
}
}

// Abstract host interface implemented by any app built on LiquidGlassCPP.
class PlatformApp {
public:
    // Call on the UI thread. Each live window owns a distinct app and renderer.
    bool openWindow(std::shared_ptr<PlatformApp> child, WindowKind kind = WindowKind::Independent) {
        if (!child || child.get() == this || !open_ || child->open_) return false;
        auto open = open_;
        return open(std::move(child),kind);
    }
    bool closeWindow() {
        if (!close_) return false;
        auto close = close_;
        close();
        return true;
    }
    bool setWindowContentSize(float widthPt, float heightPt, WindowResizeOptions options = {}) {
        if (!resizeWindow_ || !std::isfinite(widthPt) || !std::isfinite(heightPt) ||
            widthPt <= 0.0f || heightPt <= 0.0f) return false;
        if (!std::isfinite(options.durationSeconds) || options.durationSeconds < 0.0f)
            options.durationSeconds = 0.0f;
        auto resize = resizeWindow_;
        return resize(widthPt, heightPt, options);
    }
    bool resizeWindowContent(float widthPt, float heightPt, bool animated = false, bool preserveTopEdge = true) {
        return setWindowContentSize(widthPt, heightPt, {animated, preserveTopEdge, 0.0f});
    }
    bool setWindowTitle(const std::string& title) {
        if (!setTitle_) return false;
        auto setTitle = setTitle_;
        setTitle(title);
        return true;
    }
    bool activateWindow(bool bringAppToFront = true) {
        if (!activateWindow_) return false;
        auto activate = activateWindow_;
        activate(bringAppToFront);
        return true;
    }
    // Sets the source window's presentation alpha (0..1) without hiding, unmapping,
    // releasing pointer capture, or stealing focus, while keeping any independent
    // popup canvas visible at full opacity.
    bool setWindowAlpha(float alpha, float durationSeconds = 0.0f) {
        if (!setWindowAlpha_ || !std::isfinite(alpha)) return false;
        if (!std::isfinite(durationSeconds) || durationSeconds < 0.0f) durationSeconds = 0.0f;
        alpha = clampf(alpha, 0.0f, 1.0f);
        windowAlpha_ = alpha;
        auto fn = setWindowAlpha_;
        return fn(alpha, durationSeconds);
    }
    float windowAlpha() const { return windowAlpha_; }
    bool setWindowFullscreen(bool fullscreen) {
        if (!setFullscreen_) return false;
        auto fn = setFullscreen_;
        return fn(fullscreen);
    }
    bool isWindowFullscreen() const { return windowFullscreen_; }
    bool startDragSession(const DragData& data, uint32_t allowedOps,
                          const Image* dragImage = nullptr, Vec2 imageHotspot = {},
                          DragSourceCompletion onEnded = {}) {
        if (!startDrag_) return false;
        auto fn = startDrag_;
        return fn(data, allowedOps, dragImage, imageHotspot, std::move(onEnded));
    }
    // Requests are asynchronous and window-owned. Call on the UI thread.
    // A false return means no dialog was submitted and no callback will run.
    // A submitted request completes once on the UI thread while its owner lives.
    bool showFileDialog(FileDialogOptions options, FileDialogCompletion completion) {
        if (!dialog_ || !completion || fileDialogPending() ||
            (options.mode == FileDialogMode::SaveFile && options.multiple)) return false;
        auto state = std::make_shared<DialogState>();
        state->completion = std::move(completion);
        dialogState_ = state;
        auto backend = dialog_;
        bool started = backend(std::move(options), [weak = std::weak_ptr(state)](FileDialogResult result) {
            auto current = weak.lock();
            if (!current || !current->completion) return;
            auto finish = std::exchange(current->completion, {});
            if (result.status != FileDialogStatus::Accepted) result.paths.clear();
            else if (result.paths.empty()) result.status = FileDialogStatus::Failed;
            finish(std::move(result));
        });
        if (!started) state->completion = {};
        return started;
    }
    bool fileDialogPending() const { return dialogState_ && bool(dialogState_->completion); }
    bool cancelFileDialog() {
        if (!fileDialogPending() || !cancelDialog_) return false;
        auto cancel = cancelDialog_;
        cancel();
        return true;
    }
    bool requestDeviceAuth(DeviceAuthRequest request, DeviceAuthCompletion completion) {
        if (!auth_ || !completion || deviceAuthPending()) return false;
        auto state = std::make_shared<AuthState>();
        state->completion = std::move(completion);
        authState_ = state;
        auto backend = auth_;
        bool started = backend(std::move(request), [weak = std::weak_ptr(state)](DeviceAuthResult result) {
            auto current = weak.lock();
            if (!current || !current->completion) return;
            auto finish = std::exchange(current->completion, {});
            finish(std::move(result));
        });
        if (!started) state->completion = {};
        return started;
    }
    bool deviceAuthPending() const { return authState_ && bool(authState_->completion); }
    bool cancelDeviceAuth() {
        if (!deviceAuthPending() || !cancelAuth_) return false;
        auto cancel = cancelAuth_;
        cancel();
        return true;
    }
    bool setEmbeddedAuthView(std::optional<Rect> boundsPt) {
        if (!setEmbeddedAuth_) return false;
        auto fn = setEmbeddedAuth_;
        return fn(boundsPt);
    }
    bool verifyCurrentUserPassword(std::string password, DeviceAuthCompletion completion) {
        if (!passwordVerify_ || !completion || passwordVerificationPending()) {
            detail::secureZeroString(password);
            return false;
        }
        auto state = std::make_shared<AuthState>();
        state->completion = std::move(completion);
        passwordState_ = state;
        auto backend = passwordVerify_;
        bool started = backend(std::move(password), [weak = std::weak_ptr(state)](DeviceAuthResult result) {
            auto current = weak.lock();
            if (!current || !current->completion) return;
            auto finish = std::exchange(current->completion, {});
            finish(std::move(result));
        });
        if (!started) state->completion = {};
        return started;
    }
    bool passwordVerificationPending() const { return passwordState_ && bool(passwordState_->completion); }
    bool cancelPasswordVerification() {
        if (!passwordVerificationPending() || !cancelPasswordVerify_) return false;
        auto cancel = cancelPasswordVerify_;
        cancel();
        return true;
    }
    bool showSharePicker(ShareRequest request, ShareCompletion completion = {}) {
        if (!share_ || request.items.empty()) return false;
        auto fn = share_;
        return fn(std::move(request), std::move(completion));
    }
    bool setAccessibilityNodes(std::vector<AccessibilityNode> nodes) {
        for (auto& n : nodes) {
            if (n.secureEntry || n.role == "secureTextField") {
                n.secureEntry = true;
                n.role = "secureTextField";
                n.value.clear();
            }
        }
        accessibilityNodes_ = std::move(nodes);
        if (!setA11yNodes_) return false;
        auto fn = setA11yNodes_;
        return fn(accessibilityNodes_);
    }
    const std::vector<AccessibilityNode>& accessibilityNodes() const { return accessibilityNodes_; }
    bool announceAccessibility(const std::string& message) {
        if (!announceA11y_ || message.empty()) return false;
        auto fn = announceA11y_;
        return fn(message);
    }
    FrameSubmissionResult requestImmediateFrame(FrameSubmissionOptions options = {},
                                                FrameSubmissionCompletion completion = {}) {
        if (!immediateFrame_) {
            FrameSubmissionResult res{FrameSubmissionStatus::WindowUnavailable,
                                      FrameSubmissionGuarantee::Unconfirmed,
                                      "Window is unavailable or detached"};
            if (completion) completion(res);
            return res;
        }
        if (inFrame_) {
            deferredFramePending_ = true;
            deferredFrameOptions_.waitForCompletion |= options.waitForCompletion;
            deferredFrameOptions_.allowWhileHidden |= options.allowWhileHidden;
            if (completion) deferredFrameCompletions_.push_back(std::move(completion));
            return {FrameSubmissionStatus::DeferredReentrancy,
                    FrameSubmissionGuarantee::Unconfirmed,
                    "Coalesced reentrant immediate frame request"};
        }
        inFrame_ = true;
        auto fn = immediateFrame_;
        FrameSubmissionResult res = fn(options, std::move(completion));
        inFrame_ = false;
        drainDeferredImmediateFrames();
        return res;
    }
    bool immediateFrameInProgress() const { return inFrame_; }
    const SystemPreferences& systemPreferences() const { return preferences_; }
    bool prefersReducedMotion() const { return preferences_.reduceMotion.value_or(false); }
    float displayHeadroom() const { return displayHeadroom_; }
    virtual void onDisplayHeadroomChanged(float) {}
    virtual void onSystemPreferencesChanged(const SystemPreferences&) {}
    virtual void onSystemSessionEvent(SystemSessionEvent) {}
    virtual void onWindowFullscreenChanged(bool) {}
    virtual uint32_t onDragEntered(const DragEvent&, const DragData&) { return DragOperation::None; }
    virtual uint32_t onDragUpdated(const DragEvent&, const DragData&) { return DragOperation::None; }
    virtual void onDragExited() {}
    virtual bool onDragPerformed(const DragEvent&, const DragData&) { return false; }
    virtual void onWindowClosed() {}
    virtual ~PlatformApp() = default;
    virtual const WindowConfig& windowConfig() const = 0;
    virtual void setViewport(float widthPt, float heightPt) = 0;
    virtual void setWindowActionCallback(std::function<void(int)> cb) = 0;
    virtual bool isEmptyTitlebar(float x, float y) const = 0;
    virtual void onInput(const InputEvent& ev) = 0;
    virtual void tick(float dt) = 0;
    virtual void buildDrawList(DrawList& out, MetalRenderer& renderer) = 0;
private:
    friend struct detail::WindowAccess;
    std::function<bool(std::shared_ptr<PlatformApp>,WindowKind)> open_;
    std::function<void()> close_;
    std::function<bool(float, float, WindowResizeOptions)> resizeWindow_;
    std::function<void(const std::string&)> setTitle_;
    std::function<void(bool)> activateWindow_;
    std::function<bool(float, float)> setWindowAlpha_;
    float windowAlpha_ = 1.0f;
    std::function<bool(bool)> setFullscreen_;
    bool windowFullscreen_ = false;
    std::function<bool(const DragData&, uint32_t, const Image*, Vec2, DragSourceCompletion)> startDrag_;
    struct DialogState { FileDialogCompletion completion; };
    std::shared_ptr<DialogState> dialogState_;
    std::function<bool(FileDialogOptions, FileDialogCompletion)> dialog_;
    std::function<void()> cancelDialog_;
    struct AuthState { DeviceAuthCompletion completion; };
    std::shared_ptr<AuthState> authState_;
    std::function<bool(DeviceAuthRequest, DeviceAuthCompletion)> auth_;
    std::function<void()> cancelAuth_;
    std::function<bool(std::optional<Rect>)> setEmbeddedAuth_;
    std::shared_ptr<AuthState> passwordState_;
    std::function<bool(std::string, DeviceAuthCompletion)> passwordVerify_;
    std::function<void()> cancelPasswordVerify_;
    std::function<bool(ShareRequest, ShareCompletion)> share_;
    std::vector<AccessibilityNode> accessibilityNodes_;
    std::function<bool(const std::vector<AccessibilityNode>&)> setA11yNodes_;
    std::function<bool(const std::string&)> announceA11y_;
    std::function<FrameSubmissionResult(FrameSubmissionOptions, FrameSubmissionCompletion)> immediateFrame_;
    bool inFrame_ = false;
    bool deferredFramePending_ = false;
    FrameSubmissionOptions deferredFrameOptions_{};
    std::vector<FrameSubmissionCompletion> deferredFrameCompletions_;
    SystemPreferences preferences_;
    float displayHeadroom_ = 1.0f;

    void drainDeferredImmediateFrames() {
        constexpr int kMaxCoalescedPasses = 2;
        int pass = 0;
        while (deferredFramePending_ && immediateFrame_ && !inFrame_) {
            deferredFramePending_ = false;
            auto opts = std::exchange(deferredFrameOptions_, {});
            auto completions = std::exchange(deferredFrameCompletions_, {});
            if (pass >= kMaxCoalescedPasses) {
                FrameSubmissionResult fail{FrameSubmissionStatus::Failed,
                                           FrameSubmissionGuarantee::Unconfirmed,
                                           "Exceeded maximum reentrant immediate frame passes"};
                for (auto& cb : completions) if (cb) cb(fail);
                break;
            }
            ++pass;
            auto fanout = [list = std::move(completions)](FrameSubmissionResult r) mutable {
                for (auto& cb : list) if (cb) cb(r);
            };
            inFrame_ = true;
            auto fn = immediateFrame_;
            fn(opts, std::move(fanout));
            inFrame_ = false;
        }
    }
};

namespace detail {
struct WindowAccess {
    template<class Open, class Close> static void attach(PlatformApp& app, Open open, Close close) {
        app.open_ = std::move(open);
        app.close_ = std::move(close);
    }
    template<class Resize, class SetTitle, class Activate>
    static void attachWindowManagement(PlatformApp& app, Resize resize, SetTitle setTitle, Activate activate) {
        app.resizeWindow_ = std::move(resize);
        app.setTitle_ = std::move(setTitle);
        app.activateWindow_ = std::move(activate);
    }
    template<class SetAlpha>
    static void attachWindowAlpha(PlatformApp& app, SetAlpha setAlpha) {
        app.setWindowAlpha_ = std::move(setAlpha);
        app.windowAlpha_ = 1.0f;
    }
    template<class SetFullscreen>
    static void attachFullscreen(PlatformApp& app, SetFullscreen setFullscreen) {
        app.setFullscreen_ = std::move(setFullscreen);
        app.windowFullscreen_ = false;
    }
    static void updateFullscreen(PlatformApp& app, bool fullscreen) {
        if (app.windowFullscreen_ == fullscreen) return;
        app.windowFullscreen_ = fullscreen;
        app.onWindowFullscreenChanged(fullscreen);
    }
    template<class StartDrag>
    static void attachDragSource(PlatformApp& app, StartDrag startDrag) {
        app.startDrag_ = std::move(startDrag);
    }
    template<class Dialog, class Cancel> static void attachDialogs(PlatformApp& app, Dialog dialog, Cancel cancel) {
        app.dialog_ = std::move(dialog);
        app.cancelDialog_ = std::move(cancel);
    }
    template<class Auth, class Cancel, class Embedded>
    static void attachDeviceAuth(PlatformApp& app, Auth auth, Cancel cancel, Embedded embedded) {
        app.auth_ = std::move(auth);
        app.cancelAuth_ = std::move(cancel);
        app.setEmbeddedAuth_ = std::move(embedded);
    }
    template<class Verify, class Cancel>
    static void attachPasswordVerification(PlatformApp& app, Verify verify, Cancel cancel) {
        app.passwordVerify_ = std::move(verify);
        app.cancelPasswordVerify_ = std::move(cancel);
    }
    template<class Share>
    static void attachSharing(PlatformApp& app, Share share) {
        app.share_ = std::move(share);
    }
    template<class SetNodes, class Announce>
    static void attachAccessibility(PlatformApp& app, SetNodes setNodes, Announce announce) {
        app.setA11yNodes_ = std::move(setNodes);
        app.announceA11y_ = std::move(announce);
    }
    template<class Submit>
    static void attachImmediateFrame(PlatformApp& app, Submit submit) {
        app.immediateFrame_ = std::move(submit);
    }
    struct FrameScope {
        PlatformApp* app = nullptr;
        bool active = false;
        explicit FrameScope(PlatformApp* target) : app(target) {
            if (app && !app->inFrame_) {
                app->inFrame_ = true;
                active = true;
            }
        }
        ~FrameScope() {
            if (app && active) {
                app->inFrame_ = false;
                app->drainDeferredImmediateFrames();
            }
        }
        FrameScope(const FrameScope&) = delete;
        FrameScope& operator=(const FrameScope&) = delete;
    };
    static void updatePreferences(PlatformApp& app, SystemPreferences value) {
        if (app.preferences_ == value) return;
        app.preferences_ = value;
        app.onSystemPreferencesChanged(value);
    }
    static void updateDisplayHeadroom(PlatformApp& app, float headroom) {
        float value = std::isfinite(headroom) ? std::max(1.0f, headroom) : 1.0f;
        if (std::fabs(value - app.displayHeadroom_) < .001f) return;
        app.displayHeadroom_ = value;
        app.onDisplayHeadroomChanged(value);
    }
    static void detachDialogs(PlatformApp& app) {
        auto pending = app.fileDialogPending();
        if (app.dialogState_) app.dialogState_->completion = {};
        app.dialogState_.reset();
        app.dialog_ = {};
        auto cancel = std::exchange(app.cancelDialog_, {});
        if (pending && cancel) cancel();
    }
    static void detachPasswordVerification(PlatformApp& app) {
        auto pending = app.passwordVerificationPending();
        if (app.passwordState_) app.passwordState_->completion = {};
        app.passwordState_.reset();
        app.passwordVerify_ = {};
        auto cancel = std::exchange(app.cancelPasswordVerify_, {});
        if (pending && cancel) cancel();
    }
    static void detachDeviceAuth(PlatformApp& app) {
        auto pending = app.deviceAuthPending();
        if (app.authState_) app.authState_->completion = {};
        app.authState_.reset();
        app.auth_ = {};
        auto cancel = std::exchange(app.cancelAuth_, {});
        if (pending && cancel) cancel();
        auto embedded = std::exchange(app.setEmbeddedAuth_, {});
        if (embedded) embedded(std::nullopt);
        detachPasswordVerification(app);
    }
    static void notifySystemSessionEvent(PlatformApp& app, SystemSessionEvent event) {
        app.onSystemSessionEvent(event);
    }
    static uint64_t addSystemSessionListenerInternal(SystemSessionHandler handler) {
        if (!handler) return 0;
        auto& reg = systemSessionRegistry();
        std::lock_guard<std::mutex> lk(reg.mu);
        uint64_t id = ++reg.nextId;
        reg.listeners.push_back({id, std::move(handler)});
        return id;
    }
    static void removeSystemSessionListenerInternal(uint64_t id) {
        if (id == 0) return;
        auto& reg = systemSessionRegistry();
        std::lock_guard<std::mutex> lk(reg.mu);
        reg.listeners.erase(
            std::remove_if(reg.listeners.begin(), reg.listeners.end(),
                           [id](const auto& item) { return item.first == id; }),
            reg.listeners.end());
    }
    static void registerSessionApp(PlatformApp* app) {
        if (!app) return;
        auto& reg = systemSessionRegistry();
        std::lock_guard<std::mutex> lk(reg.mu);
        if (std::find(reg.apps.begin(), reg.apps.end(), app) == reg.apps.end())
            reg.apps.push_back(app);
    }
    static void unregisterSessionApp(PlatformApp* app) {
        if (!app) return;
        auto& reg = systemSessionRegistry();
        std::lock_guard<std::mutex> lk(reg.mu);
        reg.apps.erase(std::remove(reg.apps.begin(), reg.apps.end(), app), reg.apps.end());
    }
    static void dispatchSystemSessionEvent(SystemSessionEvent event) {
        std::vector<SystemSessionHandler> listeners;
        std::vector<PlatformApp*> apps;
        {
            auto& reg = systemSessionRegistry();
            std::lock_guard<std::mutex> lk(reg.mu);
            listeners.reserve(reg.listeners.size());
            for (const auto& item : reg.listeners) listeners.push_back(item.second);
            apps = reg.apps;
        }
        for (auto& fn : listeners) {
            if (fn) fn(event);
        }
        for (auto* app : apps) {
            if (app) app->onSystemSessionEvent(event);
        }
    }
    static void detach(PlatformApp& app) {
        unregisterSessionApp(&app);
        detachDialogs(app);
        detachDeviceAuth(app);
        app.share_ = {};
        app.setA11yNodes_ = {};
        app.announceA11y_ = {};
        app.accessibilityNodes_.clear();
        app.immediateFrame_ = {};
        app.deferredFramePending_ = false;
        app.deferredFrameOptions_ = {};
        auto pendingFrameCbs = std::exchange(app.deferredFrameCompletions_, {});
        for (auto& cb : pendingFrameCbs) {
            if (cb) cb({FrameSubmissionStatus::WindowUnavailable,
                        FrameSubmissionGuarantee::Unconfirmed,
                        "Window detached before deferred frame ran"});
        }
        app.open_ = {};
        app.close_ = {};
        app.resizeWindow_ = {};
        app.setTitle_ = {};
        app.activateWindow_ = {};
        app.setWindowAlpha_ = {};
        app.windowAlpha_ = 1.0f;
        app.setFullscreen_ = {};
        app.windowFullscreen_ = false;
        app.startDrag_ = {};
        app.setWindowActionCallback({});
        app.onWindowClosed();
    }
private:
    struct SystemSessionRegistry {
        std::mutex mu;
        uint64_t nextId = 0;
        std::vector<std::pair<uint64_t, SystemSessionHandler>> listeners;
        std::vector<PlatformApp*> apps;
    };
    static SystemSessionRegistry& systemSessionRegistry() {
        static SystemSessionRegistry reg;
        return reg;
    }
};
// Direct synchronous OS-backed verification helper used by backends and automated tests.
DeviceAuthResult verifyCurrentUserPasswordDirect(std::string password);
#if defined(_WIN32)
bool verifyWindowsSidMatchesCurrentUser(const void* sid);
#endif
}

struct AppLifecycleConfig {
    bool keepAliveWithoutWindows = false;       // Default preserves exit-on-last-window-close
    float backgroundTickIntervalSeconds = 1.0f; // Cadence for onBackgroundTick on the UI thread
    std::function<void(float dt)> onBackgroundTick;
    std::function<void(bool hasVisibleWindows)> onReopen;
    std::function<bool()> onQuitRequested;      // Return false to cancel quit
    std::function<void()> onWillTerminate;      // Invoked at most once during shutdown
};

// Launches the native frameless GPU-accelerated window hosting `app` (Metal / D3D11 / OpenGL).
int runPlatformApp(PlatformApp& app);
int runPlatformApp(PlatformApp& app, AppLifecycleConfig lifecycle);

// Application-level window/lifecycle helpers usable even when zero windows are open.
bool openApplicationWindow(std::shared_ptr<PlatformApp> window);
void requestApplicationQuit();
void triggerApplicationReopen();
size_t liveWindowCount();

// Runs a non-activating offscreen headless session for automated tests and PNG captures.
int runHeadlessSession(PlatformApp& app, float scaleFactor,
                       const std::function<int(MetalRenderer&)>& fn);

} // namespace lg
