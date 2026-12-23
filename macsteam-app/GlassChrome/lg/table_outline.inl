// Included by elements.hpp
#pragma once
#include <unordered_set>

namespace lg {

struct TableColumn {
    std::string id;
    std::string title;
    float width = 180.0f;
    float minWidth = 60.0f;
    float maxWidth = 0.0f; // <= 0 means unbounded
    bool resizable = true;
    bool autoResize = false; // Expands to fill remaining table width
};

struct TableConfig {
    bool showHeader = true;
    float headerHeight = 26.0f;
    float rowHeight = 26.0f;
    float indentationPerLevel = 14.0f;
    float disclosureWidth = 18.0f;
    float intercellSpacingX = 8.0f;
    bool alternatingRowBackgrounds = false;
    bool allowsMultipleSelection = true;
    bool allowsEmptySelection = true;
    bool allowsColumnResizing = true;
    bool allowsColumnReordering = false;
    bool showsScrollIndicator = true;
    float cornerRadius = 8.0f;
    float fontSize = 13.0f;
    float headerFontSize = 11.5f;
    std::optional<Vec4> backgroundColor;
    std::optional<Vec4> alternatingRowColor;
    std::optional<Vec4> selectionColor;
    std::optional<Vec4> hoverColor;
    std::optional<Vec4> headerBackgroundColor;
    std::optional<Vec4> dividerColor;
    std::optional<Vec4> textColor;
    std::optional<Vec4> selectedTextColor;
    std::optional<Vec4> headerTextColor;
};

struct OutlineNode {
    std::string id;
    std::vector<std::string> cells;
    float height = 0.0f; // <= 0 uses TableConfig::rowHeight
    bool selectable = true;
    bool isGroup = false;
    bool initiallyExpanded = false;
    std::vector<OutlineNode> children;
};

struct TableRow {
    std::string id;
    std::vector<std::string> cells;
    float height = 0.0f;
    bool selectable = true;
};

struct TableCellDrawContext {
    const std::string& rowId;
    size_t visibleRowIndex = 0;
    size_t columnIndex = 0;
    const std::string& columnId;
    int depth = 0;
    bool expandable = false;
    bool expanded = false;
    bool selected = false;
    bool hovered = false;
    bool isGroup = false;
    Rect cellRect{};
    Rect rowRect{};
    const std::string& text;
};

class OutlineView {
public:
    TableConfig config{};
    Rect frame{};
    size_t outlineColumnIndex = 0;
    bool overlay = false; // Draw into uiOverlayRects + tier 2 when hosted inside a sheet or popover

    std::function<void(const std::vector<std::string>&)> onSelectionChange;
    std::function<void(const std::vector<std::string>&)> onActivate;
    std::function<void(const std::vector<std::string>&)> onDelete;
    std::function<void(const std::string&, bool)> onExpansionChange;
    std::function<void(const std::string&, Vec2)> onContextMenu;
    std::function<void(size_t, float)> onColumnResize;
    std::function<void(size_t, size_t)> onColumnReorder;
    std::function<void(const TableCellDrawContext&, const ElementContext&, DrawList&, Renderer&)> customCellRenderer;
    std::function<void(const std::string&, Rect, bool, bool, const ElementContext&, DrawList&)> customRowBackground;

    struct VisibleRow {
        std::string id;
        std::string parentId;
        std::vector<std::string> cells;
        int depth = 0;
        bool expandable = false;
        bool expanded = false;
        bool selectable = true;
        bool isGroup = false;
        float y = 0.0f;
        float height = 26.0f;
    };

private:
    std::vector<TableColumn> columns_;
    std::vector<OutlineNode> roots_;
    std::vector<VisibleRow> visible_;
    std::unordered_set<std::string> expandedIds_;
    std::unordered_set<std::string> knownNodeIds_;
    std::unordered_set<std::string> selectedIds_;
    std::string anchorId_;
    std::string focusId_;
    std::string hoveredId_;
    float scrollY_ = 0.0f;
    float totalContentHeight_ = 0.0f;
    bool focused_ = false;
    bool enabled_ = true;

    // Header interaction state
    int resizingCol_ = -1;
    float resizeStartX_ = 0.0f;
    float resizeStartWidth_ = 0.0f;
    int draggingCol_ = -1;
    float dragStartX_ = 0.0f;
    int hoverReorderTarget_ = -1;

    void collectInitialExpanded(const std::vector<OutlineNode>& nodes) {
        for (const auto& n : nodes) {
            if (!knownNodeIds_.count(n.id)) {
                knownNodeIds_.insert(n.id);
                if (n.initiallyExpanded && !n.children.empty()) {
                    expandedIds_.insert(n.id);
                }
            }
            collectInitialExpanded(n.children);
        }
    }

    void flattenNodes(const std::vector<OutlineNode>& nodes, const std::string& parentId,
                      int depth, std::unordered_set<std::string>& aliveIds) {
        for (const auto& n : nodes) {
            aliveIds.insert(n.id);
            bool expandable = !n.children.empty();
            bool expanded = expandable && expandedIds_.count(n.id) > 0;
            float h = n.height > 0.0f ? n.height : config.rowHeight;
            VisibleRow vr;
            vr.id = n.id;
            vr.parentId = parentId;
            vr.cells = n.cells;
            vr.depth = depth;
            vr.expandable = expandable;
            vr.expanded = expanded;
            vr.selectable = n.selectable;
            vr.isGroup = n.isGroup;
            vr.y = totalContentHeight_;
            vr.height = h;
            totalContentHeight_ += h;
            visible_.push_back(std::move(vr));
            if (expanded) {
                flattenNodes(n.children, n.id, depth + 1, aliveIds);
            }
        }
    }

    void rebuildVisible() {
        visible_.clear();
        totalContentHeight_ = 0.0f;
        std::unordered_set<std::string> aliveIds;
        flattenNodes(roots_, {}, 0, aliveIds);
        // Prune selection of removed/hidden rows while preserving stable IDs
        for (auto it = selectedIds_.begin(); it != selectedIds_.end();) {
            if (!aliveIds.count(*it)) it = selectedIds_.erase(it);
            else ++it;
        }
        if (!aliveIds.count(anchorId_)) anchorId_.clear();
        if (!aliveIds.count(focusId_)) focusId_.clear();
        clampScroll();
    }

    Rect headerRect() const {
        if (!config.showHeader || columns_.empty()) return {frame.x, frame.y, frame.w, 0.0f};
        return {frame.x, frame.y, frame.w, std::min(config.headerHeight, frame.h)};
    }

    Rect bodyRect() const {
        float hh = (config.showHeader && !columns_.empty()) ? std::min(config.headerHeight, frame.h) : 0.0f;
        return {frame.x, frame.y + hh, frame.w, std::max(0.0f, frame.h - hh)};
    }

    float maxScrollY() const {
        return std::max(0.0f, totalContentHeight_ - bodyRect().h);
    }

    void clampScroll() {
        scrollY_ = clampf(scrollY_, 0.0f, maxScrollY());
    }

    std::vector<float> resolvedColumnWidths() const {
        std::vector<float> widths;
        widths.reserve(columns_.size());
        float fixedSum = 0.0f;
        int autoCount = 0;
        for (const auto& c : columns_) {
            float w = std::max(c.minWidth, c.width);
            if (c.maxWidth > 0.0f) w = std::min(w, c.maxWidth);
            widths.push_back(w);
            if (c.autoResize) ++autoCount;
            else fixedSum += w;
        }
        if (autoCount > 0 && frame.w > 0.0f) {
            float rem = std::max(0.0f, frame.w - fixedSum);
            float each = rem / (float)autoCount;
            for (size_t i = 0; i < columns_.size(); ++i) {
                if (columns_[i].autoResize) {
                    float w = std::max(columns_[i].minWidth, each);
                    if (columns_[i].maxWidth > 0.0f) w = std::min(w, columns_[i].maxWidth);
                    widths[i] = w;
                }
            }
        }
        return widths;
    }

    int findVisibleIndex(const std::string& id) const {
        for (size_t i = 0; i < visible_.size(); ++i) {
            if (visible_[i].id == id) return (int)i;
        }
        return -1;
    }

    int hitRowIndex(float y) const {
        Rect body = bodyRect();
        if (y < body.y || y > body.bottom()) return -1;
        float contentY = (y - body.y) + scrollY_;
        for (size_t i = 0; i < visible_.size(); ++i) {
            if (contentY >= visible_[i].y && contentY < visible_[i].y + visible_[i].height) {
                return (int)i;
            }
        }
        return -1;
    }

    Rect disclosureRectForRow(const VisibleRow& vr, float colX, float rowY) const {
        float indent = (float)vr.depth * config.indentationPerLevel;
        return {colX + 6.0f + indent, rowY, config.disclosureWidth, vr.height};
    }

    void emitSelectionChange() {
        auto cb = onSelectionChange;
        if (cb) cb(selectedRowIds());
    }

    void selectSingle(int idx) {
        if (idx < 0 || idx >= (int)visible_.size() || !visible_[(size_t)idx].selectable) return;
        const std::string& id = visible_[(size_t)idx].id;
        selectedIds_.clear();
        selectedIds_.insert(id);
        anchorId_ = id;
        focusId_ = id;
        scrollRowIntoView(id);
        emitSelectionChange();
    }

    void selectRangeTo(int idx) {
        if (idx < 0 || idx >= (int)visible_.size()) return;
        int anchorIdx = findVisibleIndex(anchorId_);
        if (anchorIdx < 0) anchorIdx = idx;
        int lo = std::min(anchorIdx, idx);
        int hi = std::max(anchorIdx, idx);
        selectedIds_.clear();
        for (int i = lo; i <= hi; ++i) {
            if (visible_[(size_t)i].selectable) selectedIds_.insert(visible_[(size_t)i].id);
        }
        focusId_ = visible_[(size_t)idx].id;
        scrollRowIntoView(focusId_);
        emitSelectionChange();
    }

    int nextSelectableRow(int start, int dir) const {
        int i = start + dir;
        while (i >= 0 && i < (int)visible_.size()) {
            if (visible_[(size_t)i].selectable) return i;
            i += dir;
        }
        return -1;
    }

public:
    void setColumns(std::vector<TableColumn> cols) {
        columns_ = std::move(cols);
        if (outlineColumnIndex >= columns_.size() && !columns_.empty()) outlineColumnIndex = 0;
    }
    const std::vector<TableColumn>& columns() const { return columns_; }

    void setRoots(std::vector<OutlineNode> roots) {
        roots_ = std::move(roots);
        collectInitialExpanded(roots_);
        rebuildVisible();
    }
    const std::vector<OutlineNode>& roots() const { return roots_; }
    const std::vector<VisibleRow>& visibleRows() const { return visible_; }

    void expand(const std::string& id) {
        if (expandedIds_.insert(id).second) {
            rebuildVisible();
            auto cb = onExpansionChange;
            if (cb) cb(id, true);
        }
    }
    void collapse(const std::string& id) {
        if (expandedIds_.erase(id) > 0) {
            rebuildVisible();
            auto cb = onExpansionChange;
            if (cb) cb(id, false);
        }
    }
    void toggleExpanded(const std::string& id) {
        if (isExpanded(id)) collapse(id);
        else expand(id);
    }
    bool isExpanded(const std::string& id) const { return expandedIds_.count(id) > 0; }
    void expandAll() {
        auto recurse = [&](auto& self, const std::vector<OutlineNode>& nodes) -> void {
            for (const auto& n : nodes) {
                if (!n.children.empty()) {
                    expandedIds_.insert(n.id);
                    self(self, n.children);
                }
            }
        };
        recurse(recurse, roots_);
        rebuildVisible();
    }
    void collapseAll() {
        expandedIds_.clear();
        rebuildVisible();
    }

    std::vector<std::string> selectedRowIds() const {
        std::vector<std::string> out;
        for (const auto& vr : visible_) {
            if (selectedIds_.count(vr.id)) out.push_back(vr.id);
        }
        return out;
    }
    bool isSelected(const std::string& id) const { return selectedIds_.count(id) > 0; }
    void setSelectedRowIds(const std::vector<std::string>& ids) {
        selectedIds_.clear();
        for (const auto& id : ids) {
            int idx = findVisibleIndex(id);
            if (idx >= 0 && visible_[(size_t)idx].selectable) {
                selectedIds_.insert(id);
                if (!config.allowsMultipleSelection) break;
            }
        }
        if (!ids.empty()) { anchorId_ = ids.front(); focusId_ = ids.back(); }
        emitSelectionChange();
    }
    void clearSelection() {
        if (selectedIds_.empty()) return;
        selectedIds_.clear();
        emitSelectionChange();
    }
    void selectAll() {
        if (!config.allowsMultipleSelection) return;
        selectedIds_.clear();
        for (const auto& vr : visible_) {
            if (vr.selectable) selectedIds_.insert(vr.id);
        }
        emitSelectionChange();
    }

    float scrollOffsetY() const { return scrollY_; }
    void setScrollOffsetY(float y) { scrollY_ = y; clampScroll(); }
    void scrollRowIntoView(const std::string& id) {
        int idx = findVisibleIndex(id);
        if (idx < 0) return;
        Rect body = bodyRect();
        if (body.h <= 0.0f) return;
        const auto& vr = visible_[(size_t)idx];
        if (vr.y < scrollY_) scrollY_ = vr.y;
        else if (vr.y + vr.height > scrollY_ + body.h) scrollY_ = vr.y + vr.height - body.h;
        clampScroll();
    }

    bool focused() const { return focused_; }
    void setFocused(bool on) { focused_ = enabled_ && on; }
    bool enabled() const { return enabled_; }
    void setEnabled(bool on) { enabled_ = on; if (!on) focused_ = false; }

    bool input(const InputEvent& ev) {
        if (!enabled_) return false;
        if (ev.type == InputEvent::FocusLost || ev.type == InputEvent::Cancel) {
            focused_ = false;
            resizingCol_ = -1;
            draggingCol_ = -1;
            hoverReorderTarget_ = -1;
            return false;
        }
        if (ev.type == InputEvent::PointerLeave) {
            hoveredId_.clear();
            return false;
        }

        Rect hdr = headerRect();
        Rect body = bodyRect();
        auto colWidths = resolvedColumnWidths();

        if (ev.type == InputEvent::Scroll && frame.contains({ev.x, ev.y})) {
            float prev = scrollY_;
            scrollY_ -= ev.dy;
            clampScroll();
            return std::fabs(scrollY_ - prev) > 0.01f;
        }

        if (ev.type == InputEvent::MouseMove) {
            if (resizingCol_ >= 0 && resizingCol_ < (int)columns_.size()) {
                auto& col = columns_[(size_t)resizingCol_];
                float nw = std::max(col.minWidth, resizeStartWidth_ + (ev.x - resizeStartX_));
                if (col.maxWidth > 0.0f) nw = std::min(nw, col.maxWidth);
                col.width = nw;
                col.autoResize = false;
                auto cb = onColumnResize;
                if (cb) cb((size_t)resizingCol_, nw);
                return true;
            }
            if (draggingCol_ >= 0 && config.allowsColumnReordering) {
                float cx = frame.x;
                int target = (int)columns_.size() - 1;
                for (size_t i = 0; i < colWidths.size(); ++i) {
                    if (ev.x < cx + colWidths[i] * 0.5f) { target = (int)i; break; }
                    cx += colWidths[i];
                }
                hoverReorderTarget_ = target;
                return true;
            }
            int idx = hitRowIndex(ev.y);
            hoveredId_ = (idx >= 0 && body.contains({ev.x, ev.y})) ? visible_[(size_t)idx].id : "";
            return false;
        }

        if (ev.type == InputEvent::MouseUp) {
            if (resizingCol_ >= 0) {
                resizingCol_ = -1;
                return true;
            }
            if (draggingCol_ >= 0) {
                if (hoverReorderTarget_ >= 0 && hoverReorderTarget_ != draggingCol_ &&
                    draggingCol_ < (int)columns_.size() && hoverReorderTarget_ < (int)columns_.size()) {
                    size_t from = (size_t)draggingCol_;
                    size_t to = (size_t)hoverReorderTarget_;
                    TableColumn moved = std::move(columns_[from]);
                    columns_.erase(columns_.begin() + (ptrdiff_t)from);
                    columns_.insert(columns_.begin() + (ptrdiff_t)to, std::move(moved));
                    auto cb = onColumnReorder;
                    if (cb) cb(from, to);
                }
                draggingCol_ = -1;
                hoverReorderTarget_ = -1;
                return true;
            }
            return false;
        }

        if (ev.type == InputEvent::ContextMenu && body.contains({ev.x, ev.y})) {
            focused_ = true;
            int idx = hitRowIndex(ev.y);
            std::string targetId;
            if (idx >= 0) {
                targetId = visible_[(size_t)idx].id;
                if (visible_[(size_t)idx].selectable && !selectedIds_.count(targetId)) {
                    selectSingle(idx);
                }
            }
            auto cb = onContextMenu;
            if (cb) cb(targetId, {ev.x, ev.y});
            return true;
        }

        if (ev.type == InputEvent::MouseDown) {
            if (!frame.contains({ev.x, ev.y})) {
                focused_ = false;
                return false;
            }
            focused_ = true;

            // Header divider resize or column reorder drag
            if (hdr.h > 0.0f && hdr.contains({ev.x, ev.y})) {
                float cx = frame.x;
                for (size_t i = 0; i < colWidths.size(); ++i) {
                    float edge = cx + colWidths[i];
                    if (config.allowsColumnResizing && columns_[i].resizable && std::fabs(ev.x - edge) <= 5.0f) {
                        resizingCol_ = (int)i;
                        resizeStartX_ = ev.x;
                        resizeStartWidth_ = colWidths[i];
                        return true;
                    }
                    if (config.allowsColumnReordering && ev.x >= cx && ev.x < edge) {
                        draggingCol_ = (int)i;
                        dragStartX_ = ev.x;
                        hoverReorderTarget_ = (int)i;
                        return true;
                    }
                    cx = edge;
                }
                return true;
            }

            // Body row hit
            int idx = hitRowIndex(ev.y);
            if (idx < 0) {
                if (config.allowsEmptySelection) clearSelection();
                return true;
            }
            const auto& vr = visible_[(size_t)idx];
            if (vr.expandable) {
                float outlineColX = frame.x;
                for (size_t i = 0; i < outlineColumnIndex && i < colWidths.size(); ++i) outlineColX += colWidths[i];
                float rowScreenY = body.y + vr.y - scrollY_;
                Rect disc = disclosureRectForRow(vr, outlineColX, rowScreenY);
                if (disc.contains({ev.x, ev.y})) {
                    toggleExpanded(vr.id);
                    return true;
                }
            }
            if (!vr.selectable) {
                if (vr.expandable) toggleExpanded(vr.id);
                return true;
            }
            bool toggleMod = ev.cmd || ev.ctrl;
            if (ev.shift && config.allowsMultipleSelection) {
                selectRangeTo(idx);
            } else if (toggleMod && config.allowsMultipleSelection) {
                if (selectedIds_.count(vr.id)) {
                    if (selectedIds_.size() > 1 || config.allowsEmptySelection) selectedIds_.erase(vr.id);
                } else {
                    selectedIds_.insert(vr.id);
                    anchorId_ = vr.id;
                }
                focusId_ = vr.id;
                emitSelectionChange();
            } else {
                selectSingle(idx);
            }
            if (ev.clickCount >= 2) {
                auto cb = onActivate;
                if (cb) cb(selectedRowIds());
            }
            return true;
        }

        if (ev.type == InputEvent::KeyDown && focused_) {
            if ((ev.cmd || ev.ctrl) && (ev.ch == 'a' || ev.ch == 'A') && config.allowsMultipleSelection) {
                selectAll();
                return true;
            }
            if (ev.keyCode == KeyCode::Return || ev.keyCode == KeyCode::KeypadEnter) {
                auto sel = selectedRowIds();
                if (!sel.empty() && onActivate) {
                    auto cb = onActivate;
                    cb(sel);
                    return true;
                }
            }
            if (ev.keyCode == KeyCode::Backspace || ev.keyCode == KeyCode::ForwardDelete) {
                auto sel = selectedRowIds();
                if (!sel.empty() && onDelete) {
                    auto cb = onDelete;
                    cb(sel);
                    return true;
                }
            }
            if (visible_.empty()) return false;
            int curIdx = findVisibleIndex(focusId_);
            if (curIdx < 0 && !selectedIds_.empty()) {
                for (size_t i = 0; i < visible_.size(); ++i) {
                    if (selectedIds_.count(visible_[i].id)) { curIdx = (int)i; break; }
                }
            }
            if (ev.keyCode == KeyCode::DownArrow) {
                int next = nextSelectableRow(curIdx, 1);
                if (next >= 0) {
                    if (ev.shift && config.allowsMultipleSelection) selectRangeTo(next);
                    else selectSingle(next);
                }
                return true;
            }
            if (ev.keyCode == KeyCode::UpArrow) {
                int start = (curIdx < 0) ? (int)visible_.size() : curIdx;
                int prev = nextSelectableRow(start, -1);
                if (prev >= 0) {
                    if (ev.shift && config.allowsMultipleSelection) selectRangeTo(prev);
                    else selectSingle(prev);
                }
                return true;
            }
            if (ev.keyCode == KeyCode::Home) {
                int first = nextSelectableRow(-1, 1);
                if (first >= 0) selectSingle(first);
                return true;
            }
            if (ev.keyCode == KeyCode::End) {
                int last = nextSelectableRow((int)visible_.size(), -1);
                if (last >= 0) selectSingle(last);
                return true;
            }
            if (ev.keyCode == KeyCode::RightArrow && curIdx >= 0) {
                const auto& vr = visible_[(size_t)curIdx];
                if (vr.expandable && !vr.expanded) {
                    expand(vr.id);
                    return true;
                }
                if (vr.expandable && vr.expanded && curIdx + 1 < (int)visible_.size()) {
                    selectSingle(curIdx + 1);
                    return true;
                }
            }
            if (ev.keyCode == KeyCode::LeftArrow && curIdx >= 0) {
                const auto& vr = visible_[(size_t)curIdx];
                if (vr.expandable && vr.expanded) {
                    collapse(vr.id);
                    return true;
                }
                if (!vr.parentId.empty()) {
                    int pIdx = findVisibleIndex(vr.parentId);
                    if (pIdx >= 0) selectSingle(pIdx);
                    return true;
                }
            }
        }
        return false;
    }

    void draw(const ElementContext& ctx, DrawList& dl, Renderer& r, Rect bounds = {},
              std::optional<bool> overlayOverride = std::nullopt) {
        if (bounds.w > 0 && bounds.h > 0) frame = bounds;
        if (frame.w <= 0 || frame.h <= 0) return;
        clampScroll();

        bool useOverlay = overlayOverride.value_or(overlay);
        auto& rects = useOverlay ? dl.uiOverlayRects : dl.uiMainRects;
        int tier = useOverlay ? 2 : 1;

        Vec4 bg = config.backgroundColor.value_or(
            ctx.darkMode ? Vec4{0.11f, 0.11f, 0.13f, 0.72f} : Vec4{1.f, 1.f, 1.f, 0.75f});
        Vec4 divCol = config.dividerColor.value_or(
            ctx.darkMode ? Vec4{1.f, 1.f, 1.f, 0.10f} : Vec4{0.f, 0.f, 0.f, 0.08f});
        rects.push_back(makeRectCmd(ctx, frame, config.cornerRadius, bg, divCol, 1.0f));

        auto colWidths = resolvedColumnWidths();
        Rect hdr = headerRect();
        Rect body = bodyRect();

        // Draw optional column headers
        if (hdr.h > 0.0f && !columns_.empty()) {
            Vec4 hdrBg = config.headerBackgroundColor.value_or(
                ctx.darkMode ? Vec4{1.f, 1.f, 1.f, 0.06f} : Vec4{0.f, 0.f, 0.f, 0.035f});
            Vec4 hdrTxt = config.headerTextColor.value_or(
                ctx.darkMode ? Vec4{1.f, 1.f, 1.f, 0.65f} : Vec4{0.15f, 0.15f, 0.18f, 0.70f});
            rects.push_back(makeRectCmd(ctx, hdr, 0.0f, hdrBg));
            rects.push_back(makeRectCmd(ctx, {hdr.x, hdr.bottom() - 1.0f, hdr.w, 1.0f}, 0.0f, divCol));
            float cx = frame.x;
            float ty = hdr.center().y;
            for (size_t i = 0; i < columns_.size(); ++i) {
                float cw = colWidths[i];
                Vec4 clip{cx, hdr.y, std::max(0.0f, std::min(cw, frame.right() - cx)), hdr.h};
                if (clip.z > 2.0f) {
                    putTextCmd(ctx, dl, columns_[i].title, cx + 10.0f, ty,
                               config.headerFontSize, FontWeight::Semibold, hdrTxt, 0, tier, clip);
                }
                if (i + 1 < columns_.size()) {
                    rects.push_back(makeRectCmd(ctx, {cx + cw - 1.0f, hdr.y + 4.0f, 1.0f, hdr.h - 8.0f}, 0.0f, divCol));
                }
                cx += cw;
            }
        }

        // Draw clipped visible rows
        if (body.h > 0.0f) {
            detail::PaintRange scope(dl);
            Vec4 altCol = config.alternatingRowColor.value_or(
                ctx.darkMode ? Vec4{1.f, 1.f, 1.f, 0.03f} : Vec4{0.f, 0.f, 0.f, 0.025f});
            Vec4 selCol = config.selectionColor.value_or(Vec4{0.0f, 0.48f, 1.0f, focused_ ? 0.85f : 0.45f});
            Vec4 hovCol = config.hoverColor.value_or(
                ctx.darkMode ? Vec4{1.f, 1.f, 1.f, 0.05f} : Vec4{0.f, 0.f, 0.f, 0.035f});
            Vec4 txtCol = config.textColor.value_or(
                ctx.darkMode ? Vec4{1.f, 1.f, 1.f, 0.90f} : Vec4{0.10f, 0.10f, 0.12f, 0.90f});
            Vec4 selTxt = config.selectedTextColor.value_or(Vec4{1.f, 1.f, 1.f, 1.f});

            for (size_t idx = 0; idx < visible_.size(); ++idx) {
                const auto& vr = visible_[idx];
                float rowY = body.y + vr.y - scrollY_;
                if (rowY + vr.height < body.y) continue;
                if (rowY > body.bottom()) break;

                Rect rowRect{body.x, rowY, body.w, vr.height};
                bool hasVScroll = config.showsScrollIndicator && totalContentHeight_ > body.h && body.h > 24.0f;
                Rect highlightRect{rowRect.x + 4.0f, rowRect.y + 1.0f,
                                   std::max(0.0f, rowRect.w - (hasVScroll ? 14.0f : 8.0f)),
                                   std::max(0.0f, rowRect.h - 2.0f)};
                bool sel = selectedIds_.count(vr.id) > 0;
                bool hov = hoveredId_ == vr.id;

                if (customRowBackground) {
                    customRowBackground(vr.id, rowRect, sel, hov, ctx, dl);
                } else if (sel) {
                    rects.push_back(makeRectCmd(ctx, highlightRect, 6.0f, selCol));
                } else {
                    if (config.alternatingRowBackgrounds && (idx % 2 == 1))
                        rects.push_back(makeRectCmd(ctx, rowRect, 0.0f, altCol));
                    if (hov && hovCol.w > 0.001f)
                        rects.push_back(makeRectCmd(ctx, highlightRect, 6.0f, hovCol));
                }

                float cx = body.x;
                size_t colCount = columns_.empty() ? 1 : columns_.size();
                for (size_t c = 0; c < colCount; ++c) {
                    float cw = columns_.empty() ? body.w : colWidths[c];
                    Rect cellRect{cx, rowY, cw, vr.height};
                    std::string emptyStr;
                    const std::string& cellText = c < vr.cells.size() ? vr.cells[c] : emptyStr;
                    const std::string& colId = c < columns_.size() ? columns_[c].id : emptyStr;

                    float contentOffsetX = 10.0f;
                    if (c == outlineColumnIndex) {
                        float indent = (float)vr.depth * config.indentationPerLevel;
                        contentOffsetX = 10.0f + indent;
                        if (vr.expandable) {
                            Rect disc = disclosureRectForRow(vr, cx, rowY);
                            std::string chevron = vr.expanded ? "▾" : "▸";
                            putTextCmd(ctx, dl, chevron, disc.x + 3.0f, rowRect.center().y,
                                       12.0f, FontWeight::Medium, sel ? selTxt : txtCol, 0, tier,
                                       {body.x, body.y, body.w, body.h});
                            contentOffsetX += config.disclosureWidth;
                        } else if (vr.depth > 0) {
                            contentOffsetX += config.disclosureWidth * 0.5f;
                        }
                    }

                    if (customCellRenderer) {
                        Rect innerCell{cx + contentOffsetX, rowY, std::max(0.0f, cw - contentOffsetX - config.intercellSpacingX), vr.height};
                        TableCellDrawContext cellCtx{vr.id, idx, c, colId, vr.depth, vr.expandable, vr.expanded,
                                                     sel, hov, vr.isGroup, innerCell, rowRect, cellText};
                        customCellRenderer(cellCtx, ctx, dl, r);
                    } else if (!cellText.empty()) {
                        Vec4 clip{cx + contentOffsetX, rowY, std::max(0.0f, cw - contentOffsetX - config.intercellSpacingX), vr.height};
                        putTextCmd(ctx, dl, cellText, cx + contentOffsetX, rowRect.center().y, config.fontSize,
                                   vr.isGroup ? FontWeight::Semibold : FontWeight::Regular,
                                   sel ? selTxt : txtCol, 0, tier, clip);
                    }
                    cx += cw;
                }
            }

            // Vertical scroll indicator when content overflows
            if (config.showsScrollIndicator && totalContentHeight_ > body.h && body.h > 24.0f) {
                float trackH = body.h - 8.0f;
                float thumbH = clampf(trackH * (body.h / totalContentHeight_), 22.0f, trackH);
                float ratio = maxScrollY() > 0.0f ? (scrollY_ / maxScrollY()) : 0.0f;
                float thumbY = body.y + 4.0f + (trackH - thumbH) * ratio;
                Vec4 thumbCol = ctx.darkMode ? Vec4{1.f, 1.f, 1.f, 0.35f} : Vec4{0.f, 0.f, 0.f, 0.28f};
                rects.push_back(makeRectCmd(ctx, {body.right() - 8.0f, thumbY, 4.0f, thumbH}, 2.0f, thumbCol));
            }
            scope.apply(dl, 1, body);
        }
    }
};

// Convenience flat multi-column or single-column table built on OutlineView.
class TableView : public OutlineView {
public:
    void setRows(const std::vector<TableRow>& rows) {
        std::vector<OutlineNode> nodes;
        nodes.reserve(rows.size());
        for (const auto& r : rows) {
            OutlineNode n;
            n.id = r.id;
            n.cells = r.cells;
            n.height = r.height;
            n.selectable = r.selectable;
            nodes.push_back(std::move(n));
        }
        setRoots(std::move(nodes));
    }
};

} // namespace lg
