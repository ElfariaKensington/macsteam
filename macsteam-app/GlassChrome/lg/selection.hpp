#pragma once
#include <algorithm>
#include <functional>
#include <optional>
#include <unordered_map>
#include <unordered_set>
#include <utility>
#include <vector>

namespace lg {

// Bind stable IDs to a host's current display order. No view, event or
// platform dependency. All positions are zero-based in that order.
template<class ID, class Hash = std::hash<ID>> class Selection {
    using Set = std::unordered_set<ID, Hash>;
    struct Entry { size_t index; bool enabled; };
    std::vector<ID> items_;
    std::unordered_map<ID, Entry, Hash> index_;
    Set selected_;
    std::optional<ID> focused_, anchor_;
    bool multiple_, allowsEmpty_;

    // Return the enabled item at or after a removal, then try its predecessor.
    std::optional<ID> nearby(size_t start) const {
        for (size_t i = start; i < items_.size(); ++i)
            if (enabled(items_[i])) return items_[i];
        for (size_t i = std::min(start, items_.size()); i > 0; --i)
            if (enabled(items_[i-1])) return items_[i-1];
        return {};
    }
    void update(Set values, std::optional<ID> focus, std::optional<ID> anchor) {
        bool changed = values != selected_;
        bool moved = focus != focused_;
        selected_ = std::move(values);
        focused_ = std::move(focus);
        anchor_ = std::move(anchor);
        if (moved && onFocusChange) {
            auto action = onFocusChange;
            action(focused_);
        }
        if (changed && onChange) {
            auto action = onChange;
            action(selected());
        }
    }

  public:
    struct Modifiers {
        bool toggle = false; // Command or Control
        bool extend = false; // Shift, combine with toggle for an additive range
    };
    std::function<void(std::vector<ID>)> onChange;
    std::function<void(std::optional<ID>)> onFocusChange;

    explicit Selection(bool multiple = false, bool allowsEmpty = true)
        : multiple_(multiple), allowsEmpty_(allowsEmpty) {}

    const std::vector<ID>& items() const { return items_; }
    bool allowsMultipleSelection() const { return multiple_; }
    bool allowsEmptySelection() const { return allowsEmpty_; }
    bool enabled(const ID& id) const {
        auto it = index_.find(id);
        return it != index_.end() && it->second.enabled;
    }
    std::optional<size_t> indexOf(const ID& id) const {
        auto it = index_.find(id);
        if (it == index_.end()) return {};
        return it->second.index;
    }
    bool contains(const ID& id) const { return selected_.contains(id); }
    size_t count() const { return selected_.size(); }
    std::optional<ID> focused() const { return focused_; }
    std::optional<ID> anchor() const { return anchor_; }
    std::vector<ID> selected() const {
        std::vector<ID> result;
        result.reserve(count());
        for (const auto& id : items_) if (contains(id)) result.push_back(id);
        return result;
    }

    // Refresh after a reorder, insertion, removal or enablement change.
    // Duplicate IDs reject the entire refresh. Reordering alone changes
    // selected() display order without firing a membership change.
    bool setItems(std::vector<ID> ids, std::function<bool(const ID&)> isEnabled = {}) {
        decltype(index_) next;
        next.reserve(ids.size());
        for (size_t i = 0; i < ids.size(); ++i) {
            Entry entry{i, !isEnabled || isEnabled(ids[i])};
            if (!next.emplace(ids[i], entry).second) return false;
        }
        size_t old = focused_ ? indexOf(*focused_).value_or(0) : 0;
        items_ = std::move(ids);
        index_ = std::move(next);
        Set values;
        for (const auto& id : selected_) if (enabled(id)) values.insert(id);
        auto focus = focused_;
        if (focus && !enabled(*focus)) {
            focus.reset();
            for (const auto& id : items_) {
                if (values.contains(id)) { focus = id; break; }
            }
            if (!focus) focus = nearby(old);
        }
        if (values.empty() && !allowsEmpty_) {
            if (!focus) focus = nearby(old);
            if (focus) values.insert(*focus);
        }
        update(std::move(values), focus, anchor_ && enabled(*anchor_) ? anchor_ : focus);
        return true;
    }

    // Success means the proposal was accepted, including unchanged values.
    // Invalid or disabled IDs reject the entire proposal.
    bool setSelection(const std::vector<ID>& ids) {
        if (ids.empty()) return clear();
        Set values;
        for (const auto& id : ids) {
            if (!enabled(id)) return false;
            values.insert(id);
        }
        if (!multiple_ && values.size() > 1) return false;
        update(std::move(values), ids.back(), ids.front());
        return true;
    }
    bool clear() {
        if (!allowsEmpty_ && !selected_.empty()) return false;
        update({}, focused_, focused_);
        return true;
    }
    bool selectAll() {
        if (!multiple_) return false;
        std::vector<ID> values;
        for (const auto& id : items_) if (enabled(id)) values.push_back(id);
        return setSelection(values);
    }
    bool focus(const ID& id) {
        if (!enabled(id)) return false;
        update(selected_, id, id);
        return true;
    }
    bool select(const ID& id, Modifiers modifiers = {}) {
        if (!enabled(id)) return false;
        if (multiple_ && modifiers.extend && anchor_) {
            Set values = modifiers.toggle ? selected_ : Set{};
            auto first = *indexOf(*anchor_), last = *indexOf(id);
            if (first > last) std::swap(first, last);
            for (size_t i = first; i <= last; ++i)
                if (enabled(items_[i])) values.insert(items_[i]);
            update(std::move(values), id, anchor_);
        } else if (modifiers.toggle && contains(id)) {
            if (!allowsEmpty_ && count() == 1) return false;
            auto values = selected_;
            values.erase(id);
            update(std::move(values), id, id);
        } else {
            Set values = multiple_ && modifiers.toggle ? selected_ : Set{};
            values.insert(id);
            update(std::move(values), id, id);
        }
        return true;
    }
    bool first(Modifiers modifiers = {}) {
        auto id = nearby(0);
        return id && select(*id, modifiers);
    }
    bool last(Modifiers modifiers = {}) {
        auto id = nearby(items_.size());
        return id && select(*id, modifiers);
    }
    bool next(Modifiers modifiers = {}, bool wrap = false) {
        if (!focused_) return first(modifiers);
        for (size_t i = *indexOf(*focused_) + 1; i < items_.size(); ++i)
            if (enabled(items_[i])) return select(items_[i], modifiers);
        return wrap && first(modifiers);
    }
    bool previous(Modifiers modifiers = {}, bool wrap = false) {
        if (!focused_) return last(modifiers);
        for (size_t i = *indexOf(*focused_); i > 0; --i)
            if (enabled(items_[i-1])) return select(items_[i-1], modifiers);
        return wrap && last(modifiers);
    }
};

} // namespace lg
