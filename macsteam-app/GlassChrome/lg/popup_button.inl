// Included by elements.hpp
#pragma once
#include <unordered_set>

namespace lg {

// A flat, single-selection menu. Use unique positive IDs for options. Zero
// means no choice. Separators and section headers do not need an ID.
class PopUpButton {
  public:
    using Item = ContextMenu::Item;
    // Keep the row model and styling public. The button owns tracking and
    // dispatch so a row action and a value change can occur on the same click.
    class Menu : private ContextMenu {
        friend class PopUpButton;
      public:
        using ContextMenu::items;
        using ContextMenu::style;
        using ContextMenu::glassStyle;
        using ContextMenu::applyStyle;
        using ContextMenu::addSeparator;
        using ContextMenu::isOpen;
        using ContextMenu::bounds;
        using ContextMenu::highlightedItem;
    } contextMenu;

    Rect frame{};
    PushButtonConfig config;
    std::optional<GlassStyleOverride> glassStyle;
    std::string placeholder = "Choose", indicator = "sf:chevron.up.chevron.down";
    float menuWidth = 0, menuGap = 3; // Zero width auto-fits items and is at least the button width.
    bool pullsDown = false; // false = macOS NSPopUpButton (opens over button aligned to checked item); true = pull-down below/above button.
    bool prefersAbove = false, overlay = false;
    ControlPainter drawBackground, drawLabel, drawIndicator;
    std::function<bool(Rect, Vec2)> hitTest;
    std::function<void(int)> onChange, onCommit;

    Item& addItem(std::string label, int id) { return contextMenu.addItem(std::move(label), id); }
    const Item* selectedItem() const { return find(value_); }
    int value() const { return value_; }
    // Silent assignment works before options have loaded. Missing or hidden
    // options show the placeholder until the corresponding ID becomes visible.
    void setValue(int id) {
        if (id == value_) return;
        value_ = id;
        close();
    }
    Rect bounds() const {
        auto r = frame;
        if (r.h <= 0) r.h = config.height;
        return r;
    }
    ControlState state() const {
        auto s = state_;
        s.selected = selectedItem() != nullptr;
        s.pressed = isOpen();
        return s;
    }
    void focus() { state_.focused = state_.enabled; }
    void blur() {
        state_.focused = state_.hovered = false;
        close();
    }
    void setEnabled(bool enabled) {
        state_.enabled = enabled;
        if (!enabled) blur();
    }
    bool isOpen() const { return contextMenu.isOpen(); }
    void close() { if (isOpen()) contextMenu.close(); }
    bool open(const ElementContext& ctx) { return show(ctx, false, true); }

    bool input(const InputEvent& e, const ElementContext& ctx) {
        using E = InputEvent;
        if (!state_.enabled) return false;
        if (e.type == E::FocusLost) { blur(); return false; }
        if (e.type == E::Cancel) {
            state_.hovered = false;
            close();
            return false;
        }
        if (e.type == E::PointerLeave) state_.hovered = false;
        if (e.type == E::MouseMove || e.type == E::MouseDown || e.type == E::MouseUp) {
            Vec2 p{e.x, e.y};
            auto r = bounds();
            state_.hovered = r.w > 0 && r.h > 0 && (hitTest ? hitTest(r, p) : r.contains(p));
        }
        bool plain = !e.cmd && !e.ctrl && !e.alt;
        if (isOpen()) {
            if (e.type == E::KeyDown && plain && e.keyCode == KeyCode::Tab) {
                close();
                return true;
            }
            if (e.type == E::MouseDown && state_.hovered && !contextMenu.bounds().contains({e.x, e.y})) {
                close();
                return true;
            }
            auto event = e;
            if (e.type == E::KeyDown && plain && e.ch == ' ') event.keyCode = KeyCode::Return;
            int id = contextMenu.input(event);
            if (id > 0) commit(id);
            return true;
        }
        if (e.type == E::ContextMenu) {
            auto r = bounds();
            return r.w > 0 && r.h > 0 && (hitTest ? hitTest(r, {e.x, e.y}) : r.contains({e.x, e.y}));
        }
        if (e.type == E::MouseDown) {
            if (!state_.hovered) { blur(); return false; }
            focus();
            if (!show(ctx, false, false)) return false;
            contextMenu.trackOpeningPress({e.x, e.y});
            return true;
        }
        if (e.type != E::KeyDown || !state_.focused || !plain) return false;
        bool up = e.keyCode == KeyCode::UpArrow;
        return (up || e.keyCode == KeyCode::DownArrow || e.keyCode == KeyCode::Return ||
                e.keyCode == KeyCode::KeypadEnter || e.ch == ' ') && show(ctx, up, true);
    }

    void draw(const ElementContext& ctx, DrawList& out, Renderer* renderer = nullptr) {
        Rect r = bounds();
        if (r.w <= 0 || r.h <= 0) { close(); return; }
        auto s = state();
        if (!ctx.windowActive) s.focused = s.hovered = s.pressed = false;
        if (!ctx.showButtonFocusRings || (isOpen() && !pullsDown)) s.focused = false;
        auto theme = themeFor(ctx);
        if (drawBackground) drawBackground(ctx, out, r, s);
        else if (glassStyle) {
            GlassEffect effect;
            effect.style = *glassStyle;
            if (!effect.style.variant) effect.style.variant = GlassVariant::ControlPill;
            effect.overlay = overlay;
            effect.radius = config.cornerRadius;
            if (!s.enabled) effect.style.opacity = effect.style.opacity.value_or(1.f) * .55f;
            effect.draw(ctx, out, r, s);
        } else drawPopUpButtonBackground(ctx, out, r, &config, s, {}, overlay);
        float pad = clampf(config.padX, 0, r.w * .5f);
        float width = drawIndicator || !indicator.empty() ? std::min(16.f, r.w - pad) : 0;
        Rect arrow{r.right() - pad - width, r.y, width, r.h};
        Rect label{r.x + pad, r.y, std::max(0.f, r.w - 2 * pad - width), r.h};
        auto color = config.textColor.value_or(theme.textPrimary);
        if (!s.enabled || !ctx.windowActive) color.w *= .42f;
        if (drawLabel) drawLabel(ctx, out, label, s);
        else if (label.w > 0) {
            auto item = selectedItem();
            putTextCmd(ctx, out, item ? item->label : placeholder, label.x, label.center().y,
                       config.fontSize, config.fontWeight, color, 0, overlay ? 2 : 1, {label.x, label.y, label.w, label.h});
        }
        if (drawIndicator) drawIndicator(ctx, out, arrow, s);
        else if (width > 0)
            putTextCmd(ctx, out, indicator, arrow.center().x, arrow.center().y, 10.5f, FontWeight::Semibold,
                       color, 1, overlay ? 2 : 1, {arrow.x, arrow.y, arrow.w, arrow.h});
        if (renderer) lastRenderer_ = renderer;
        if (isOpen()) {
            if (ctx.vpW <= 0 || ctx.vpH <= 10) { close(); return; }
            place(ctx, renderer ? renderer : lastRenderer_);
            contextMenu.draw(ctx, out, renderer);
        }
    }

  private:
    ControlState state_;
    int value_ = 0;
    Renderer* lastRenderer_ = nullptr;

    const Item* find(int id) const {
        if (id > 0)
            for (const auto& item : contextMenu.items)
                if (item.id == id && !item.hidden && !item.isSeparator() && !item.isSectionHeader)
                    return &item;
        return nullptr;
    }
    void commit(int id) {
        // Recheck live availability if the host changed the model during tracking.
        auto item = find(id);
        if (!item || !item->enabled || !item->children.empty()) return;
        auto action = item->action;
        auto change = onChange, finish = onCommit;
        bool changed = std::exchange(value_, id) != id;
        if (changed && change) change(id);
        if (finish) finish(id);
        if (action) action();
    }
    bool show(const ElementContext& ctx, bool up, bool fromKeyboard) {
        if (isOpen()) return true;
        Rect r = bounds();
        if (!state_.enabled || r.w <= 0 || r.h <= 0 || ctx.vpW <= 0 || ctx.vpH <= 10) return false;
        auto rows = contextMenu.items;
        std::unordered_set<int> ids;
        bool available = false;
        for (auto& row : rows) {
            if (!row.children.empty()) return false;
            bool option = !row.isSeparator() && !row.isSectionHeader;
            if (option && (row.id <= 0 || !ids.insert(row.id).second)) return false;
            available |= option && !row.hidden && row.enabled;
            row.checked = option && row.id == value_;
            row.mixed = false;
            row.action = {}; // Return the ID and dispatch from the live model.
        }
        if (!available) return false;
        if (!contextMenu.begin({r.x, r.bottom()}, std::move(rows), ctx.vpW, ctx.vpH, false, r.w)) return false;
        auto& panel = contextMenu.panels_.front();
        int checkedIdx = -1;
        for (int i = 0; i < int(panel.items.size()); ++i)
            if (panel.items[i].checked) { checkedIdx = i; break; }
        panel.checked = checkedIdx;
        place(ctx, lastRenderer_);
        int start = checkedIdx >= 0 ? checkedIdx : (up ? int(panel.items.size()) - 1 : 0);
        contextMenu.selectRow(panel, start, up ? -1 : 1);
        contextMenu.didShow();
        return true;
    }
    float measureMenuWidth(const ContextMenu::Panel& panel, Renderer* renderer, float& outTextLead) const {
        bool stateColumn = contextMenu.active_.showsStateColumn && (panel.picker || panel.checked >= 0);
        float baseLead = (stateColumn ? 14.0f : 0.0f) + 14.0f;
        outTextLead = baseLead;
        float fontSize = contextMenu.active_.fontSize;
        float maxW = 0.0f;
        for (const auto& item : panel.items) {
            if (item.isSeparator()) continue;
            float iconLead = baseLead + contextMenu.indent(item);
            bool hasImage = item.imageVisible.value_or(contextMenu.active_.showsImages);
            if (hasImage && (item.artwork || item.reserveIcon || !item.symbol.empty())) {
                iconLead += 17.0f;
            }
            float labelW = renderer
                ? renderer->measureTextWidth(item.label, fontSize, item.isSectionHeader ? FontWeight::Semibold : FontWeight::Regular)
                : float(item.label.size()) * fontSize * 0.50f;
            float extraRight = 14.0f;
            if (item.shortcut.key || !item.shortcut.label.empty()) {
                std::string scText = item.shortcut.display();
                float scW = renderer
                    ? renderer->measureTextWidth(scText, fontSize - 1.0f, FontWeight::Regular)
                    : float(scText.size()) * (fontSize - 1.0f) * 0.50f;
                extraRight += 18.0f + scW;
            }
            maxW = std::max(maxW, iconLead + labelW + extraRight);
        }
        return std::max(maxW, std::max(contextMenu.active_.minimumWidth, 96.0f));
    }
    // Reuse the menu's measured row heights, including subtitles, separators
    // and custom rows. Follow the control during layout and viewport changes.
    void place(const ElementContext& ctx, Renderer* renderer = nullptr) {
        auto& panel = contextMenu.panels_.front();
        auto r = bounds();
        float textLead = 28.0f;
        float naturalW = measureMenuWidth(panel, renderer, textLead);
        float height = std::min(contextMenu.panelHeight(panel), ctx.vpH);
        bool resized = height != panel.frame.h;

        if (!pullsDown) {
            // Native macOS NSPopUpButton: pops directly over the button with the
            // checked item aligned vertically and horizontally to the button's label.
            int anchorIdx = panel.checked >= 0 ? panel.checked : 0;
            anchorIdx = std::clamp(anchorIdx, 0, std::max(0, int(panel.items.size()) - 1));
            float rowCenter = 5.0f;
            if (anchorIdx + 1 < int(panel.offsets.size())) {
                rowCenter = 5.0f + 0.5f * (panel.offsets[anchorIdx] + panel.offsets[anchorIdx + 1]);
            }
            float maxScr = std::max(0.0f, contextMenu.panelHeight(panel) - height);
            if (maxScr > 0.0f) {
                float desiredScroll = rowCenter - r.center().y;
                panel.scroll = clampf(desiredScroll, 0.0f, maxScr);
            } else {
                panel.scroll = 0.0f;
            }
            float y = clampf(r.center().y - (rowCenter - panel.scroll), 0.0f, std::max(0.0f, ctx.vpH - height));
            float width = clampf(menuWidth > 0 ? menuWidth : std::max(r.w, naturalW), 1.0f, ctx.vpW);
            float btnLabelX = r.x + clampf(config.padX, 0.0f, r.w * 0.5f);
            float x = clampf(btnLabelX - textLead, 0.0f, std::max(0.0f, ctx.vpW - width));
            panel.frame = {x, y, width, height};
            panel.scroll = std::min(panel.scroll, contextMenu.maxScroll(panel));
            if (resized && panel.selected >= 0) contextMenu.selectRow(panel, panel.selected, 1);
            return;
        }

        // Pull-down button mode (pullsDown == true): opens below or above the button.
        float gap = std::max(0.f, menuGap);
        float above = clampf(r.y - gap, 0, ctx.vpH);
        float below = clampf(ctx.vpH - r.bottom() - gap, 0, ctx.vpH);
        bool up = prefersAbove ? above >= height || above > below : below < height && above > below;
        float room = up ? above : below;
        // If neither side can show a row, allow overlap in the tiny viewport.
        if (room >= std::min(height, 34.f)) height = std::min(height, room);
        float width = clampf(menuWidth > 0 ? menuWidth : std::max(r.w, naturalW), 1.f, ctx.vpW);
        float y = up ? above - height : ctx.vpH - below;
        panel.frame = {clampf(r.x, 0, std::max(0.0f, ctx.vpW - width)), clampf(y, 0, std::max(0.0f, ctx.vpH - height)), width, height};
        panel.scroll = std::min(panel.scroll, contextMenu.maxScroll(panel));
        if (resized && panel.selected >= 0) contextMenu.selectRow(panel, panel.selected, 1);
    }
};

} // namespace lg
