// Included by elements.hpp
#pragma once
namespace lg {

// One independent slot. No default text, image, menu commands or actions.
// Item widths are in points. A zero width shares the remaining space.
class Tab {
  public:
    enum class Edge { Leading, Trailing };
    using State = ControlState;
    using Painter = ControlPainter;
    struct Style {
        float contentInsetX = 7, contentInsetY = 3, spacing = 0;
        // Both receive the pill rectangle. A background replaces the stock surface.
        Painter drawBackground, drawOverlay;
        bool showsFocusRing = true;
    };
    struct Item {
        float width = 0;
        std::function<void(const ElementContext &, DrawList &, Rect)> draw;
        std::function<void()> onClick;
        Edge edge = Edge::Leading;
        bool enabled = true;
        // A leading icon may yield its slot to Close in a narrow tab.
        bool shareCloseSlot = false;
        Painter drawWithState{}; // Takes precedence over draw.
        std::function<bool(Rect, Vec2)> hitTest{}; // Restrict hits within the slot.
        // Replaces onClick. Receives primary down, captured moves and up (even outside)
        // or cancellation, plus key downs while focused. Coordinates are in window points.
        std::function<void(const InputEvent &, Rect)> onInput{};
    };

    Rect frame;
    bool selected = true;
    bool showMoreOptions = false;
    bool showActionsOnHover = true;
    GlassStyleOverride glassStyle;
    ContextMenu contextMenu;
    std::function<void()> onSelect, onClose, onReload;
    std::function<void(int)> onMenuItem;
    TabTransition transition;
    Style style;

    size_t addItem(Item item) {
        auto notify = cancel();
        const size_t index = items_.size();
        items_.push_back(std::move(item));
        if (notify) notify();
        return index;
    }
    void removeItem(size_t i) {
        if (i >= items_.size()) return;
        auto notify = cancel();
        if (focused_ == int(i)) focused_ = NoneHit;
        if (focused_ > int(i)) --focused_;
        items_.erase(items_.begin() + i);
        if (notify) notify();
    }
    void clearItems() {
        auto notify = cancel();
        if (focused_ >= 0) blur();
        items_.clear();
        if (notify) notify();
    }
    size_t itemCount() const { return items_.size(); }
    Rect itemRect(size_t i) const {
        if (i >= items_.size()) return {};
        const auto boxes = layout();
        return boxes.items[i];
    }
    void setEnabled(bool value) {
        enabled_ = value;
        if (value) return;
        blur();
        contextMenu.close();
        auto notify = cancel();
        if (notify) notify();
    }
    void setItemEnabled(size_t i, bool value) {
        if (i >= items_.size()) return;
        items_[i].enabled = value;
        if (value) return;
        if (focused_ == int(i)) blur();
        if (captured_ == int(i)) {
            auto notify = cancel();
            if (notify) notify();
        }
    }
    // The host owns focus traversal. Return or Space activates the focused target.
    void focus() { if (enabled_) focused_ = BodyHit; }
    void blur() { focused_ = NoneHit; }
    bool focusItem(size_t i) {
        if (!enabled_ || i >= items_.size() || !items_[i].enabled || !visible(layout(), i)) return false;
        focused_ = int(i);
        return true;
    }
    State state() const {
        return {selected, hovered_, hovered_ && captured_ == BodyHit, focused_ == BodyHit, enabled_};
    }

    // Use moveTo for animated geometry changes. Assign frame directly for initial layout.
    void moveTo(Rect destination) {
        transition.start(frame, destination);
        frame = transition.value();
    }
    void tick(float seconds) {
        if (transition.running()) {
            transition.tick(seconds);
            frame = transition.value();
        }
        contextMenu.tick(seconds);
    }

    bool input(const InputEvent &e, const ElementContext &ctx) {
        using E = InputEvent;
        if (e.type == E::FocusLost || e.type == E::Cancel) {
            bool handled = captured_ != NoneHit || contextMenu.isOpen() || focused_ != NoneHit;
            auto notify = cancel(e.type);
            if (e.type == E::FocusLost) blur();
            contextMenu.close();
            if (notify) notify();
            return handled;
        }
        if (!enabled_) return false;
        if (contextMenu.isOpen()) {
            auto callback = onMenuItem;
            int id = contextMenu.input(e);
            if (id > 0 && callback) callback(id);
            return true;
        }
        if (e.type == E::KeyDown) {
            if (focused_ == NoneHit || captured_ != NoneHit) return false;
            if (focused_ >= 0) {
                auto boxes = layout();
                if (!visible(boxes, focused_)) return false;
                if (items_[focused_].onInput) return dispatch(focused_, e, boxes.items[focused_]);
            }
            if (e.cmd || e.ctrl || e.alt || (e.ch != ' ' && e.keyCode != KeyCode::Return &&
                                             e.keyCode != KeyCode::KeypadEnter)) return false;
            auto action = focused_ == BodyHit ? onSelect : items_[focused_].onClick;
            if (!action) return false;
            action();
            return true;
        }
        if (captured_ == BodyHit && (e.type == E::MouseMove || e.type == E::PointerLeave))
            shine_.update(frame.inset(2.5f, 3), {e.x,e.y});
        if (e.type == E::PointerLeave) {
            hovered_ = false;
            return captured_ != NoneHit;
        }
        if (e.type != E::MouseMove && e.type != E::MouseDown && e.type != E::MouseUp && e.type != E::ContextMenu &&
            e.type != E::MiddleMouseDown && e.type != E::MiddleMouseUp)
            return false;
        point_ = {e.x, e.y};
        hovered_ = frame.w > 0 && frame.h > 0 && frame.contains(point_);
        if (captured_ >= 0 && items_[captured_].onInput && (e.type == E::MouseMove || e.type == E::MouseUp)) {
            int held = captured_;
            if (e.type == E::MouseUp) captured_ = NoneHit;
            return dispatch(held, e, itemRect(held));
        }
        if (e.type == E::MouseMove) return hovered_ || captured_ != NoneHit;
        if (e.type == E::ContextMenu) {
            if (!hovered_ || contextMenu.items.empty()) return false;
            auto notify = cancel();
            contextMenu.open(point_, ctx.vpW, ctx.vpH);
            if (notify) notify();
            return true;
        }
        if (captured_ != NoneHit && (e.type == E::MiddleMouseDown || e.type == E::MouseDown)) return false;
        if (e.type == E::MiddleMouseDown) {
            if (!hovered_ || !onClose) return false;
            captured_ = MiddleHit;
            return true;
        }
        if (e.type == E::MiddleMouseUp) {
            if (captured_ != MiddleHit) return false;
            captured_ = NoneHit;
            auto close = onClose;
            if (hovered_ && close) close();
            return true;
        }
        if (captured_ == MiddleHit) return false;
        auto boxes = layout();
        int target = hovered_ ? hit(boxes, point_) : NoneHit;
        if (e.type == E::MouseDown) {
            captured_ = target;
            if (target == BodyHit) { shine_ = {}; shine_.update(frame.inset(2.5f, 3), point_); }
            if (target >= 0 && items_[target].onInput) return dispatch(target, e, boxes.items[target]);
            return target != NoneHit;
        }
        int held = std::exchange(captured_, NoneHit);
        if (held == NoneHit) return false;
        if (held != target) return true;
        // A click callback may remove this tab.
        std::function<void()> action;
        if (held == MoreHit) {
            contextMenu.openPopover({boxes.more.center().x, frame.bottom() - 1}, ctx.vpW, ctx.vpH);
            hovered_ = false;
        } else if (held == CloseHit)
            action = onClose;
        else if (held == ReloadHit)
            action = onReload;
        else if (held == BodyHit)
            action = onSelect;
        else if (held >= 0)
            action = items_[held].onClick;
        if (action) action();
        return true;
    }

    void draw(const ElementContext &ctx, DrawList &out, Renderer *renderer = nullptr) const {
        if (frame.w <= 5 || frame.h <= 6) return;
        const Rect pill = frame.inset(2.5f, 3);
        if (style.drawBackground)
            style.drawBackground(ctx, out, pill, state());
        else if (selected || captured_ == BodyHit)
            drawTabSurface(ctx, out, pill, hovered_, false, false, true, glassStyle, captured_ == BodyHit,
                           false, {}, &shine_);
        else if (hovered_)
            out.uiMainRects.push_back(makeRectCmd(ctx, pill, 15, toolbarInk(ctx, .05f)));
        auto boxes = layout();
        for (size_t i = 0; i < items_.size(); ++i) {
            auto &item = items_[i];
            if (!visible(boxes, i)) continue;
            Rect slot = boxes.items[i];
            if (item.drawWithState) {
                bool over = hovered_ && contains(item, slot, point_);
                item.drawWithState(ctx, out, slot, {selected, over, over && captured_ == int(i),
                                                    focused_ == int(i), enabled_ && item.enabled});
            } else if (item.draw)
                item.draw(ctx, out, slot);
        }
        if (boxes.more.w > 0) drawMoreOptions(ctx, out, boxes.more.center(), ctx.darkMode ? .82f : .51f);
        if (!showActionsOnHover || hovered_) {
            if (boxes.close.w > 0)
                drawTabClose(ctx, out, boxes.close.center(), captured_ == CloseHit && boxes.close.contains(point_));
            if (boxes.reload.w > 0) drawTabReload(ctx, out, boxes.reload.center());
        }
        if (style.showsFocusRing && ctx.windowActive) {
            if (focused_ == BodyHit) drawFocusRing(ctx, out, pill);
            if (focused_ >= 0 && visible(boxes, focused_)) drawFocusRing(ctx, out, boxes.items[focused_]);
        }
        if (style.drawOverlay) style.drawOverlay(ctx, out, pill, state());
        contextMenu.draw(ctx, out, renderer);
    }

  private:
    enum { NoneHit = -1, BodyHit = -2, CloseHit = -3, ReloadHit = -4, MoreHit = -5, MiddleHit = -6 };
    int captured_ = NoneHit, focused_ = NoneHit;
    bool enabled_ = true;
    bool hovered_ = false;
    Vec2 point_;
    GlassShineAnchor shine_;
    std::vector<Item> items_;
    bool dispatch(int i, const InputEvent &e, Rect slot) {
        auto input = items_[i].onInput;
        input(e, slot);
        return true;
    }
    // Finish changing internal state before notifying a handler that can remove this tab.
    std::function<void()> cancel(InputEvent::Type cause = InputEvent::Cancel) {
        int held = std::exchange(captured_, NoneHit);
        hovered_ = false;
        if (held < 0 || !items_[held].onInput) return {};
        return [input = items_[held].onInput, slot = itemRect(held), cause] {
            input(InputEvent::signal(cause), slot);
        };
    }
    struct Boxes {
        Rect close, reload, more;
        std::vector<Rect> items;
        size_t shared = size_t(-1);
    };
    Boxes layout() const {
        Boxes b;
        b.items.resize(items_.size());
        if (frame.w <= 5 || frame.h <= 6) return b;
        float dx = std::max(0.f, style.contentInsetX), dy = std::max(0.f, style.contentInsetY);
        if (frame.h <= dy * 2) return b;
        float left = frame.x + dx, right = frame.right() - dx;
        const float gap = std::max(0.f, style.spacing);
        auto take = [&](float width, Edge edge) {
            if (width <= 0 || right - left + .001f < width) return Rect{};
            float x = edge == Edge::Leading ? left : right - width;
            if (edge == Edge::Leading)
                left += width + gap;
            else
                right -= width + gap;
            return Rect{x, frame.y + dy, width, frame.h - 2 * dy};
        };
        // Reserve the same slots at rest and on hover. Never move user content on hover.
        if (onClose) b.close = take(22, Edge::Leading);
        if (showMoreOptions && !contextMenu.items.empty()) b.more = take(23, Edge::Trailing);
        if (onReload) b.reload = take(21, Edge::Trailing);
        float fixed = 0;
        size_t flex = 0;
        for (auto &item : items_) {
            if (item.width > 0)
                fixed += item.width;
            else
                ++flex;
        }
        if (!items_.empty()) fixed += gap * (items_.size() - 1);
        if (b.close.w > 0 && !items_.empty() && items_[0].shareCloseSlot && items_[0].edge == Edge::Leading &&
            items_[0].width > 0 && items_[0].width <= b.close.w && right - left < fixed + (flex ? 32.f : 0.f)) {
            b.shared = 0;
            fixed -= items_[0].width + (items_.size() > 1 ? gap : 0);
        }
        float share = flex ? std::max(0.f, right - left - fixed) / flex : 0;
        for (size_t i = 0; i < items_.size(); ++i) {
            const auto &item = items_[i];
            if (b.shared == i) {
                b.items[i] = b.close.inset((b.close.w - item.width) * .5f, 0);
                continue;
            }
            b.items[i] = take(item.width > 0 ? item.width : share, item.edge);
        }
        return b;
    }
    bool visible(const Boxes &b, size_t i) const {
        return b.items[i].w > 0 && (i != b.shared || (showActionsOnHover && !hovered_));
    }
    static bool contains(const Item &item, Rect slot, Vec2 p) {
        return slot.contains(p) && (!item.hitTest || item.hitTest(slot, p));
    }
    int hit(const Boxes &b, Vec2 p) const {
        auto inside = [&](Rect r) { return r.w > 0 && r.contains(p); };
        if (inside(b.close)) return CloseHit;
        if (inside(b.reload)) return ReloadHit;
        if (inside(b.more)) return MoreHit;
        for (size_t i = 0; i < b.items.size(); ++i)
            if (visible(b, i) && (items_[i].onClick || items_[i].onInput) && contains(items_[i], b.items[i], p))
                return items_[i].enabled ? int(i) : NoneHit;
        return BodyHit;
    }
};

} // namespace lg
