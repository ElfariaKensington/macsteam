// Included by elements.hpp
#pragma once
#include <cctype>

namespace lg {

// Reusable in-window LiquidGlass menu strip + animated dropdowns (Windows & Linux, or custom hosts).
// Menu bar reveal and dropdown menu open animate smoothly; individual menu items highlight instantaneously.
class AppMenuBarView {
public:
    struct TopItemPaintContext {
        size_t index = 0;
        const std::string& title;
        Rect rect{};
        bool hovered = false;
        bool active = false;
    };
    struct DropdownItemPaintContext {
        size_t depth = 0;
        size_t index = 0;
        const AppMenuItem& item;
        const AppMenuItemState& state;
        std::string shortcutText;
        Rect rect{};
        bool hovered = false;
        bool hasSubmenu = false;
    };

    MenuBarStyleConfig style{};
    MenuBarVisibility visibility = MenuBarVisibility::AutoToggle;
    MenuBarToggleBinding toggleBinding = MenuBarToggleBinding::altKey();
    bool deferredToGlobalMenu = false; // True on Linux when a desktop global menu owns the bar

    std::function<void(Rect, float alpha, const ElementContext&, DrawList&)> customBarBackground;
    std::function<void(const TopItemPaintContext&, float alpha, const ElementContext&, DrawList&, Renderer&)> customTopItemPainter;
    std::function<void(const DropdownItemPaintContext&, float alpha, const ElementContext&, DrawList&, Renderer&)> customDropdownItemPainter;

private:
    struct ResolvedItem {
        AppMenuItem spec;
        AppMenuItemState state;
        std::string shortcutText;
        bool hasSubmenu = false;
        Rect rect{};
    };
    struct OpenLevel {
        std::vector<ResolvedItem> items;
        Rect panelRect{};
        int hoveredIndex = -1;
        int openSubmenuIndex = -1;
        float openProgress = 0.0f; // Animates the dropdown panel itself, never item hover
    };

    AppMenuBar menuBar_;
    std::vector<Rect> topRects_;
    Rect barFrame_{};
    bool revealed_ = false;
    float barProgress_ = 0.0f;
    int hoveredTop_ = -1;
    int openTop_ = -1;
    std::vector<OpenLevel> levels_;
    float lastViewportW_ = 1280.0f;
    float lastViewportH_ = 840.0f;

    static char lowerAscii(char c) {
        return (c >= 'A' && c <= 'Z') ? char(c - 'A' + 'a') : c;
    }

    static std::string formatShortcutText(const AppMenuItem& item) {
        std::string key = item.shortcut.key;
        bool ctrl = item.shortcut.ctrl;
        bool alt = item.shortcut.alt;
        bool shift = item.shortcut.shift;
        bool cmd = item.shortcut.cmd;
        bool primary = item.shortcut.primary;
        if (key.empty() && item.role != MenuBarRole::None) {
            using R = MenuBarRole;
            primary = true;
            switch (item.role) {
                case R::QuitApp:          key = "q"; break;
                case R::CloseWindow:      key = "w"; break;
                case R::MinimizeWindow:   key = "m"; break;
                case R::Undo:             key = "z"; break;
                case R::Redo:             key = "z"; shift = true; break;
                case R::Cut:              key = "x"; break;
                case R::Copy:             key = "c"; break;
                case R::Paste:            key = "v"; break;
                case R::SelectAll:        key = "a"; break;
                case R::ToggleFullScreen: key = "F11"; primary = false; break;
                default: break;
            }
        }
        if (key.empty()) return {};
#ifdef __APPLE__
        std::string out;
        if (ctrl) out += "⌃";
        if (alt) out += "⌥";
        if (shift) out += "⇧";
        if (cmd || primary) out += "⌘";
#else
        std::string out;
        if (ctrl || primary || cmd) out += "Ctrl+";
        if (alt) out += "Alt+";
        if (shift) out += "Shift+";
#endif
        if (key == "\t") out += "Tab";
        else if (key == "\x19") out += "Tab";
        else if (key.size() == 1 && key[0] >= 'a' && key[0] <= 'z') out.push_back(char(key[0] - 'a' + 'A'));
        else out += key;
        return out;
    }

    static bool shortcutMatchesEvent(const AppMenuItem& item, const InputEvent& ev) {
        if (ev.type != InputEvent::KeyDown || item.separator) return false;
        std::string key = item.shortcut.key;
        bool wantCtrl = item.shortcut.ctrl;
        bool wantAlt = item.shortcut.alt;
        bool wantShift = item.shortcut.shift;
        bool wantCmd = item.shortcut.cmd;
        bool primary = item.shortcut.primary;
        bool explicitMods = item.shortcut.explicitModifiers;
        if (key.empty() && item.role != MenuBarRole::None) {
            using R = MenuBarRole;
            primary = true;
            explicitMods = false;
            switch (item.role) {
                case R::QuitApp:        key = "q"; break;
                case R::CloseWindow:    key = "w"; break;
                case R::MinimizeWindow: key = "m"; break;
                case R::Undo:           key = "z"; break;
                case R::Redo:           key = "z"; wantShift = true; break;
                case R::Cut:            key = "x"; break;
                case R::Copy:           key = "c"; break;
                case R::Paste:          key = "v"; break;
                case R::SelectAll:      key = "a"; break;
                default: break;
            }
        }
        if (key.empty()) return false;
#ifdef __APPLE__
        bool reqCmd = explicitMods ? (wantCmd || primary) : primary;
        bool reqCtrl = wantCtrl;
#else
        bool reqCmd = false;
        bool reqCtrl = explicitMods ? (wantCtrl || primary || wantCmd) : primary;
#endif
        if (ev.ctrl != reqCtrl || ev.alt != wantAlt || ev.shift != wantShift || ev.cmd != reqCmd) return false;
        if (key == "\t" || key == "\x19") return ev.keyCode == KeyCode::Tab;
        if (key.size() == 1) {
            char target = lowerAscii(key[0]);
            char got = ev.ch ? lowerAscii(ev.ch) : (!ev.text.empty() ? lowerAscii(ev.text[0]) : 0);
            return got != 0 && got == target;
        }
        return false;
    }

    static AppMenuItemState validateItem(const AppMenuItem& item) {
        AppMenuItemState st;
        st.title = item.title;
        st.enabled = item.enabled;
        st.checked = item.checked;
        st.mixed = item.mixed;
        st.hidden = item.hidden;
        if (item.onValidate) {
            auto cb = item.onValidate;
            cb(st);
        }
        return st;
    }

    static bool dispatchInItems(std::vector<AppMenuItem>& items, const InputEvent& ev) {
        for (auto& item : items) {
            if (item.separator) continue;
            if (!item.submenu.empty() || item.onWillOpen) {
                if (item.onWillOpen) {
                    auto openCb = item.onWillOpen;
                    openCb(item.submenu);
                }
                if (dispatchInItems(item.submenu, ev)) return true;
                continue;
            }
            if (!shortcutMatchesEvent(item, ev)) continue;
            auto st = validateItem(item);
            if (st.hidden || !st.enabled) return false;
            if (item.onAction) {
                auto cb = item.onAction;
                cb();
                return true;
            }
        }
        return false;
    }

    OpenLevel buildLevel(std::vector<AppMenuItem>& items, float anchorX, float anchorY,
                         float parentRight, Renderer* r) {
        OpenLevel lvl;
        float maxTextW = 0.0f;
        float maxShortcutW = 0.0f;
        for (const auto& item : items) {
            if (item.separator) {
                ResolvedItem ri;
                ri.spec = item;
                lvl.items.push_back(std::move(ri));
                continue;
            }
            AppMenuItemState st = validateItem(item);
            if (st.hidden) continue;
            ResolvedItem ri;
            ri.spec = item;
            ri.state = std::move(st);
            ri.hasSubmenu = !item.submenu.empty() || bool(item.onWillOpen);
            ri.shortcutText = ri.hasSubmenu ? "▸" : formatShortcutText(item);
            float tw = r ? r->measureTextWidth(ri.state.title, style.dropdownFontSize, FontWeight::Regular)
                         : (float)ri.state.title.size() * style.dropdownFontSize * 0.56f;
            float sw = ri.shortcutText.empty() ? 0.0f
                     : (r ? r->measureTextWidth(ri.shortcutText, style.shortcutFontSize, FontWeight::Regular)
                          : (float)ri.shortcutText.size() * style.shortcutFontSize * 0.56f);
            maxTextW = std::max(maxTextW, tw);
            maxShortcutW = std::max(maxShortcutW, sw);
            lvl.items.push_back(std::move(ri));
        }

        // Trim leading/trailing/duplicate separators
        std::vector<ResolvedItem> cleaned;
        for (auto& ri : lvl.items) {
            if (ri.spec.separator) {
                if (cleaned.empty() || cleaned.back().spec.separator) continue;
            }
            cleaned.push_back(std::move(ri));
        }
        while (!cleaned.empty() && cleaned.back().spec.separator) cleaned.pop_back();
        lvl.items = std::move(cleaned);

        float panelW = std::max(style.dropdownMinWidth, 26.0f + maxTextW + (maxShortcutW > 0 ? 28.0f + maxShortcutW : 16.0f));
        float panelH = style.dropdownPadding * 2.0f;
        for (const auto& ri : lvl.items) {
            panelH += ri.spec.separator ? style.separatorHeight : style.dropdownRowHeight;
        }
        panelH = std::max(panelH, style.dropdownRowHeight + style.dropdownPadding * 2.0f);

        float px = anchorX;
        if (px + panelW > lastViewportW_ - 6.0f) {
            px = (parentRight > 0.0f) ? (parentRight - panelW) : (lastViewportW_ - panelW - 6.0f);
        }
        px = std::max(6.0f, px);
        float py = anchorY;
        if (py + panelH > lastViewportH_ - 6.0f) {
            py = std::max(6.0f, lastViewportH_ - panelH - 6.0f);
        }
        lvl.panelRect = {px, py, panelW, panelH};

        float ry = py + style.dropdownPadding;
        for (auto& ri : lvl.items) {
            float rh = ri.spec.separator ? style.separatorHeight : style.dropdownRowHeight;
            ri.rect = {px + style.dropdownPadding, ry, panelW - style.dropdownPadding * 2.0f, rh};
            ry += rh;
        }
        lvl.openProgress = style.dropdownOpenDuration <= 0.001f ? 1.0f : 0.0f;
        return lvl;
    }

    void openTopMenu(int idx, Renderer* r = nullptr) {
        if (idx < 0 || idx >= (int)menuBar_.menus.size()) {
            closeDropdown();
            return;
        }
        openTop_ = idx;
        auto& top = menuBar_.menus[(size_t)idx];
        if (top.onWillOpen) {
            auto cb = top.onWillOpen;
            cb(top.items);
        }
        float ax = (idx < (int)topRects_.size()) ? topRects_[(size_t)idx].x : barFrame_.x + style.horizontalPadding;
        float ay = barFrame_.bottom() + 2.0f;
        levels_.clear();
        levels_.push_back(buildLevel(top.items, ax, ay, 0.0f, r));
    }

    void openSubmenuAt(size_t levelIdx, int itemIdx, Renderer* r = nullptr) {
        if (levelIdx >= levels_.size()) return;
        levels_.resize(levelIdx + 1);
        auto& lvl = levels_[levelIdx];
        lvl.openSubmenuIndex = -1;
        if (itemIdx < 0 || itemIdx >= (int)lvl.items.size()) return;
        auto& ri = lvl.items[(size_t)itemIdx];
        if (!ri.hasSubmenu || !ri.state.enabled) return;
        if (ri.spec.onWillOpen) {
            auto cb = ri.spec.onWillOpen;
            cb(ri.spec.submenu);
        }
        lvl.openSubmenuIndex = itemIdx;
        levels_.push_back(buildLevel(ri.spec.submenu, lvl.panelRect.right() - 2.0f,
                                     ri.rect.y - style.dropdownPadding, lvl.panelRect.x + 2.0f, r));
    }

    void activateResolvedItem(const ResolvedItem& ri) {
        if (ri.spec.separator || !ri.state.enabled || ri.hasSubmenu) return;
        auto action = ri.spec.onAction;
        closeDropdown();
        if (visibility == MenuBarVisibility::AutoToggle) {
            revealed_ = false;
        }
        if (action) action();
    }

    int nextEnabledIndex(const OpenLevel& lvl, int start, int dir) const {
        if (lvl.items.empty()) return -1;
        int n = (int)lvl.items.size();
        for (int step = 0; step < n; ++step) {
            int i = (start + dir * (step + 1) + n * 2) % n;
            const auto& it = lvl.items[(size_t)i];
            if (!it.spec.separator && it.state.enabled) return i;
        }
        return -1;
    }

public:
    void setMenuBar(AppMenuBar bar) {
        menuBar_ = std::move(bar);
        closeDropdown();
    }
    void clearMenuBar() {
        menuBar_.menus.clear();
        closeDropdown();
    }
    const AppMenuBar& menuBar() const { return menuBar_; }
    bool hasMenus() const { return !menuBar_.menus.empty(); }

    bool shouldShowBar() const {
        if (menuBar_.menus.empty()) return false;
        if (visibility == MenuBarVisibility::AlwaysHidden) return false;
        if (deferredToGlobalMenu && style.preferGlobalMenuOnLinux && visibility != MenuBarVisibility::AlwaysVisible)
            return false;
        if (visibility == MenuBarVisibility::AlwaysVisible) return true;
        return revealed_ || openTop_ >= 0;
    }

    void setRevealed(bool on) {
        if (visibility == MenuBarVisibility::AlwaysHidden) on = false;
        revealed_ = on;
        if (!on) closeDropdown();
    }
    bool isRevealed() const { return shouldShowBar(); }
    void toggleRevealed() {
        if (visibility == MenuBarVisibility::AlwaysVisible || visibility == MenuBarVisibility::AlwaysHidden) return;
        setRevealed(!revealed_);
    }

    bool isDropdownOpen() const { return openTop_ >= 0 && !levels_.empty(); }
    int openMenuIndex() const { return openTop_; }
    int hoveredTopIndex() const { return hoveredTop_; }

    void closeDropdown() {
        openTop_ = -1;
        levels_.clear();
    }

    float occupiedHeight() const {
        if (barProgress_ <= 0.001f) return 0.0f;
        float t = barProgress_;
        float eased = 1.0f - (1.0f - t) * (1.0f - t) * (1.0f - t);
        return style.height * eased;
    }

    void tick(float dt, bool reduceMotion = false) {
        bool targetBar = shouldShowBar();
        if (reduceMotion || style.barRevealDuration <= 0.001f) {
            barProgress_ = targetBar ? 1.0f : 0.0f;
        } else {
            float step = std::max(0.0f, dt) / style.barRevealDuration;
            barProgress_ = targetBar ? std::min(1.0f, barProgress_ + step)
                                     : std::max(0.0f, barProgress_ - step);
        }
        for (auto& lvl : levels_) {
            if (reduceMotion || style.dropdownOpenDuration <= 0.001f) {
                lvl.openProgress = 1.0f;
            } else {
                lvl.openProgress = std::min(1.0f, lvl.openProgress + std::max(0.0f, dt) / style.dropdownOpenDuration);
            }
        }
    }

    bool matchesCustomToggle(const InputEvent& ev) const {
        if (ev.type != InputEvent::KeyDown || toggleBinding.standaloneAlt) return false;
        if (ev.ctrl != toggleBinding.ctrl || ev.alt != toggleBinding.alt ||
            ev.shift != toggleBinding.shift || ev.cmd != toggleBinding.cmd) return false;
        if (toggleBinding.keyCode != 0 && ev.keyCode == toggleBinding.keyCode) return true;
        if (toggleBinding.ch != 0) {
            char got = ev.ch ? lowerAscii(ev.ch) : (!ev.text.empty() ? lowerAscii(ev.text[0]) : 0);
            if (got == lowerAscii(toggleBinding.ch)) return true;
        }
        return false;
    }

    void handleStandaloneAltToggle() {
        if (!toggleBinding.standaloneAlt || menuBar_.menus.empty()) return;
        if (visibility != MenuBarVisibility::AutoToggle) return;
        toggleRevealed();
    }

    // Dispatches shortcuts even when the bar is hidden.
    bool dispatchShortcut(const InputEvent& ev) {
        if (ev.type != InputEvent::KeyDown || menuBar_.menus.empty()) return false;
        if (matchesCustomToggle(ev)) {
            toggleRevealed();
            return true;
        }
        for (auto& top : menuBar_.menus) {
            if (top.onWillOpen) {
                auto cb = top.onWillOpen;
                cb(top.items);
            }
            if (dispatchInItems(top.items, ev)) return true;
        }
        return false;
    }

    void layoutTopBar(Rect stripRect, Renderer* r = nullptr) {
        barFrame_ = stripRect;
        topRects_.clear();
        topRects_.reserve(menuBar_.menus.size());
        float x = stripRect.x + style.horizontalPadding;
        float itemH = std::max(16.0f, stripRect.h - style.itemPaddingY * 2.0f);
        float y = stripRect.y + (stripRect.h - itemH) * 0.5f;
        for (const auto& top : menuBar_.menus) {
            float tw = r ? r->measureTextWidth(top.title, style.fontSize, style.fontWeight)
                         : (float)top.title.size() * style.fontSize * 0.56f;
            float w = tw + style.itemPaddingX * 2.0f;
            topRects_.push_back({x, y, w, itemH});
            x += w + style.itemGap;
        }
    }

    bool input(const InputEvent& ev, Renderer* r = nullptr) {
        if (ev.type == InputEvent::FocusLost || ev.type == InputEvent::Cancel) {
            hoveredTop_ = -1;
            closeDropdown();
            if (visibility == MenuBarVisibility::AutoToggle) revealed_ = false;
            return false;
        }
        if (ev.type == InputEvent::PointerLeave) {
            hoveredTop_ = -1;
            for (auto& lvl : levels_) lvl.hoveredIndex = -1;
            return false;
        }

        bool barActive = shouldShowBar() || barProgress_ > 0.05f;
        if (ev.type == InputEvent::KeyDown) {
            if (isDropdownOpen()) {
                if (ev.keyCode == KeyCode::Escape) {
                    closeDropdown();
                    if (visibility == MenuBarVisibility::AutoToggle) revealed_ = false;
                    return true;
                }
                auto& activeLvl = levels_.back();
                if (ev.keyCode == KeyCode::DownArrow) {
                    activeLvl.hoveredIndex = nextEnabledIndex(activeLvl, activeLvl.hoveredIndex, 1);
                    return true;
                }
                if (ev.keyCode == KeyCode::UpArrow) {
                    int start = activeLvl.hoveredIndex < 0 ? 0 : activeLvl.hoveredIndex;
                    activeLvl.hoveredIndex = nextEnabledIndex(activeLvl, start, -1);
                    return true;
                }
                if (ev.keyCode == KeyCode::RightArrow) {
                    if (activeLvl.hoveredIndex >= 0 && activeLvl.hoveredIndex < (int)activeLvl.items.size() &&
                        activeLvl.items[(size_t)activeLvl.hoveredIndex].hasSubmenu) {
                        openSubmenuAt(levels_.size() - 1, activeLvl.hoveredIndex, r);
                        if (!levels_.back().items.empty())
                            levels_.back().hoveredIndex = nextEnabledIndex(levels_.back(), -1, 1);
                    } else if (!menuBar_.menus.empty()) {
                        openTopMenu((openTop_ + 1) % (int)menuBar_.menus.size(), r);
                    }
                    return true;
                }
                if (ev.keyCode == KeyCode::LeftArrow) {
                    if (levels_.size() > 1) {
                        levels_.pop_back();
                        levels_.back().openSubmenuIndex = -1;
                    } else if (!menuBar_.menus.empty()) {
                        int n = (int)menuBar_.menus.size();
                        openTopMenu((openTop_ - 1 + n) % n, r);
                    }
                    return true;
                }
                if (ev.keyCode == KeyCode::Return || ev.keyCode == KeyCode::KeypadEnter) {
                    if (activeLvl.hoveredIndex >= 0 && activeLvl.hoveredIndex < (int)activeLvl.items.size()) {
                        const auto& ri = activeLvl.items[(size_t)activeLvl.hoveredIndex];
                        if (ri.hasSubmenu) openSubmenuAt(levels_.size() - 1, activeLvl.hoveredIndex, r);
                        else activateResolvedItem(ri);
                    }
                    return true;
                }
                return true;
            }
            if (barActive && ev.keyCode == KeyCode::Escape && visibility == MenuBarVisibility::AutoToggle) {
                revealed_ = false;
                return true;
            }
            return dispatchShortcut(ev);
        }

        if (!barActive && !isDropdownOpen()) return false;

        if (ev.type == InputEvent::MouseMove) {
            // Check top-level bar items (instantaneous highlight + hover-scrubbing when open!)
            int hitTop = -1;
            if (barFrame_.contains({ev.x, ev.y})) {
                for (size_t i = 0; i < topRects_.size(); ++i) {
                    if (topRects_[i].contains({ev.x, ev.y})) { hitTop = (int)i; break; }
                }
            }
            hoveredTop_ = hitTop;
            if (isDropdownOpen() && hitTop >= 0 && hitTop != openTop_) {
                openTopMenu(hitTop, r);
                return true;
            }
            if (isDropdownOpen()) {
                for (int li = (int)levels_.size() - 1; li >= 0; --li) {
                    auto& lvl = levels_[(size_t)li];
                    if (lvl.panelRect.contains({ev.x, ev.y})) {
                        int hitRow = -1;
                        for (size_t i = 0; i < lvl.items.size(); ++i) {
                            if (!lvl.items[i].spec.separator && lvl.items[i].rect.contains({ev.x, ev.y})) {
                                hitRow = (int)i;
                                break;
                            }
                        }
                        lvl.hoveredIndex = hitRow;
                        if (hitRow >= 0 && lvl.items[(size_t)hitRow].hasSubmenu) {
                            if (lvl.openSubmenuIndex != hitRow) openSubmenuAt((size_t)li, hitRow, r);
                        } else if (lvl.openSubmenuIndex != -1) {
                            levels_.resize((size_t)li + 1);
                            levels_[(size_t)li].openSubmenuIndex = -1;
                        }
                        return true;
                    }
                }
            }
            return isDropdownOpen();
        }

        if (ev.type == InputEvent::ContextMenu || ev.type == InputEvent::MiddleMouseDown) {
            if (isDropdownOpen()) {
                bool insidePanel = false;
                for (const auto& lvl : levels_) {
                    if (lvl.panelRect.contains({ev.x, ev.y})) {
                        insidePanel = true;
                        break;
                    }
                }
                if (!insidePanel) {
                    closeDropdown();
                    if (visibility == MenuBarVisibility::AutoToggle && !barFrame_.contains({ev.x, ev.y}))
                        revealed_ = false;
                }
                return true;
            }
            if (barActive && barFrame_.contains({ev.x, ev.y})) return true;
            return false;
        }
        if (ev.type == InputEvent::MouseDown) {
            if (barFrame_.contains({ev.x, ev.y})) {
                for (size_t i = 0; i < topRects_.size(); ++i) {
                    if (topRects_[i].contains({ev.x, ev.y})) {
                        if (openTop_ == (int)i) closeDropdown();
                        else openTopMenu((int)i, r);
                        return true;
                    }
                }
                closeDropdown();
                return true;
            }
            if (isDropdownOpen()) {
                for (int li = (int)levels_.size() - 1; li >= 0; --li) {
                    auto& lvl = levels_[(size_t)li];
                    if (lvl.panelRect.contains({ev.x, ev.y})) {
                        for (size_t i = 0; i < lvl.items.size(); ++i) {
                            const auto& ri = lvl.items[i];
                            if (!ri.spec.separator && ri.rect.contains({ev.x, ev.y})) {
                                if (ri.hasSubmenu) openSubmenuAt((size_t)li, (int)i, r);
                                else activateResolvedItem(ri);
                                return true;
                            }
                        }
                        return true;
                    }
                }
                // Click outside dismisses open menu (and hides auto-toggled bar)
                closeDropdown();
                if (visibility == MenuBarVisibility::AutoToggle) revealed_ = false;
                return true;
            }
        }
        return false;
    }

    void draw(const ElementContext& ctx, DrawList& dl, Renderer& r, float topY = 0.0f) {
        lastViewportW_ = ctx.vpW > 0 ? ctx.vpW : 1280.0f;
        lastViewportH_ = ctx.vpH > 0 ? ctx.vpH : 840.0f;
        if (menuBar_.menus.empty()) return;
        if (barProgress_ <= 0.001f && !isDropdownOpen()) return;

        float easedBar = 1.0f - (1.0f - barProgress_) * (1.0f - barProgress_) * (1.0f - barProgress_);
        float h = style.height * easedBar;
        Rect strip{0.0f, topY, lastViewportW_, h};
        layoutTopBar({0.0f, topY, lastViewportW_, style.height}, &r);
        barFrame_ = strip;

        if (h > 1.0f) {
            DrawList::ScopedOverlayGroup stripScope(dl, DrawList::OverlayLayer::Panel);
            Vec4 clip{strip.x, strip.y, strip.w, strip.h};
            if (customBarBackground) {
                customBarBackground(strip, easedBar, ctx, dl);
            } else {
                Vec4 bg = style.barBackground.value_or(
                    ctx.darkMode ? Vec4{0.13f, 0.13f, 0.15f, 0.84f * easedBar}
                                 : Vec4{0.97f, 0.975f, 0.99f, 0.88f * easedBar});
                Vec4 topLine = style.barTopBorder.value_or(
                    ctx.darkMode ? Vec4{1.f, 1.f, 1.f, 0.10f * easedBar}
                                 : Vec4{0.f, 0.f, 0.f, 0.08f * easedBar});
                Vec4 botLine = style.barBottomBorder.value_or(
                    ctx.darkMode ? Vec4{1.f, 1.f, 1.f, 0.10f * easedBar}
                                 : Vec4{0.f, 0.f, 0.f, 0.09f * easedBar});
                dl.uiOverlayRects.push_back(makeRectCmd(ctx, strip, 0.0f, bg));
                dl.uiOverlayRects.push_back(makeRectCmd(ctx, {strip.x, strip.y, strip.w, 1.0f}, 0.0f, topLine));
                dl.uiOverlayRects.push_back(makeRectCmd(ctx, {strip.x, strip.bottom() - 1.0f, strip.w, 1.0f}, 0.0f, botLine));
            }

            Vec4 itemTxt = style.itemTextColor.value_or(
                ctx.darkMode ? Vec4{1.f, 1.f, 1.f, 0.90f * easedBar}
                             : Vec4{0.10f, 0.10f, 0.12f, 0.92f * easedBar});
            Vec4 hovBg = style.itemHoverBackground.value_or(
                ctx.darkMode ? Vec4{1.f, 1.f, 1.f, 0.10f * easedBar}
                             : Vec4{0.f, 0.f, 0.f, 0.07f * easedBar});
            Vec4 hovTxt = style.itemHoverTextColor.value_or(itemTxt);
            Vec4 actBg = style.itemActiveBackground.value_or(Vec4{0.0f, 0.48f, 0.95f, 0.96f * easedBar});
            Vec4 actTxt = style.itemActiveTextColor.value_or(Vec4{1.f, 1.f, 1.f, 1.0f * easedBar});

            for (size_t i = 0; i < menuBar_.menus.size() && i < topRects_.size(); ++i) {
                Rect ir = topRects_[i];
                ir.y = strip.y + (strip.h - ir.h) * 0.5f;
                bool active = (openTop_ == (int)i);
                bool hovered = (!active && hoveredTop_ == (int)i);
                if (customTopItemPainter) {
                    customTopItemPainter({i, menuBar_.menus[i].title, ir, hovered, active}, easedBar, ctx, dl, r);
                } else {
                    if (active) {
                        dl.uiOverlayRects.push_back(makeRectCmd(ctx, ir, style.itemCornerRadius, actBg, {}, 0, {}, 0, 0, clip));
                    } else if (hovered) {
                        dl.uiOverlayRects.push_back(makeRectCmd(ctx, ir, style.itemCornerRadius, hovBg, {}, 0, {}, 0, 0, clip));
                    }
                    putTextCmd(ctx, dl, menuBar_.menus[i].title, ir.x + style.itemPaddingX, ir.center().y,
                               style.fontSize, style.fontWeight,
                               active ? actTxt : (hovered ? hovTxt : itemTxt), 0, 2, clip);
                }
            }
        }

        // Draw open dropdown menu levels (panel animates smoothly; item hover is instant)
        for (size_t li = 0; li < levels_.size(); ++li) {
            const auto& lvl = levels_[li];
            float p = 1.0f - (1.0f - lvl.openProgress) * (1.0f - lvl.openProgress) * (1.0f - lvl.openProgress);
            float yOff = (1.0f - p) * -4.0f;
            Rect panel{lvl.panelRect.x, lvl.panelRect.y + yOff, lvl.panelRect.w, lvl.panelRect.h};

            DrawList::ScopedOverlayGroup menuScope(dl, DrawList::OverlayLayer::Menu);
            Vec4 dBg = style.dropdownBackground.value_or(
                ctx.darkMode ? Vec4{0.16f, 0.16f, 0.18f, 0.92f * p}
                             : Vec4{0.985f, 0.985f, 0.995f, 0.94f * p});
            Vec4 dBorder = style.dropdownBorder.value_or(
                ctx.darkMode ? Vec4{1.f, 1.f, 1.f, 0.16f * p}
                             : Vec4{0.f, 0.f, 0.f, 0.12f * p});
            Vec4 shadowCol{0.f, 0.f, 0.f, (ctx.darkMode ? 0.36f : 0.16f) * p};
            drawGlassSurface(ctx, dl, panel, style.dropdownCornerRadius, GlassVariant::Menu,
                             {dBg.x, dBg.y, dBg.z, dBg.w * 0.4f}, {}, true);
            dl.uiOverlayRects.push_back(makeRectCmd(ctx, panel, style.dropdownCornerRadius, dBg, dBorder, 1.0f,
                                                    shadowCol, 18.0f, 6.0f));

            Vec4 rowTxt = style.dropdownTextColor.value_or(
                ctx.darkMode ? Vec4{1.f, 1.f, 1.f, 0.92f * p}
                             : Vec4{0.10f, 0.10f, 0.12f, 0.92f * p});
            Vec4 disTxt = style.dropdownDisabledTextColor.value_or(
                ctx.darkMode ? Vec4{1.f, 1.f, 1.f, 0.36f * p}
                             : Vec4{0.10f, 0.10f, 0.12f, 0.36f * p});
            Vec4 rowHovBg = style.dropdownHoverBackground.value_or(Vec4{0.0f, 0.48f, 0.95f, 0.95f * p});
            Vec4 rowHovTxt = style.dropdownHoverTextColor.value_or(Vec4{1.f, 1.f, 1.f, 1.0f * p});
            Vec4 scCol = style.dropdownShortcutColor.value_or(
                ctx.darkMode ? Vec4{1.f, 1.f, 1.f, 0.50f * p}
                             : Vec4{0.10f, 0.10f, 0.12f, 0.50f * p});
            Vec4 sepCol = style.dropdownSeparatorColor.value_or(
                ctx.darkMode ? Vec4{1.f, 1.f, 1.f, 0.12f * p}
                             : Vec4{0.f, 0.f, 0.f, 0.10f * p});

            Vec4 pClip{panel.x, panel.y, panel.w, panel.h};
            for (size_t i = 0; i < lvl.items.size(); ++i) {
                const auto& ri = lvl.items[i];
                Rect rr{ri.rect.x, ri.rect.y + yOff, ri.rect.w, ri.rect.h};
                if (ri.spec.separator) {
                    dl.uiOverlayRects.push_back(makeRectCmd(ctx, {rr.x + 8.0f, rr.center().y, rr.w - 16.0f, 1.0f},
                                                            0.0f, sepCol, {}, 0, {}, 0, 0, pClip));
                    continue;
                }
                bool hov = ri.state.enabled && (lvl.hoveredIndex == (int)i || lvl.openSubmenuIndex == (int)i);
                if (customDropdownItemPainter) {
                    customDropdownItemPainter({li, i, ri.spec, ri.state, ri.shortcutText, rr, hov, ri.hasSubmenu},
                                              p, ctx, dl, r);
                } else {
                    if (hov) {
                        dl.uiOverlayRects.push_back(makeRectCmd(ctx, rr, style.dropdownItemRadius, rowHovBg,
                                                                {}, 0, {}, 0, 0, pClip));
                    }
                    Vec4 tc = !ri.state.enabled ? disTxt : (hov ? rowHovTxt : rowTxt);
                    if (ri.state.checked || ri.state.mixed) {
                        putTextCmd(ctx, dl, ri.state.mixed ? "–" : "✓", rr.x + 7.0f, rr.center().y,
                                   12.0f, FontWeight::Semibold, tc, 0, 2, pClip);
                    }
                    float labelX = rr.x + 22.0f + (float)std::max(0, ri.spec.indentationLevel) * 12.0f;
                    putTextCmd(ctx, dl, ri.state.title, labelX, rr.center().y,
                               style.dropdownFontSize, FontWeight::Regular, tc, 0, 2, pClip);
                    if (!ri.shortcutText.empty()) {
                        Vec4 sCol = !ri.state.enabled ? disTxt : (hov ? Vec4{rowHovTxt.x, rowHovTxt.y, rowHovTxt.z, 0.85f * p} : scCol);
                        putTextCmd(ctx, dl, ri.shortcutText, rr.right() - 8.0f, rr.center().y,
                                   style.shortcutFontSize, FontWeight::Regular, sCol, 2, 2, pClip);
                    }
                }
            }
        }
    }
};

} // namespace lg
