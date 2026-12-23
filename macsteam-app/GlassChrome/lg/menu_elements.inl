// Included by elements.hpp
#pragma once
#include <memory>
namespace lg {
class ContextMenu {
    friend class PopUpButton;
  public:
    enum class SelectionMode { Manual, SelectOne, SelectAny };

    // Configure before opening. Each menu captures its style and visible items.
    struct Style {
        std::optional<float> rowHeight, separatorHeight, selectionRadius;
        std::optional<Vec4> textColor, disabledTextColor, selectionColor, selectedTextColor, separatorColor;
        float menuPaddingX = 5, popoverPadding = 16;
        std::optional<float> popoverPaddingY;
        float separatorInset = 0, separatorThickness = 1, selectionInsetY = 0;
        float fontSize = 13, minimumWidth = 0, pickerWidth = 83;
        FontWeight fontWeight = FontWeight::Regular;
        bool showsStateColumn = true;
        bool animates = true;                 // Anchored reveal only
        std::optional<Animation> revealCurve; // Unset keeps the built-in spring.
        float revealDuration = .25f;
        bool dismissOnOutsideClick = true, dismissOnFocusLoss = true;
        SelectionMode selectionMode = SelectionMode::Manual;
        bool showsImages = true;
        float indentWidth = 12, subtitleSize = 11;
        std::optional<Vec4> subtitleColor, badgeColor;
        float maximumHeight = 0; // Zero uses the available viewport.
    } style;

    // Matches the active panel's InputEvent::ch and exact modifiers.
    struct Shortcut {
        char key = 0;
        bool cmd = false, shift = false, alt = false, ctrl = false;
        std::string label{}; // Optional display override

        bool matches(const InputEvent &event) const {
            return key &&
                   std::tolower(static_cast<unsigned char>(key)) ==
                       std::tolower(static_cast<unsigned char>(event.ch)) &&
                   cmd == event.cmd && shift == event.shift && alt == event.alt && ctrl == event.ctrl;
        }
        std::string display() const {
            if (!label.empty()) return label;
            std::string result;
            if (ctrl) result += "Ctrl+";
            if (alt) result += "Alt+";
            if (shift) result += "Shift+";
            if (cmd) result += "Cmd+";
            return result + static_cast<char>(std::toupper(static_cast<unsigned char>(key)));
        }
    };

    struct Item;
    struct RowContext {
        const ElementContext &context;
        DrawList &drawList;
        const Item &item;
        Rect rect; // Logical row before animation. Use drawPopoverText/Rect with transform and clip.
        PopoverTransform transform;
        Vec4 clip, foreground;
        bool highlighted, checked;
    };

    struct Item {
        std::string label;
        int id = 0;
        bool enabled = true;
        std::vector<Item> children{};
        std::string symbol{};
        std::string detail{};
        bool picker = false;
        float symbolSize = 13;
        // An optional leading action has its own persistent inset background.
        bool prominent = false;
        std::function<void()> action{};
        std::function<void(const ElementContext &, DrawList &, Rect, float)> artwork{};
        bool reserveIcon = false;
        float submenuWidth = 220.f;
        bool checked = false;
        bool hidden = false, isSectionHeader = false;
        std::optional<float> height{};
        std::optional<Vec4> textColor{};
        Shortcut shortcut{};
        // Replaces the built-in row content, retaining selection and input.
        std::function<void(const RowContext &)> customContent{};

        std::string subtitle{}, badge{}, selectionGroup{};
        int indentationLevel = 0;
        bool mixed = false;
        bool allowsShortcutWhenHidden = false; // Explicit performKeyEquivalent only
        std::optional<bool> imageVisible{};
        std::string onSymbol = "sf:checkmark", offSymbol{}, mixedSymbol = "−";
        // Return true to consume input. A consumed press captures through release or cancellation.
        std::function<bool(const InputEvent &, Rect)> onInput{};

        bool isSeparator() const { return label.empty() && !customContent; }

        Item &addItem(Item child) { return children.emplace_back(std::move(child)); }
        Item &addItem(std::string label, std::function<void()> action) {
            Item child;
            child.label = std::move(label);
            child.action = std::move(action);
            return addItem(std::move(child));
        }
        Item &addItem(std::string label, int id) {
            Item child;
            child.label = std::move(label);
            child.id = id;
            return addItem(std::move(child));
        }
        void addSeparator() { children.emplace_back(); }
        Item &addSubmenu(std::string label) {
            Item child;
            child.label = std::move(label);
            return addItem(std::move(child));
        }
    };
    std::vector<Item> items;
    // Prepare an opening snapshot without mutating the persistent model.
    std::function<void(std::vector<Item> &)> prepare;
    std::function<bool(const Item &)> validate;
    std::function<void()> onShow, onClose;
    std::function<bool()> shouldClose;

    Item *itemAt(size_t i) { return i < items.size() ? &items[i] : nullptr; }
    int indexOfId(int id) const {
        for (size_t i = 0; i < items.size(); ++i)
            if (items[i].id == id) return int(i);
        return -1;
    }
    int indexOfTitle(const std::string &title) const {
        for (size_t i = 0; i < items.size(); ++i)
            if (items[i].label == title) return int(i);
        return -1;
    }
    Item *insertItem(size_t i, Item item) {
        if (i > items.size()) return nullptr;
        return &*items.insert(items.begin() + i, std::move(item));
    }
    bool removeItem(size_t i) {
        if (i >= items.size()) return false;
        items.erase(items.begin() + i);
        return true;
    }
    const Item *highlightedItem() const {
        if (!isOpen() || panels_.back().selected < 0) return nullptr;
        return &panels_.back().items[panels_.back().selected];
    }
    std::vector<int> selectedIds() const {
        std::vector<int> ids;
        visit(items, [&](const Item &item) {
            if (item.id > 0 && item.checked && !item.mixed) ids.push_back(item.id);
        });
        return ids;
    }
    // Host-triggered commands use the model. Tracked input uses the open snapshot.
    int performAction(size_t index) {
        if (index >= items.size()) return 0;
        return perform(items[index]);
    }
    int performKeyEquivalent(const InputEvent &ev) {
        if (ev.type != InputEvent::KeyDown || !ev.ch) return 0;
        if (!validate) {
            const auto *item = shortcutMatch(items, ev);
            return item ? send(*item, style.selectionMode) : 0;
        }
        auto snapshot = items;
        if (!validateItems(snapshot)) return 0;
        const auto *item = shortcutMatch(snapshot, ev);
        return item ? send(*item, style.selectionMode) : 0;
    }

    Item &addItem(Item item) { return items.emplace_back(std::move(item)); }
    Item &addItem(std::string label, int id) {
        Item item;
        item.label = std::move(label);
        item.id = id;
        return addItem(std::move(item));
    }
    Item &addItem(std::string label, std::function<void()> action) {
        Item item;
        item.label = std::move(label);
        item.action = std::move(action);
        return addItem(std::move(item));
    }
    void addSeparator() { items.emplace_back(); }
    Item &addSubmenu(std::string label) {
        Item item;
        item.label = std::move(label);
        return addItem(std::move(item));
    }
    Item &addPicker(std::string label, std::string current) {
        auto &item = addSubmenu(std::move(label));
        item.picker = true;
        item.detail = std::move(current);
        return item;
    }
    void clear() {
        items.clear();
        close();
    }
    void open(Vec2 anchor, float vpW, float vpH, float width = 220) { open(anchor, items, vpW, vpH, true, width); }
    void openPopover(Vec2 anchor, float vpW, float vpH, float width = 264) {
        openPopover(anchor, items, vpW, vpH, width);
    }
    void openPullDown(Vec2 anchor, float vpW, float vpH, float width = 220) {
        openPullDown(anchor, items, vpW, vpH, width);
    }
    void open(Vec2 anchor, std::vector<Item> items, float vpW, float vpH, bool atPointer = true,
              float width = 220) {
        if (begin(anchor, std::move(items), vpW, vpH, atPointer, width)) didShow();
    }

  private:
    bool begin(Vec2 anchor, std::vector<Item> items, float vpW, float vpH, bool atPointer, float width) {
        closingPanel_.reset();
        if (isOpen()) {
            auto token = watch();
            finishClose(false);
            if (token.expired()) return false;
        }
        epoch_.key.reset();
        if (vpW <= 0 || vpH <= 0) return false;
        if (prepare) {
            auto token = watch();
            auto build = prepare;
            build(items);
            if (token.expired()) return false;
        }
        if (!validateItems(items)) return false;
        removeHidden(items);
        if (items.empty()) return false;
        active_ = style;
        active_.menuPaddingX = std::max(0.f, active_.menuPaddingX);
        active_.popoverPadding = std::max(6.f, active_.popoverPadding);
        if (active_.popoverPaddingY) active_.popoverPaddingY = std::max(4.f, *active_.popoverPaddingY);
        active_.separatorInset = std::max(0.f, active_.separatorInset);
        active_.separatorThickness = std::max(.5f, active_.separatorThickness);
        active_.selectionInsetY = std::max(0.f, active_.selectionInsetY);
        active_.fontSize = std::max(1.f, active_.fontSize);
        active_.subtitleSize = std::max(1.f, active_.subtitleSize);
        active_.indentWidth = std::max(0.f, active_.indentWidth);
        if (active_.selectionRadius) active_.selectionRadius = std::max(0.f, *active_.selectionRadius);
        viewport_ = {vpW, vpH};
        pressOrigin_ = anchor_ = anchor;
        initialRelease_ = atPointer;
        // Context menus put the pointer beside the first row. Pull-down menus
        // instead use the lower edge of their button as a fixed origin.
        Vec2 origin = anchor;
        if (atPointer) origin.y -= 15;
        Panel root = makePanel(origin, std::move(items));
        root.frame.w = clampf(std::max(width, active_.minimumWidth), 1.f, std::max(1.f, vpW));
        root.frame.x = clampf(anchor.x, 0.f, vpW - root.frame.w);
        bool hasSubmenu = std::any_of(root.items.begin(), root.items.end(),
                                      [](const Item &item) { return selectable(item) && !item.children.empty(); });
        if (hasSubmenu && viewport_.x < 440.0f) {
            root.frame.w = std::min(root.frame.w, viewport_.x * 0.5f);
            float mid = viewport_.x * 0.5f;
            // Leave a neighboring column available even in a narrow viewport.
            root.frame.x = clampf(anchor.x, 0.0f, viewport_.x - root.frame.w);
            float left = root.frame.x;
            float right = viewport_.x - root.frame.right();
            if (std::max(left, right) < 100.0f) root.frame.x = anchor.x < mid ? 0.0f : viewport_.x - root.frame.w;
        }
        panels_.push_back(std::move(root));
        return true;
    }

  public:
    // Preserve the button attachment even when a long list needs scrolling.
    void openPullDown(Vec2 anchor, std::vector<Item> items, float vpW, float vpH, float width) {
        if (!begin(anchor, std::move(items), vpW, vpH, false, width)) return;
        auto &r = panels_.front().frame;
        r.y = clampf(anchor.y, 0.f, std::max(0.f, vpH - 34));
        r.h = std::min(r.h, vpH - r.y);
        didShow();
    }

    // Anchored menus have a beak, wider hit areas and accent selection.
    void openPopover(Vec2 anchor, std::vector<Item> items, float vpW, float vpH, float width = 264) {
        if (!begin(anchor, std::move(items), vpW, vpH, false, width)) return;
        Panel &root = panels_.front();
        root.anchored = true;
        layout(root);
        root.frame.w = clampf(std::max(width, active_.minimumWidth), 1.f, std::max(1.f, vpW - 16));
        root.frame.x = clampf(anchor.x - root.frame.w * .5f, 0.f, vpW - root.frame.w);
        root.frame.y = std::clamp(anchor.y + 11.f, 0.f, vpH);
        root.frame.h = std::min(panelHeight(root), vpH - root.frame.y);
        initialRelease_ = false;
        if (!active_.animates || (active_.revealCurve && active_.revealDuration <= 0)) root.reveal.snap(1);
        root.reveal.target = 1;
        root.reveal.response = .31f;
        root.reveal.dampingRatio = .74f;
        if (root.reveal.value == 1) didShow();
    }
    void trackOpeningPress(Vec2 point) {
        initialRelease_ = true;
        moved_ = false;
        pressOrigin_ = point;
    }
    void setPopoverAnchor(Vec2 anchor, float vpW, float vpH) {
        if (!anchored() || vpW <= 0 || vpH <= 0) return;
        viewport_ = {vpW, vpH};
        anchor_ = anchor;
        Panel &root = panels_.front();
        root.frame.x = clampf(anchor.x - root.frame.w * .5f, 0.f, vpW - root.frame.w);
        root.frame.y = std::clamp(anchor.y + 11.f, 0.f, vpH);
        root.frame.h = std::min(panelHeight(root), vpH - root.frame.y);
    }
    bool anchored() const { return isOpen() && panels_.front().anchored; }
    bool isAnimatingClose() const { return closingPanel_.has_value(); }

    void close() {
        epoch_.key.reset();
        finishClose(true);
    }
    void closeImmediately() {
        epoch_.key.reset();
        finishClose(false);
    }
    // Explicit close and hard cancellation bypass the dismissal veto.
    bool requestClose() {
        if (!isOpen()) return false;
        pressed_ = initialRelease_ = false;
        if (shouldClose) {
            auto token = watch();
            auto check = shouldClose;
            if (!check() || token.expired()) return false;
        }
        close();
        return true;
    }

    Vec2 anchor() const { return anchor_; }
    GlassStyleOverride glassStyle;
    // Explicit import preserves existing menu defaults until requested.
    void applyStyle(const OverlayConfig &cfg, bool popover = false) {
        style.rowHeight = cfg.menuItemHeight;
        style.menuPaddingX = std::max(0.f, cfg.menuPadX);
        style.popoverPadding = std::max(6.f, cfg.popoverPadding);
        style.selectionColor = cfg.menuHoverColor;
        style.textColor = cfg.menuTextColor;
        style.selectedTextColor = cfg.menuHoverTextColor;
        glassStyle = popover ? cfg.popoverGlass : cfg.menuGlass;
        if (!glassStyle.cornerRadius)
            glassStyle.cornerRadius = popover ? cfg.popoverCornerRadius : cfg.menuCornerRadius;
    }
    bool isOpen() const { return !panels_.empty(); }
    bool contains(Vec2 pt) const { return panelAt(pt) >= 0; }
    Rect bounds() const {
        if (panels_.empty()) return {};
        Rect b = panels_.front().frame;
        for (const auto &p : panels_) {
            float x = std::min(b.x, p.frame.x), y = std::min(b.y, p.frame.y);
            b = {x, y, std::max(b.right(), p.frame.right()) - x, std::max(b.bottom(), p.frame.bottom()) - y};
        }
        return b;
    }

    int input(const InputEvent &ev) {
        if (!isOpen()) return 0;
        if (dispatchRowInput(ev)) return 0;
        switch (ev.type) {
        case InputEvent::FocusLost:
            if (!active_.dismissOnFocusLoss) {
                pressed_ = initialRelease_ = false;
                panels_.back().selected = -1;
                return 0;
            }
            requestClose();
            return 0;
        case InputEvent::Cancel:
            closeImmediately();
            return 0;
        case InputEvent::PointerLeave:
            panels_.back().selected = -1;
            return 0;
        case InputEvent::KeyDown:
            initialRelease_ = false;
            pressed_ = false;
            if (ev.ch) {
                const auto &rows = panels_.back().items;
                for (int i = 0; i < int(rows.size()); ++i)
                    if (selectable(rows[i]) && rows[i].shortcut.matches(ev))
                        return activate(int(panels_.size()) - 1, i);
                if (auto item = shortcutMatch(panels_.front().items, ev)) return send(*item, active_.selectionMode);
            }
            return keyInput(ev.keyCode);
        case InputEvent::MouseMove:
            if ((Vec2{ev.x, ev.y} - pressOrigin_).lenSq() > 16.0f) moved_ = true;
            hover({ev.x, ev.y});
            return 0;
        case InputEvent::MouseDown: {
            initialRelease_ = false;
            pressed_ = true;
            Vec2 pt{ev.x, ev.y};
            int level = panelAt(pt);
            if (level < 0) {
                pressed_ = false;
                if (active_.dismissOnOutsideClick) requestClose();
            } else if (panels_.back().picker && level + 1 < int(panels_.size())) {
                panels_.pop_back();
                pressed_ = false;
            } else {
                int i = rowAt(panels_[level], pt);
                if (i >= 0 && panels_[level].items[i].picker && !panels_[level].items[i].children.empty() &&
                    selectable(panels_[level].items[i])) {
                    revealChild(level, i);
                    // Allow press-drag-release into the picker. A stationary
                    // opening click must leave the list open.
                    trackOpeningPress(pt);
                    pressed_ = false;
                } else
                    hover(pt);
            }
            return 0;
        }
        case InputEvent::MouseUp: {
            Vec2 pt{ev.x, ev.y};
            bool choose = pressed_ || (initialRelease_ && (moved_ || (pt - pressOrigin_).lenSq() > 16.0f));
            initialRelease_ = pressed_ = false;
            if (!choose) return 0;
            int level = panelAt(pt);
            if (level < 0) {
                if (active_.dismissOnOutsideClick) requestClose();
                return 0;
            }
            int row = rowAt(panels_[level], pt);
            if (row < 0) return 0;
            return activate(level, row);
        }
        case InputEvent::ContextMenu:
        case InputEvent::MiddleMouseDown: {
            initialRelease_ = pressed_ = false;
            Vec2 pt{ev.x, ev.y};
            int level = panelAt(pt);
            if (level < 0) {
                if (active_.dismissOnOutsideClick) requestClose();
            } else if (panels_.back().picker && level + 1 < int(panels_.size())) {
                panels_.pop_back();
            }
            return 0;
        }
        case InputEvent::Scroll: {
            Vec2 pt{ev.x, ev.y};
            int level = panelAt(pt);
            if (level >= 0) {
                if (panels_.back().picker && level + 1 < int(panels_.size())) return 0;
                panels_.resize(level + 1);
                Panel &panel = panels_.back();
                panel.scroll = clampf(panel.scroll - ev.dy, 0.0f, maxScroll(panel));
                int row = rowAt(panel, pt);
                panel.selected = (row >= 0 && selectable(panel.items[row])) ? row : -1;
            }
            return 0;
        }
        default:
            return 0;
        }
    }

    void tick(float dt) {
        if (dt <= 0.0f) return;
        if (closingPanel_) {
            if (!closingStyle_.revealCurve) {
                stepPopoverSpring(closingPanel_->reveal, false, dt);
                if (closingPanel_->reveal.value <= 0.02f) closingPanel_.reset();
            } else {
                closingElapsed_ += dt;
                float dur = closingStyle_.revealDuration > 0.f ? closingStyle_.revealDuration : 0.32f;
                float value = clampf(1.0f - closingElapsed_ / dur, 0.0f, 1.0f);
                closingPanel_->reveal.snap(value);
                if (value <= 0.02f) closingPanel_.reset();
            }
        }
        if (!anchored() || !active_.animates) return;
        auto &root = panels_.front();
        if (!active_.revealCurve)
            stepPopoverSpring(root.reveal, true, dt);
        else if (active_.revealDuration > 0) {
            root.elapsed += dt;
            auto token = watch();
            auto curve = *active_.revealCurve;
            float value = curve(root.elapsed / active_.revealDuration);
            if (token.expired()) return;
            root.reveal.snap(value);
        }
        bool settled = active_.revealCurve ? root.elapsed >= active_.revealDuration
                                           : root.reveal.value == 1 && root.reveal.velocity == 0;
        if (!shown_ && settled) didShow();
    }

    void draw(const ElementContext &ctx, DrawList &out, Renderer *renderer = nullptr) const {
        if (panels_.empty() && !closingPanel_) return;
        ThemeColors theme = themeFor(ctx);
        if (panels_.empty() && closingPanel_) {
            if (closingStyle_.separatorColor) theme.separator = *closingStyle_.separatorColor;
            auto token = watch();
            drawAnchored(ctx, out, *closingPanel_, theme, renderer, closingAnchor_, closingStyle_,
                         hasLastAnchoredGlass_ ? lastAnchoredGlass_ : glassStyle);
            (void)token;
            return;
        }
        if (active_.separatorColor) theme.separator = *active_.separatorColor;
        for (size_t level = 0; level < panels_.size(); ++level) {
            if (!visible(level)) continue;
            const Panel &panel = panels_[level];
            if (panel.anchored) {
                lastAnchoredGlass_ = glassStyle;
                hasLastAnchoredGlass_ = true;
                auto token = watch();
                drawAnchored(ctx, out, panel, theme, renderer, anchor_, active_, glassStyle);
                if (token.expired()) return;
                continue;
            }
            // Context menus, pull-downs and submenus appear fully drawn on the first frame.
            const Rect &frame = panel.frame;
            Vec4 clip{frame.x, frame.y, frame.w, frame.h};
            DrawList::ScopedOverlayGroup menuScope(out, DrawList::OverlayLayer::Menu);
            drawGlassSurface(ctx, out, frame, 14.0f, glassStyle.variant.value_or(GlassVariant::Menu), {}, {}, true);
            auto &surface = out.glassOverlay.back();
            surface.menuSurface = 1;
            applyMenuShadow(ctx, surface);
            if (!ctx.darkMode) surface.fillColor = Vec4::hex(0xfdfdfd, panel.picker ? .86f : .67f);
            applyGlassOverride(out.glassOverlay.back(), glassStyle);
            float left = frame.x + active_.menuPaddingX;
            float right = frame.right() - active_.menuPaddingX;
            if (right <= left) continue;
            for (int i = 0; i < static_cast<int>(panel.items.size()); ++i) {
                Rect row = rowRect(panel, i);
                float top = std::max(row.y, frame.y + 5.0f);
                float bottom = std::min(row.bottom(), frame.bottom() - 5.0f);
                if (bottom <= top) continue;
                const Item &item = panel.items[i];
                if (item.isSeparator()) {
                    if (row.center().y >= top && row.center().y <= bottom && right - left > 22.0f)
                        out.uiOverlayRects.push_back(
                            makeRectCmd(ctx, {left + 11.0f, row.center().y - .5f, right - left - 22.0f, 1.f}, 0.0f,
                                        theme.separator, {}, 0, {}, 0, 0, clip, -1));
                    continue;
                }
                bool hot = panel.selected == i && selectable(item);
                if (hot || item.prominent) {
                    Vec4 tint = hot ? Vec4::hex(ctx.darkMode ? 0x0a84ff : 0x007aff)
                                    : Vec4::hex(ctx.darkMode ? 0xffffff : 0, ctx.darkMode ? .12f : .083f);
                    if (hot && active_.selectionColor) tint = *active_.selectionColor;
                    out.uiOverlayRects.push_back(makeRectCmd(ctx, {left, top, right - left, bottom - top},
                                                             active_.selectionRadius.value_or(7.f), tint, {}, 0, {},
                                                             0, 0, clip, -1));
                }
                Vec4 color = foreground(theme, item, hot, false);
                Vec4 rowClip{left, top, right - left, bottom - top};
                bool checked = panel.picker ? i == panel.checked : item.checked;
                if (item.customContent) {
                    auto token = watch();
                    auto copy = item;
                    copy.customContent(
                        {ctx, out, copy, row.inset(active_.menuPaddingX, 0), {}, rowClip, color, hot, checked});
                    if (token.expired()) return;
                    continue;
                }
                bool stateColumn = active_.showsStateColumn && (panel.picker || panel.checked >= 0);
                float iconOrigin = frame.x + (stateColumn ? 14.f : 0.f) + indent(item);
                float labelX = iconOrigin + 14.f;
                bool image = item.imageVisible.value_or(active_.showsImages);
                // Host artwork uses the same interface as tab favicons. Transfer
                // it to the menu tier and clip partially scrolled rows.
                if (image && item.artwork) {
                    if (!drawArtwork(ctx, out, item, {iconOrigin + 15, row.center().y - 8, 16, 16}, rowClip, {}))
                        return;
                    labelX = iconOrigin + 36;
                } else if (image && item.reserveIcon) {
                    labelX = iconOrigin + 35;
                } else if (image && !item.symbol.empty()) {
                    putTextCmd(ctx, out, item.symbol, iconOrigin + (item.prominent ? 23.5f : 22.f), row.center().y,
                               item.symbolSize, FontWeight::Regular, color, 1, 2,
                               {left, top, right - left, bottom - top});
                    labelX = iconOrigin + (item.prominent ? 38.f : 35.f);
                }
                if (item.prominent && !hot && item.enabled && !item.textColor && !active_.textColor) color.w = .59f;
                if (stateColumn && !stateSymbol(item, checked).empty())
                    putTextCmd(ctx, out, stateSymbol(item, checked), frame.x + 18, row.center().y, 11,
                               FontWeight::Bold, color, 1, 2, rowClip);
                float labelRight = frame.right() - (item.children.empty() ? 12.0f : 32.0f);
                drawTitle(ctx, out, renderer, item, labelX, labelRight, row.center().y, rowClip, color, {});
                if (!item.children.empty() && frame.w > 30.0f)
                    putTextCmd(ctx, out, "sf:chevron.right", frame.right() - 23.5f, row.center().y, 10.5f,
                               FontWeight::Bold, color, 1, 2, {left, top, right - left, bottom - top});
            }
        }
    }

  private:
    bool drawArtwork(const ElementContext &ctx, DrawList &out, const Item &item, Rect box, Vec4 clip,
                     const PopoverTransform &xf) const {
        DrawList icon;
        auto token = watch();
        auto paint = item.artwork;
        paint(ctx, icon, box, xf.opacity);
        if (token.expired()) return false;
        for (auto &image : icon.images) {
            auto origin = xf.pt(image.frame.x,image.frame.y);
            image.frame = {origin.x,origin.y,image.frame.w*xf.scale,image.frame.h*xf.scale};
            image.style.radius *= xf.scale;
            image.style.layer = ImageLayer::Overlay;
            image.style.clipRect = clip;
            image.afterRects += out.uiOverlayRects.size();
            out.images.push_back(std::move(image));
        }
        for (auto &r : icon.uiMainRects) {
            auto origin = xf.pt(r.x, r.y);
            r.x = origin.x;
            r.y = origin.y;
            r.w *= xf.scale;
            r.h *= xf.scale;
            r.radius *= xf.scale;
            r.borderWidth *= xf.scale;
            r.clipRect = clip;
            out.uiOverlayRects.push_back(r);
        }
        for (auto &t : icon.texts) {
            auto origin = xf.pt(t.x, t.y);
            t.x = origin.x;
            t.y = origin.y;
            t.drawScale *= xf.scale;
            t.tier = 2;
            t.clipRect = clip;
            out.texts.push_back(std::move(t));
        }
        return true;
    }

    float indent(const Item &item) const { return active_.indentWidth * std::max(0, item.indentationLevel); }
    static const std::string &stateSymbol(const Item &item, bool checked) {
        return item.mixed ? item.mixedSymbol : checked ? item.onSymbol : item.offSymbol;
    }

    Vec4 foreground(const ThemeColors &theme, const Item &item, bool hot, bool anchored) const {
        if (hot) return active_.selectedTextColor.value_or(Vec4::hex(0xffffff));
        if (item.isSectionHeader) return item.textColor.value_or(theme.textSecondary);
        if (!item.enabled) {
            auto disabled = theme.textDisabled;
            if (!anchored) disabled.w = .275f;
            return active_.disabledTextColor.value_or(disabled);
        }
        auto color = theme.textPrimary;
        if (anchored) color.w = std::min(color.w, .88f);
        return item.textColor.value_or(active_.textColor.value_or(color));
    }

    void drawTitle(const ElementContext &ctx, DrawList &out, Renderer *renderer, const Item &item, float x,
                   float end, float cy, Vec4 clip, Vec4 color, PopoverTransform xf) const {
        float size = active_.fontSize;
        float measuredSize = size * (ctx.custom ? clampf(ctx.custom->theme.fontScale, .5f, 2.5f) : 1.f);
        FontWeight weight = item.isSectionHeader ? FontWeight::Semibold : active_.fontWeight;
        if (item.shortcut.key && end > x) {
            auto key = item.shortcut.display();
            float width = renderer ? renderer->measureTextWidth(key, measuredSize, weight)
                                   : float(key.size()) * measuredSize * .65f;
            putTextCmd(ctx, out, key, end, cy - .5f * xf.scale, size, weight, xf.fade(color), 2, 2,
                       {x, clip.y, end - x, clip.w}, xf.scale);
            end -= (width + 10.f) * xf.scale;
        }
        if (end <= x) return;
        const float fontScale = measuredSize / size;
        if (!item.badge.empty()) {
            float small = active_.subtitleSize;
            float width = renderer ? renderer->measureTextWidth(item.badge, small * fontScale, FontWeight::Medium)
                                   : float(item.badge.size()) * small * fontScale * .65f;
            float height = small * fontScale + 4;
            float w = std::max(width + 10, height) * xf.scale;
            if (w < end - x) {
                Vec4 fill = color;
                fill.w *= .16f;
                Rect pill{end - w, cy - height * xf.scale * .5f, w, height * xf.scale};
                out.uiOverlayRects.push_back(makeRectCmd(
                    ctx, pill, pill.h * .5f, xf.fade(active_.badgeColor.value_or(fill)), {}, 0, {}, 0, 0, clip));
                putTextCmd(ctx, out, item.badge, pill.center().x, cy, small, FontWeight::Medium, xf.fade(color), 1,
                           2, clip, xf.scale);
                end -= w + 8 * xf.scale;
            }
        }
        if (end <= x) return;
        if (!item.subtitle.empty()) {
            float small = active_.subtitleSize;
            float spacing = ((size + small) * .5f + 2.f) * fontScale * xf.scale;
            Vec4 secondary = color;
            secondary.w *= .75f;
            putTextCmd(ctx, out, item.subtitle, x, cy + spacing * .5f, small, FontWeight::Regular,
                       xf.fade(active_.subtitleColor.value_or(secondary)), 0, 2, {x, clip.y, end - x, clip.w},
                       xf.scale);
            cy -= spacing * .5f;
        }
        auto label =
            renderer ? fitLabel(*renderer, item.label, (end - x) / xf.scale - 2, measuredSize, weight) : item.label;
        putTextCmd(ctx, out, label, x, cy - .5f * xf.scale, size, weight, xf.fade(color), 0, 2,
                   {x, clip.y, end - x, clip.w}, xf.scale);
    }

    // Preserve the ends of long titles without cutting a UTF-8 code point.
    static std::string fitLabel(Renderer &renderer, const std::string &text, float width, float size,
                                FontWeight weight) {
        auto fits = [&](const std::string &s) { return renderer.measureTextWidth(s, size, weight) <= width; };
        if (text.size() < 256 && fits(text)) return text;
        auto trim = [&](size_t length) {
            size_t a = length / 2, b = text.size() - length + a;
            while (a && (text[a] & 0xc0) == 0x80)
                --a;
            while (b < text.size() && (text[b] & 0xc0) == 0x80)
                ++b;
            return text.substr(0, a) + "…" + text.substr(b);
        };
        size_t low = 0, high = std::min<size_t>(text.size(), 256);
        while (low + 1 < high) {
            size_t mid = (low + high) / 2;
            if (fits(trim(mid)))
                low = mid;
            else
                high = mid;
        }
        return trim(low);
    }

    struct Panel {
        bool anchored = false, picker = false;
        int checked = -1;
        Rect frame;
        std::vector<Item> items;
        std::vector<float> offsets; // Row starts followed by the final bottom edge
        int selected = -1;
        float scroll = 0.0f;
        float elapsed = 0;
        Spring1D reveal{0.0f, 0.22f, 0.85f};
    };

    void drawAnchored(const ElementContext &ctx, DrawList &out, const Panel &panel, const ThemeColors &theme,
                      Renderer *renderer, Vec2 anchorPt, const Style &st,
                      const GlassStyleOverride &panelGlass) const {
        float t = clampf(panel.reveal.value, 0.0f, 1.1f);
        if (std::abs(t - 1.f) < .001f) t = 1;
        if (t <= .02f || panel.frame.h < 16) return;
        DrawList::ScopedOverlayGroup menuScope(out, DrawList::OverlayLayer::Menu);
        auto xf = drawFloatingPopover(ctx, out, panel.frame, anchorPt, t, panelGlass);
        Rect body = xf.rect(panel.frame.inset(6));
        Vec4 clip{body.x, body.y, body.w, body.h};
        for (int i = 0; i < int(panel.items.size()); ++i) {
            Rect row = rowRect(panel, i).inset(st.popoverPadding, 0);
            Rect r = xf.rect(row);
            float top = std::max(r.y, body.y), bottom = std::min(r.bottom(), body.bottom());
            if (bottom <= top || r.w <= 0) continue;
            Vec4 rowClip{r.x, top, r.w, bottom - top};
            const auto &item = panel.items[i];
            float cy = r.center().y;
            auto rect = [&](Rect box, float radius, Vec4 color) {
                out.uiOverlayRects.push_back(
                    makeRectCmd(ctx, box, radius * xf.scale, xf.fade(color), {}, 0, {}, 0, 0, clip, -1));
            };
            if (item.isSeparator()) {
                float inset = st.separatorInset * xf.scale;
                float thick = st.separatorThickness * xf.scale;
                if (r.w > inset * 2.f)
                    rect({r.x + inset, cy - thick * .5f, r.w - inset * 2.f, thick}, 0, theme.separator);
                continue;
            }
            bool highlighted = panel.selected == i && selectable(item);
            if (highlighted && (!item.picker || !item.customContent)) {
                Rect selR = r.inset(0, st.selectionInsetY * xf.scale);
                if (selR.h > 0)
                    rect(selR, st.selectionRadius.value_or(6.f),
                         st.selectionColor.value_or(Vec4::hex(ctx.darkMode ? 0x0a84ff : 0x0070f5)));
            }
            Vec4 fg = foreground(theme, item, highlighted, true);
            if (item.customContent) {
                auto token = watch();
                auto copy = item;
                copy.customContent({ctx, out, copy, row, xf, rowClip, fg, highlighted, item.checked});
                if (token.expired()) return;
                continue;
            }
            auto label = [&](const std::string &s, float x, float size, Vec4 color, int align, Vec4 bounds) {
                putTextCmd(ctx, out, s, x, cy - (align == 1 ? 0.f : .5f) * xf.scale, size, FontWeight::Regular,
                           xf.fade(color), align, 2, bounds, xf.scale);
            };
            if (st.showsStateColumn && panel.checked >= 0) {
                if (!stateSymbol(item, item.checked).empty())
                    label(stateSymbol(item, item.checked), r.x + 10 * xf.scale, 11, fg, 1, rowClip);
                r.x += 14 * xf.scale;
                r.w -= 14 * xf.scale;
            }
            float origin = r.x + indent(item) * xf.scale;
            bool image = item.imageVisible.value_or(st.showsImages) &&
                         (item.artwork || item.reserveIcon || !item.symbol.empty());
            if (image && item.artwork) {
                float x = row.x + indent(item) + (st.showsStateColumn && panel.checked >= 0 ? 14 : 0);
                if (!drawArtwork(ctx, out, item, {x + 4.5f, row.center().y - 8, 16, 16}, rowClip, xf)) return;
            } else if (image && !item.symbol.empty())
                label(item.symbol, origin + 12.5f * xf.scale, item.symbolSize, fg, 1, rowClip);
            float start = origin + (image ? 26 : 9) * xf.scale;
            float end = r.right() - (!item.children.empty() ? 20 : 9) * xf.scale;
            if (!item.children.empty())
                putTextCmd(ctx, out, item.picker ? "sf:chevron.up.chevron.down" : "sf:chevron.right",
                           r.right() - (item.picker ? 10.f : 8.f) * xf.scale, cy, 10,
                           item.picker ? FontWeight::Bold : FontWeight::Regular,
                           xf.fade(highlighted || item.picker ? fg : theme.textDisabled), 1, 2, clip, xf.scale);
            if (!item.detail.empty()) {
                end += (item.picker ? 4.5f : 1.f) * xf.scale;
                label(item.detail, end, 13, highlighted || item.picker ? fg : theme.textDisabled, 2, clip);
                end -= (item.detail.size() > 3 ? 42 : 27) * xf.scale;
            }
            drawTitle(ctx, out, renderer, item, start, end, cy, rowClip, fg, xf);
        }
    }

    // A callback may close, replace or destroy the menu. A copy gets its own lifetime.
    struct Epoch {
        std::shared_ptr<char> key;
        Epoch() = default;
        Epoch(const Epoch &) {}
        Epoch &operator=(const Epoch &) {
            key.reset();
            return *this;
        }
        Epoch(Epoch &&other) noexcept { other.key.reset(); }
        Epoch &operator=(Epoch &&other) noexcept {
            key.reset();
            other.key.reset();
            return *this;
        }
    };
    mutable Epoch epoch_;
    std::weak_ptr<char> watch() const {
        if (!epoch_.key) epoch_.key = std::make_shared<char>();
        return epoch_.key;
    }
    bool shown_ = false;
    std::function<bool(const InputEvent &, Rect)> capture_;
    Rect capturedRow_{};
    void didShow() {
        shown_ = true;
        auto callback = onShow;
        if (callback) callback();
    }
    void finishClose(bool allowAnimate = false) {
        bool open = isOpen();
        if (allowAnimate && open && panels_.front().anchored && active_.animates &&
            panels_.front().reveal.value > 0.02f) {
            closingPanel_ = std::move(panels_.front());
            closingPanel_->selected = -1;
            closingPanel_->reveal.response = 0.32f;
            closingPanel_->reveal.dampingRatio = 0.89f;
            closingPanel_->reveal.target = 0.0f;
            closingAnchor_ = anchor_;
            closingStyle_ = active_;
            closingElapsed_ = 0.0f;
        } else {
            closingPanel_.reset();
        }
        panels_.clear();
        shown_ = pressed_ = initialRelease_ = moved_ = false;
        auto cancel = std::exchange(capture_, {});
        auto callback = onClose;
        if (cancel) cancel(InputEvent::signal(InputEvent::Cancel), capturedRow_);
        if (open && callback) callback();
    }

    bool dispatchRowInput(const InputEvent &ev) {
        using E = InputEvent;
        if (capture_) {
            if (ev.type == E::ContextMenu || ev.type == E::MiddleMouseDown || ev.type == E::MiddleMouseUp) return true;
            bool escape = ev.type == E::KeyDown && ev.keyCode == KeyCode::Escape;
            bool cancel = ev.type == E::FocusLost || ev.type == E::Cancel || escape;
            auto fn = capture_;
            if (cancel || ev.type == E::MouseUp) capture_ = {};
            auto token = watch();
            fn(cancel ? E::signal(E::Cancel) : ev, capturedRow_);
            return token.expired() || !cancel || escape;
        }
        bool key = ev.type == E::KeyDown;
        if (!key && ev.type != E::MouseDown && ev.type != E::MouseMove && ev.type != E::Scroll) return false;
        Vec2 pt{ev.x, ev.y};
        int level = key ? int(panels_.size()) - 1 : panelAt(pt);
        if (level < 0 || (panels_.back().picker && level + 1 < int(panels_.size()))) return false;
        const auto &panel = panels_[level];
        int i = key ? panel.selected : rowAt(panel, pt);
        if (i < 0 || !panel.items[i].onInput || !selectable(panel.items[i])) return false;
        auto fn = panel.items[i].onInput;
        auto box = rowRect(panel, i).inset(panel.anchored ? active_.popoverPadding : active_.menuPaddingX, 0);
        auto token = watch();
        bool consumed = fn(ev, box);
        if (token.expired()) return true;
        if (consumed && ev.type == E::MouseDown) {
            pressed_ = initialRelease_ = false;
            panels_.resize(level + 1);
            panels_[level].selected = i;
            capture_ = std::move(fn);
            capturedRow_ = box;
        }
        return consumed;
    }
    template <class Rows, class F> static void visit(Rows &rows, const F &fn) {
        for (auto &row : rows) {
            fn(row);
            visit(row.children, fn);
        }
    }
    static const Item *shortcutMatch(const std::vector<Item> &rows, const InputEvent &ev) {
        for (const auto &item : rows) {
            if (!selectable(item)) continue;
            if (item.hidden && (!item.allowsShortcutWhenHidden || !item.children.empty())) continue;
            if (item.children.empty() && item.shortcut.matches(ev)) return &item;
            if (auto child = shortcutMatch(item.children, ev)) return child;
        }
        return nullptr;
    }
    bool validateItems(std::vector<Item> &rows) {
        if (!validate) return true;
        auto token = watch();
        auto check = validate;
        visit(rows, [&](Item &item) {
            if (!token.expired() && !item.isSeparator() && !item.isSectionHeader) item.enabled = check(item);
        });
        return !token.expired();
    }
    int perform(Item item) {
        if (item.hidden || !item.children.empty()) return 0;
        if (validate) {
            auto token = watch();
            auto check = validate;
            item.enabled = check(item);
            if (token.expired()) return 0;
        }
        if (!selectable(item)) return 0;
        return send(item, style.selectionMode);
    }
    int send(const Item &item, SelectionMode mode) {
        // Explicit groups replace native target/action identity. Positive IDs
        // persist the user's choice across snapshots, including nested menus.
        if (mode != SelectionMode::Manual && !item.selectionGroup.empty() && item.id > 0) {
            const bool next = mode == SelectionMode::SelectOne || !item.checked || item.mixed;
            visit(items, [&](Item &candidate) {
                if (candidate.selectionGroup != item.selectionGroup || candidate.id <= 0) return;
                if (candidate.id != item.id && mode == SelectionMode::SelectAny) return;
                candidate.mixed = false;
                candidate.checked = candidate.id == item.id && next;
            });
        }
        int id = item.id;
        auto callback = item.action;
        if (!callback && id <= 0) return 0;
        close();
        if (callback) callback();
        return callback ? 0 : id;
    }

    Style active_;
    std::vector<Panel> panels_;
    std::optional<Panel> closingPanel_;
    Vec2 closingAnchor_{};
    Style closingStyle_{};
    mutable GlassStyleOverride lastAnchoredGlass_{};
    mutable bool hasLastAnchoredGlass_ = false;
    float closingElapsed_ = 0.0f;
    Vec2 viewport_;
    Vec2 anchor_, pressOrigin_;
    bool initialRelease_ = false;
    bool pressed_ = false;
    bool moved_ = false;

    static void removeHidden(std::vector<Item> &items) {
        std::erase_if(items, [](const Item &item) { return item.hidden; });
        for (Item &item : items) {
            if (item.children.empty()) continue;
            removeHidden(item.children);
            if (item.children.empty()) item.enabled = false;
        }
    }
    static bool selectable(const Item &item) {
        return item.enabled && !item.isSeparator() && !item.isSectionHeader;
    }

    void layout(Panel &panel) const {
        float y = panel.anchored ? active_.popoverPaddingY.value_or(active_.popoverPadding) : 5.f;
        panel.offsets.clear();
        panel.offsets.reserve(panel.items.size() + 1);
        for (const auto &item : panel.items) {
            panel.offsets.push_back(y);
            float h = item.isSeparator() ? active_.separatorHeight.value_or(panel.anchored ? 18.f : 11.f)
                                         : active_.rowHeight.value_or(panel.anchored ? 28.f : 24.f);
            bool prominent = !panel.anchored && item.prominent;
            if (prominent) h = active_.rowHeight.value_or(28.f);
            if (!item.subtitle.empty() && !item.isSeparator() && !item.customContent)
                h = std::max(h, active_.fontSize + active_.subtitleSize + 12);
            y += std::max(1.f, item.height.value_or(h)) + (prominent ? 5.f : 0.f);
        }
        panel.offsets.push_back(y);
    }
    static float contentHeight(const Panel &panel) { return panel.offsets.back() + panel.offsets.front(); }
    float panelHeight(const Panel &panel) const {
        float h = contentHeight(panel);
        return active_.maximumHeight > 0 ? std::min(h, active_.maximumHeight) : h;
    }

    static float maxScroll(const Panel &panel) { return std::max(0.0f, contentHeight(panel) - panel.frame.h); }

    Panel makePanel(Vec2 anchor, std::vector<Item> items) const {
        Panel panel;
        panel.items = std::move(items);
        layout(panel);
        for (int i = 0; i < int(panel.items.size()); ++i)
            if (panel.items[i].checked || panel.items[i].mixed || !panel.items[i].offSymbol.empty())
                panel.checked = i;
        panel.frame.w = std::min(220.0f, viewport_.x);
        panel.frame.h = std::min(panelHeight(panel), viewport_.y);
        panel.frame.x = clampf(anchor.x, 0.0f, viewport_.x - panel.frame.w);
        panel.frame.y = clampf(anchor.y, 0.0f, viewport_.y - panel.frame.h);
        return panel;
    }

    static Rect rowRect(const Panel &panel, int i) {
        float h = panel.offsets[i + 1] - panel.offsets[i];
        if (!panel.anchored && panel.items[i].prominent) h -= 5.f;
        return {panel.frame.x, panel.frame.y + panel.offsets[i] - panel.scroll, panel.frame.w, h};
    }

    static int rowAt(const Panel &panel, Vec2 point) {
        float rim = panel.anchored ? 6.f : 5.f;
        if (!panel.frame.contains(point) || point.y < panel.frame.y + rim || point.y >= panel.frame.bottom() - rim)
            return -1;
        float y = point.y - panel.frame.y + panel.scroll;
        auto next = std::upper_bound(panel.offsets.begin(), panel.offsets.end(), y);
        if (next == panel.offsets.begin() || next == panel.offsets.end()) return -1;
        int i = int(next - panel.offsets.begin()) - 1;
        return point.y < rowRect(panel, i).bottom() ? i : -1;
    }

    bool visible(size_t level) const {
        const Rect &r = panels_[level].frame;
        for (size_t i = level + 1; i < panels_.size(); ++i) {
            if (panels_[i].picker) continue;
            const Rect &next = panels_[i].frame;
            // The child can cover the 5 pt padding, but never the parent's rows.
            float overlap = std::min(r.right(), next.right()) - std::max(r.x, next.x);
            if (overlap > 5.01f && r.y < next.bottom() && r.bottom() > next.y) return false;
        }
        return true;
    }

    int panelAt(Vec2 point) const {
        for (int i = static_cast<int>(panels_.size()) - 1; i >= 0; --i)
            if (visible(i) && panels_[i].frame.contains(point)) return i;
        return -1;
    }

    void revealChild(int level, int row) {
        if (level + 1 < static_cast<int>(panels_.size()) && panels_[level].selected == row) return;
        panels_.resize(level + 1);
        Panel &parent = panels_.back();
        parent.selected = row;
        const Rect frame = parent.frame;
        Panel child = makePanel({frame.right(), rowRect(parent, row).y - 5.0f}, parent.items[row].children);
        if (parent.items[row].picker) {
            child.picker = true;
            for (int i = 0; i < int(child.items.size()); ++i)
                if (parent.items[row].detail == child.items[i].label) child.checked = child.selected = i;
            child.frame.w = clampf(active_.pickerWidth, 1.f, viewport_.x);
            child.frame.x = clampf(frame.right() - child.frame.w - 9, 0, viewport_.x - child.frame.w);
            float offset = rowRect(child, std::max(0, child.checked)).center().y - child.frame.y;
            float y = rowRect(parent, row).center().y - offset;
            child.frame.y = clampf(y, 0, viewport_.y - child.frame.h);
            child.scroll = clampf(child.frame.y - y, 0, maxScroll(child));
            panels_.push_back(std::move(child));
            return;
        }
        // Attach to the end of the highlighted row, inside the parent rim.
        child.frame.w = clampf(std::max(parent.items[row].submenuWidth, active_.minimumWidth), 1.f, viewport_.x);
        float overlap = std::min(5.f, frame.w * .25f);
        float roomRight = viewport_.x - frame.right() + overlap;
        float roomLeft = frame.x + overlap;
        if (roomRight >= child.frame.w)
            child.frame.x = frame.right() - overlap;
        else if (roomLeft >= child.frame.w)
            child.frame.x = frame.x - child.frame.w + overlap;
        else if (std::max(roomRight, roomLeft) >= std::min(100.0f, viewport_.x * 0.5f)) {
            child.frame.w = std::max(roomRight, roomLeft);
            child.frame.x = roomRight >= roomLeft ? frame.right() - overlap : 0.0f;
        }
        panels_.push_back(std::move(child));
    }

    void hover(Vec2 point) {
        int level = panelAt(point);
        if (level < 0) {
            panels_.back().selected = -1;
            return;
        }
        if (panels_.back().picker && level + 1 < int(panels_.size())) {
            // Moving onto the parent leaves the current checkmark visible
            // without continuing to highlight the previous pointer target.
            panels_.back().selected = -1;
            return;
        }
        int row = rowAt(panels_[level], point);
        if (row < 0) {
            panels_[level].selected = -1;
            return;
        }
        const Item &item = panels_[level].items[row];
        if (selectable(item) && !item.children.empty() && !item.picker) {
            revealChild(level, row);
        } else {
            panels_.resize(level + 1);
            panels_[level].selected = selectable(item) ? row : -1;
        }
    }

    int activate(int level, int row) {
        const Item &item = panels_[level].items[row];
        if (!selectable(item)) return 0;
        if (!item.children.empty()) {
            revealChild(level, row);
            return 0;
        }
        if (!item.action && item.id > 0 && panels_[level].picker && level > 0) {
            int id = item.id;
            auto &parent = panels_[level - 1];
            if (parent.selected >= 0) parent.items[parent.selected].detail = item.label;
            panels_.resize(level);
            return id;
        }
        return send(item, active_.selectionMode);
    }

    void selectRow(Panel &panel, int start, int step) {
        int count = static_cast<int>(panel.items.size());
        for (int i = 0; i < count; ++i) {
            int index = ((start + i * step) % count + count) % count;
            if (!selectable(panel.items[index])) continue;
            panel.selected = index;
            Rect row = rowRect(panel, index);
            float rim = panel.anchored ? 6.f : 5.f;
            if (row.y < panel.frame.y + rim)
                panel.scroll -= panel.frame.y + rim - row.y;
            else if (row.bottom() > panel.frame.bottom() - rim)
                panel.scroll += row.bottom() - panel.frame.bottom() + rim;
            panel.scroll = clampf(panel.scroll, 0.0f, maxScroll(panel));
            return;
        }
    }

    int keyInput(uint32_t code) {
        Panel &panel = panels_.back();
        int count = static_cast<int>(panel.items.size());
        int level = static_cast<int>(panels_.size()) - 1;
        switch (code) {
        case KeyCode::Escape:
            if (level > 0)
                panels_.pop_back();
            else
                requestClose();
            break;
        case KeyCode::LeftArrow:
            if (level > 0) panels_.pop_back();
            break;
        case KeyCode::DownArrow:
            selectRow(panel, panel.selected < 0 ? (panel.checked >= 0 ? panel.checked + 1 : 0) : panel.selected + 1, 1);
            break;
        case KeyCode::UpArrow:
            selectRow(panel, panel.selected < 0 ? (panel.checked >= 0 ? panel.checked - 1 : count - 1) : panel.selected - 1, -1);
            break;
        case KeyCode::Home:
            selectRow(panel, 0, 1);
            break;
        case KeyCode::End:
            selectRow(panel, count - 1, -1);
            break;
        case KeyCode::RightArrow:
            if (panel.selected >= 0 && !panel.items[panel.selected].children.empty()) {
                revealChild(level, panel.selected);
                if (!panels_.back().picker) selectRow(panels_.back(), 0, 1);
            }
            break;
        case KeyCode::Return:
        case KeyCode::KeypadEnter:
            if (panel.selected >= 0) {
                // An action can destroy the owning tab or menu.
                if (panel.items[panel.selected].children.empty()) return activate(level, panel.selected);
                revealChild(level, panel.selected);
                if (!panels_.back().picker) selectRow(panels_.back(), 0, 1);
            }
            break;
        default:
            break;
        }
        return 0;
    }
};

class PopoverMenu : public ContextMenu {
  public:
    void openRelativeTo(Rect rect, float vpW, float vpH, float width = 264) {
        openPopover({rect.center().x, rect.bottom()}, vpW, vpH, width);
    }
    void applyStyle(const OverlayConfig &cfg) { ContextMenu::applyStyle(cfg, true); }
    void open(Vec2 anchor, float vpW, float vpH, float width = 264) { openPopover(anchor, vpW, vpH, width); }
};

} // namespace lg
