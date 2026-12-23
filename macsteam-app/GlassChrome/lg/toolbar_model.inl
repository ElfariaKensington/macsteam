// Included by elements.hpp. Layout and action routing only. The host owns
// presentation, including the overflow affordance and any menu it opens.
#pragma once
namespace lg {

struct ToolbarItem {
    std::string id, label, badge, toolTip;
    ToolbarIcon icon;
    ControlPainter draw;
    int tag = 0, visibilityPriority = 0;
    float width = 36;
    bool enabled = true, hidden = false, selectable = false, movable = true;
    bool autovalidates = true; // Validate during layout. Activation always rechecks.
    std::function<bool()> validation;
    std::function<void()> action;
    std::string paletteLabel, accessibilityLabel;

    // Validation predicates should only inspect host state.
    bool validate() const { return enabled && (!validation || validation()); }
};

struct ToolbarLayout {
    struct Slot {
        std::string id;
        Rect frame;
        ControlState state;
    };
    std::vector<Slot> visibleItems;
    std::vector<std::string> overflow;
    Rect overflowFrame;

    const Slot* find(const std::string& id) const {
        for (const auto& slot : visibleItems) if (slot.id == id) return &slot;
        return nullptr;
    }
    std::optional<std::string> hit(Vec2 point) const {
        for (const auto& slot : visibleItems)
            if (slot.state.enabled && slot.frame.contains(point)) return slot.id;
        return {};
    }
};

class ToolbarModel {
    std::vector<ToolbarItem> items_;
    std::optional<std::string> selected_;

    size_t position(const std::string& id) const {
        for (size_t i = 0; i < items_.size(); ++i) if (items_[i].id == id) return i;
        return items_.size();
    }
    void setSelection(std::optional<std::string> id) {
        if (id == selected_) return;
        selected_ = std::move(id);
        if (auto callback = onSelectionChange) callback(selected_);
    }
    static bool available(const ToolbarItem& item) {
        return item.autovalidates ? item.validate() : item.enabled;
    }

  public:
    std::string identifier;
    ToolbarConfig config;
    std::function<void(std::optional<std::string>)> onSelectionChange;
    std::function<void(std::string)> onInsert, onRemove;

    const std::vector<ToolbarItem>& items() const { return items_; }
    const ToolbarItem* find(const std::string& id) const {
        auto index = position(id);
        return index == items_.size() ? nullptr : &items_[index];
    }
    std::optional<std::string> selectedItemIdentifier() const { return selected_; }
    std::vector<std::string> itemIdentifiers() const {
        std::vector<std::string> ids;
        for (const auto& item : items_) ids.push_back(item.id);
        return ids;
    }
    bool insert(ToolbarItem item, size_t index) {
        if (index > items_.size() || item.id.empty() || find(item.id) || !(item.width > 0)) return false;
        items_.insert(items_.begin() + index, std::move(item));
        if (auto callback = onInsert) callback(items_[index].id);
        return true;
    }
    bool append(ToolbarItem item) { return insert(std::move(item), items_.size()); }
    bool replace(ToolbarItem item) {
        auto index = position(item.id);
        if (index == items_.size() || !(item.width > 0)) return false;
        items_[index] = std::move(item);
        const auto& updated = items_[index];
        if (selected_ == updated.id && (updated.hidden || !updated.selectable)) setSelection({});
        return true;
    }
    bool removeAt(size_t index) {
        if (index >= items_.size()) return false;
        auto id = items_[index].id;
        items_.erase(items_.begin() + index);
        if (selected_ == id) setSelection({});
        if (auto callback = onRemove) callback(id);
        return true;
    }
    bool remove(const std::string& id) { return removeAt(position(id)); }
    bool move(const std::string& id, size_t destination) {
        auto from = position(id);
        if (from == items_.size() || destination >= items_.size() || !items_[from].movable) return false;
        auto begin = items_.begin();
        if (from < destination) std::rotate(begin + from, begin + from + 1, begin + destination + 1);
        if (from > destination) std::rotate(begin + destination, begin + from, begin + from + 1);
        return true;
    }
    void clearSelection() { setSelection({}); }
    bool select(const std::string& id) {
        auto item = find(id);
        if (!item || !item->selectable || item->hidden || !item->validate()) return false;
        setSelection(item->id);
        return true;
    }
    // Overflow actions use the same IDs and recheck the current validation.
    bool perform(const std::string& id) {
        auto item = find(id);
        if (!config.visible || !item || item->hidden || !item->validate()) return false;
        auto action = item->action;
        if (item->selectable) setSelection(item->id);
        else if (!action) return false;
        if (action) action();
        return true;
    }

    // Explicit refresh includes items whose automatic validation is off.
    void validateVisibleItems(ToolbarLayout& layout) const {
        for (auto& slot : layout.visibleItems) {
            auto item = find(slot.id);
            slot.state.enabled = config.visible && item && !item->hidden && item->validate();
            slot.state.selected = selected_ == slot.id;
        }
    }

    // Positive fixed widths. Higher priority wins, then earlier display order.
    // Skip oversized items. Reserve overflowWidth only when overflow exists.
    ToolbarLayout layout(Rect bounds, float overflowWidth = 0) const {
        ToolbarLayout result;
        if (!config.visible || bounds.w <= 0 || bounds.h <= std::max(0.f, config.topInset) ||
            config.height <= 0) return result;
        std::vector<size_t> order;
        float gap = std::max(0.f, config.itemGap);
        float total = 0;
        for (size_t i = 0; i < items_.size(); ++i) {
            if (items_[i].hidden) continue;
            total += items_[i].width + (order.empty() ? 0 : gap);
            order.push_back(i);
        }
        float room = bounds.w - clampf(config.rightInset, 0, bounds.w);
        float reserve = total > room ? clampf(overflowWidth, 0, room) : 0;
        std::stable_sort(order.begin(), order.end(), [&](size_t a, size_t b) {
            return items_[a].visibilityPriority > items_[b].visibilityPriority;
        });
        std::vector<bool> shown(items_.size());
        float used = reserve;
        for (size_t i : order) {
            float cost = items_[i].width + (used > 0 ? gap : 0);
            if (used + cost <= room) {
                used += cost;
                shown[i] = true;
            }
        }
        std::vector<float> widths;
        for (size_t i = 0; i < items_.size(); ++i) {
            const auto& item = items_[i];
            if (item.hidden) continue;
            if (!shown[i]) { result.overflow.push_back(item.id); continue; }
            ControlState state;
            state.enabled = available(item);
            state.selected = selected_ == item.id;
            result.visibleItems.push_back({item.id, {}, state});
            widths.push_back(item.width);
        }
        if (reserve > 0) widths.push_back(reserve);
        auto frames = layoutToolbarItems(bounds, config, widths);
        for (size_t i = 0; i < result.visibleItems.size(); ++i) result.visibleItems[i].frame = frames[i];
        if (reserve > 0) result.overflowFrame = frames.back();
        return result;
    }
};

} // namespace lg
