// Included by elements.hpp
#pragma once

namespace lg {

struct TextAreaConfig {
    bool wrap = true, useGlassSurface = false, showFocusRing = true;
    float padX = 10, padY = 8, fontSize = 13, lineHeight = 19;
    float cornerRadius = 8, borderWidth = 1, focusBorderWidth = 2, focusHaloWidth = 0;
    FontWeight fontWeight = FontWeight::Regular;
    GlassStyleOverride glass;
    std::optional<Vec4> fillColor, borderColor, focusBorderColor, focusHaloColor;
    std::optional<Vec4> textColor, placeholderColor, selectionColor, caretColor;
};

// Like TextField, retain the control between frames and pass a renderer when
// mounting it with View::control or View::bound. Offsets are UTF-8 byte indices.
class TextArea {
    struct Stop { size_t byte; float x; };
    struct Row {
        std::vector<Stop> stops;
        size_t first() const { return stops.front().byte; }
        size_t last() const { return stops.back().byte; }
        float width() const { return stops.back().x; }
        float xAt(size_t index) const {
            auto it = std::lower_bound(stops.begin(), stops.end(), index,
                [](Stop stop, size_t i) { return stop.byte < i; });
            return it == stops.end() ? width() : it->x;
        }
        size_t byteAt(float x) const {
            auto it = std::lower_bound(stops.begin(), stops.end(), x,
                [](Stop stop, float value) { return stop.x < value; });
            if (it == stops.end()) return last();
            if (it != stops.begin() && x < (it->x + (it-1)->x) * .5f) --it;
            return it->byte;
        }
    };
    ControlState state_{};
    std::vector<Row> rows_;
    Rect viewport_{};
    float height_ = 19, contentWidth_ = 0;
    std::optional<float> goalX_;
    // A soft break has two visual caret positions at the same byte.
    bool upstream_ = false, reveal_ = false, measured_ = false;
    std::string laidOut_;
    std::vector<size_t> secureBoundaries_;
    bool layoutSecure_ = false;
    float size_ = 13;
    FontWeight weight_ = FontWeight::Regular;
    bool wrap_ = true;
    size_t lastCaret_ = 0;
    bool focusTarget_ = false;
    bool focusWasInitialized_ = false;
    float focusStartedAt_ = 0.f;
    float focusFrom_ = 0.f;
    float focusAnim_ = 0.f;
    float focusContract_ = 1.f;

    static float evalFocusRingEase(float t) {
        t = clampf(t, 0.f, 1.f);
        float u = t;
        for (int i = 0; i < 8; ++i) {
            float inv = 1.f - u;
            float x = 3.f * inv * inv * u * 0.22f + 3.f * inv * u * u * 0.36f + u * u * u;
            float dx = 3.f * inv * inv * 0.22f + 6.f * inv * u * (0.36f - 0.22f) + 3.f * u * u * (1.f - 0.36f);
            if (std::fabs(dx) < 1e-6f) break;
            u = clampf(u - (x - t) / dx, 0.f, 1.f);
        }
        float inv = 1.f - u;
        return 3.f * inv * inv * u * 1.f + 3.f * inv * u * u * 1.f + u * u * u;
    }

    void layout(Renderer* renderer = nullptr) {
        editor.clampOffsets();
        if (!renderer && rows_.empty()) {
            viewport_ = {frame.x + config.padX, frame.y + config.padY,
                         std::max(0.f, frame.w - 2*config.padX), std::max(0.f, frame.h - 2*config.padY)};
            wrap_ = config.wrap;
            weight_ = config.fontWeight;
            size_ = std::max(1.f, config.fontSize);
            height_ = std::max(config.lineHeight, size_);
        }
        const bool secure = editor.isSecureEntry();
        const auto& source = editor.text;
        auto visible = editor.displayText(true);
        std::vector<size_t> boundaries;
        if (secure) {
            boundaries.push_back(0);
            for (size_t p = 0; p < source.size();) {
                p = editor.nextChar(p);
                boundaries.push_back(p);
            }
        }
        if (!rows_.empty() && layoutSecure_ == secure && laidOut_ == visible &&
            boundaries == secureBoundaries_ && (!renderer || measured_)) return;
        layoutSecure_ = secure;
        laidOut_ = std::move(visible);
        secureBoundaries_ = std::move(boundaries);
        measured_ = renderer != nullptr;
        rows_.clear();
        contentWidth_ = 0;
        const float limit = std::max(1.f, viewport_.w - 2);
        // Build approximate stops before the first draw, or between two
        // key events. Never retain a pointer to the host's renderer.
        auto measure = [&](const std::string& s) {
            if (measureText) return measureText(s, size_, weight_);
            if (!renderer) return size_ * .55f;
            return renderer->measureTextWidth(s, size_, weight_);
        };
        size_t p = 0;
        for (;;) {
            Row row{{{p,0}}};
            size_t breakAfter = 0;
            while (p < source.size() && source[p] != '\n') {
                size_t next = editor.nextChar(p);
                float width = row.width() + std::max(0.f, measure(editor.displayRange(p,next)));
                if (wrap_ && width > limit && p != row.first()) {
                    if (breakAfter) {
                        row.stops.resize(breakAfter);
                        p = row.last();
                    }
                    break;
                }
                row.stops.push_back({next,width});
                if (!secure && (source[p] == ' ' || source[p] == '\t')) breakAfter = row.stops.size();
                p = next;
            }
            // Account for kerning and per-glyph rounding without rasterizing
            // every prefix of every line. Very long runs exceed atlas limits.
            if (renderer && row.width() > 0 && row.width() < 1024) {
                float ratio = measure(editor.displayRange(row.first(),p)) / row.width();
                if (ratio > 0) for (auto& stop : row.stops) stop.x *= ratio;
            }
            contentWidth_ = std::max(contentWidth_, row.width());
            rows_.push_back(std::move(row));
            if (p == source.size()) break;
            if (source[p] == '\n') ++p;
        }
    }

    size_t currentRow() const {
        auto it = std::upper_bound(rows_.begin(), rows_.end(), editor.caret,
            [](size_t byte, const Row& row) { return byte < row.first(); });
        size_t i = size_t(it - rows_.begin()) - 1;
        if (upstream_ && i && rows_[i-1].last() == editor.caret) --i;
        return i;
    }
    size_t rowAt(float y) const {
        return size_t(clampf((y - viewport_.y + scrollY) / height_, 0, float(rows_.size()-1)));
    }
    float origin(const Row& row) const {
        float spare = std::max(0.f, viewport_.w - 2 - row.width());
        using Alignment = TextEditState::Alignment;
        return viewport_.x - editor.scrollX + (editor.alignment == Alignment::Center ? spare*.5f :
                                               editor.alignment == Alignment::Right ? spare : 0);
    }
    void clampScroll() {
        scrollY = clampf(scrollY, 0, std::max(0.f, rows_.size()*height_ - viewport_.h));
        editor.scrollX = clampf(editor.scrollX, 0, std::max(0.f, contentWidth_+2 - viewport_.w));
    }
    void move(size_t row, size_t byte, bool extend, float seconds) {
        upstream_ = byte == rows_[row].last();
        editor.caret = byte;
        if (!extend) editor.selAnchor = byte;
        editor.breakUndoCoalescing();
        editor.lastEditTime = seconds;
        reveal_ = true;
    }
    bool key(const InputEvent& e, float seconds) {
        using namespace KeyCode;
        auto code = e.keyCode;
        if (code == UpArrow || code == DownArrow) {
            size_t i = currentRow();
            bool up = code == UpArrow;
            if (!goalX_) goalX_ = origin(rows_[i]) + editor.scrollX + rows_[i].xAt(editor.caret);
            if (e.cmd || (up ? i == 0 : i+1 == rows_.size())) {
                move(up ? 0 : rows_.size()-1, up ? 0 : editor.text.size(), e.shift, seconds);
            } else {
                i = up ? i-1 : i+1;
                move(i, rows_[i].byteAt(*goalX_ - origin(rows_[i]) - editor.scrollX), e.shift, seconds);
            }
            return true;
        }
        goalX_.reset();
        size_t i = currentRow();
        if (code == Home || code == End || (e.cmd && (code == LeftArrow || code == RightArrow))) {
            bool start = code == Home || code == LeftArrow;
            if (e.ctrl) i = start ? 0 : rows_.size()-1;
            move(i, start ? rows_[i].first() : rows_[i].last(), e.shift, seconds);
            return true;
        }
        upstream_ = false;
        if (code == Return || code == KeypadEnter) {
            editor.replaceRange(editor.selMin(), editor.selMax(), "\n", seconds);
            return true;
        }
        if (e.cmd && !editor.hasSelection() && (code == Backspace || code == ForwardDelete)) {
            if (code == Backspace) editor.replaceRange(rows_[i].first(), editor.caret, {}, seconds);
            else editor.replaceRange(editor.caret, rows_[i].last(), {}, seconds);
            return true;
        }
        auto action = editor.handleKey(e, seconds);
        if (action == TextEditAction::Cancelled) {
            blur();
            if (auto callback = onCancel) callback();
        }
        return action != TextEditAction::None;
    }
    void release() {
        state_.pressed = false;
        editor.handleMouseUp();
    }

  public:
    TextAreaConfig config{};
    TextEditState editor;
    Rect frame{};
    std::string placeholder;
    float scrollY = 0;
    bool overlay = false;
    ControlPainter drawOverlay;
    std::function<void(TextAreaConfig&, ControlState)> resolveStyle;
    std::function<void(std::string)> onChange, onBeginEditing, onEndEditing;
    std::function<bool(const std::string&)> shouldBeginEditing, shouldEndEditing;
    std::function<void(size_t, size_t)> onSelectionChange;
    std::function<void()> onCancel;
    // Optional host metrics, in points. The default uses the renderer.
    std::function<float(const std::string&, float, FontWeight)> measureText;

    TextArea() { editor.allowsNewlines = true; }
    ControlState state() const { return state_; }
    bool isSecureEntry() const { return editor.isSecureEntry(); }
    const std::string& value() const { return editor.text; }
    void setValue(const std::string& text) {
        if (text == editor.text) return;
        if (text.find('\r') != std::string::npos) {
            std::string normalized;
            normalized.reserve(text.size());
            for (size_t i = 0; i < text.size(); ++i) {
                if (text[i] != '\r') normalized.push_back(text[i]);
                else {
                    normalized.push_back('\n');
                    if (i+1 < text.size() && text[i+1] == '\n') ++i;
                }
            }
            if (normalized == editor.text) return;
            editor.setText(normalized);
        } else editor.setText(text);
        editor.clearHistory();
        goalX_.reset();
        upstream_ = false;
        scrollY = 0;
        reveal_ = state_.focused;
    }
    void focus() {
        if (state_.focused || !state_.enabled || !editor.isSelectable || frame.w <= 0 || frame.h <= 0) return;
        if (shouldBeginEditing && !shouldBeginEditing(editor.text)) return;
        state_.focused = reveal_ = true;
        if (auto callback = onBeginEditing) callback(editor.text);
    }
    void blur() {
        bool focused = state_.focused;
        release();
        state_.hovered = state_.focused = false;
        editor.breakUndoCoalescing();
        goalX_.reset();
        if (focused) if (auto callback = onEndEditing) callback(editor.text);
    }
    bool endEditing() {
        if (state_.focused && shouldEndEditing && !shouldEndEditing(editor.text)) return false;
        blur();
        return true;
    }
    void setEnabled(bool enabled) {
        state_.enabled = enabled;
        if (!enabled) blur();
    }

    // Geometry is in window points and reflects the last layout.
    size_t lineCount() const { return rows_.size(); }
    Rect caretRect() const {
        if (rows_.empty()) return {};
        size_t i = currentRow();
        return {origin(rows_[i]) + rows_[i].xAt(editor.caret), viewport_.y + i*height_ - scrollY, 2, height_};
    }
    size_t hitTest(Vec2 point) const {
        if (rows_.empty()) return 0;
        const auto& row = rows_[rowAt(point.y)];
        return row.byteAt(point.x - origin(row));
    }

    bool input(const InputEvent& e, float seconds = 0) {
        using E = InputEvent;
        if (e.type == E::FocusLost || !state_.enabled || frame.w <= 0 || frame.h <= 0) {
            blur();
            return false;
        }
        if (e.type == E::Cancel) { release(); return false; }
        if (state_.pressed && (e.type == E::MouseMove || e.type == E::PointerLeave))
            editor.pressShine.update(frame, {e.x,e.y});
        if (e.type == E::PointerLeave) { state_.hovered = false; return state_.pressed; }
        bool inside = frame.contains({e.x,e.y});
        if (!editor.isSelectable && state_.focused) blur();
        if (e.type == E::Scroll && inside) {
            float x = editor.scrollX, y = scrollY;
            editor.scrollX -= e.dx;
            scrollY -= e.dy;
            clampScroll();
            reveal_ = false;
            return x != editor.scrollX || y != scrollY;
        }
        if (!editor.isSelectable) return false;
        if (e.type == E::MouseUp) {
            bool pressed = state_.pressed;
            release();
            return pressed;
        }
        if (e.type == E::MouseDown) {
            release();
            if (!inside) return !endEditing();
            focus();
            if (!state_.focused) return false;
            editor.pressShine.update(frame, {e.x,e.y});
            state_.hovered = state_.pressed = true;
        } else if (e.type == E::MouseMove) {
            state_.hovered = inside;
            if (!editor.mouseSelecting) return state_.pressed;
        } else if (e.type != E::KeyDown || !state_.focused) return false;

        layout();
        const auto previous = editor.isSecureEntry() ? editor.text : std::string{};
        auto anchor = editor.selAnchor, caret = editor.caret;
        if (e.type == E::KeyDown) {
            if (!key(e, seconds)) return false;
            reveal_ = true;
        } else {
            goalX_.reset();
            size_t p = hitTest({e.x,e.y});
            move(rowAt(e.y), p, e.type == E::MouseMove || e.shift, seconds);
            if (e.type == E::MouseDown) {
                if (e.clickCount >= 3) editor.selectAll(seconds);
                else if (e.clickCount == 2) editor.selectWordAt(p);
                else editor.mouseSelecting = true;
            }
        }
        bool changed = (editor.isSecureEntry() ? previous : laidOut_) != editor.text;
        if (anchor != editor.selAnchor || caret != editor.caret)
            if (auto callback = onSelectionChange) callback(editor.selMin(), editor.selMax()-editor.selMin());
        if (changed) if (auto callback = onChange) callback(editor.text);
        return true;
    }

    void draw(const ElementContext& ctx, DrawList& out, Renderer& renderer) {
        if (!editor.isSelectable && state_.focused) blur();
        if (frame.w <= 0 || frame.h <= 0) { blur(); return; }
        auto cfg = config;
        auto tc = themeFor(ctx);
        if (!state_.enabled) cfg.textColor = cfg.placeholderColor = tc.textDisabled;
        if (resolveStyle) resolveStyle(cfg, state_);
        bool focused = state_.focused && ctx.windowActive;
        const float cr = resolveCornerRadius(cfg.cornerRadius, frame.h);
        if (cfg.useGlassSurface) {
            GlassEffect surface;
            surface.style = cfg.glass;
            if (!surface.style.shadowAlpha) surface.style.shadowAlpha = 0.f;
            if (!surface.style.shadowBlur) surface.style.shadowBlur = 0.f;
            if (!surface.style.shadowOffsetY) surface.style.shadowOffsetY = 0.f;
            surface.radius = cr;
            surface.overlay = overlay;
            surface.draw(ctx, out, frame, state_);
            if (state_.pressed) editor.pressShine.apply((overlay ? out.glassOverlay : out.glassMain).back(), frame);
        }
        auto& rects = overlay ? out.uiOverlayRects : out.uiMainRects;
        const bool ringActive = focused && cfg.showFocusRing;
        if (!focusWasInitialized_) {
            focusWasInitialized_ = true;
            focusTarget_ = ringActive;
            focusAnim_ = ringActive ? 1.f : 0.f;
            focusContract_ = 1.f;
            focusStartedAt_ = ctx.time;
            focusFrom_ = focusAnim_;
        } else if (ringActive != focusTarget_) {
            focusTarget_ = ringActive;
            focusStartedAt_ = ctx.time;
            focusFrom_ = focusAnim_;
        }
        if (focusTarget_) {
            constexpr float appearDuration = 0.18f;
            const float u = clampf((ctx.time - focusStartedAt_) / appearDuration, 0.f, 1.f);
            const float ease = evalFocusRingEase(u);
            focusAnim_ = lerpf(focusFrom_, 1.f, ease);
            focusContract_ = ease;
        } else {
            constexpr float disappearDuration = 0.14f;
            const float u = clampf((ctx.time - focusStartedAt_) / disappearDuration, 0.f, 1.f);
            const float inv = 1.f - u;
            const float ease = 1.f - inv * inv * inv;
            focusAnim_ = lerpf(focusFrom_, 0.f, ease);
            focusContract_ = 1.f;
        }
        if (focusAnim_ > 0.01f && cfg.focusHaloWidth > 0.f) {
            Vec4 halo = cfg.focusHaloColor.value_or(Vec4::rgba(tc.accentBlue.x, tc.accentBlue.y, tc.accentBlue.z, 0.28f));
            halo.w *= focusAnim_;
            const float expandX = (1.f - focusContract_) * 6.0f;
            const float expandY = (1.f - focusContract_) * 5.0f;
            const float hw = cfg.focusHaloWidth + (1.f - focusContract_) * 1.6f;
            const Rect haloRect{frame.x - hw - expandX, frame.y - hw - expandY,
                                frame.w + 2.f * (hw + expandX), frame.h + 2.f * (hw + expandY)};
            const float haloRadius = resolveCornerRadius(cfg.cornerRadius < 0.f ? -1.f : (cr + hw + std::max(expandX, expandY)),
                                                         haloRect.h);
            rects.push_back(makeRectCmd(ctx, haloRect, haloRadius, {}, halo, hw));
        }
        auto idleEdge = cfg.borderColor.value_or(tc.separator);
        auto focusEdge = cfg.focusBorderColor.value_or(tc.focusRing);
        auto edge = lerp4(idleEdge, focusEdge, focusAnim_);
        rects.push_back(makeRectCmd(ctx, frame, cr,
            cfg.fillColor.value_or(cfg.useGlassSurface ? Vec4{} : tc.fieldBg), edge,
            std::max(0.f, lerpf(cfg.borderWidth, cfg.focusBorderWidth, focusAnim_))));

        float px = std::max(0.f, cfg.padX), py = std::max(0.f, cfg.padY);
        float scale = ctx.custom ? clampf(ctx.custom->theme.fontScale,.5f,2.5f) : 1;
        cfg.fontSize = std::max(1.f, cfg.fontSize);
        Rect box{frame.x+px, frame.y+py, std::max(0.f,frame.w-2*px), std::max(0.f,frame.h-2*py)};
        bool reflow = viewport_.w != box.w || size_ != cfg.fontSize*scale || weight_ != cfg.fontWeight || wrap_ != cfg.wrap;
        bool resized = reflow || viewport_.h != box.h || height_ != std::max(cfg.lineHeight*scale, cfg.fontSize*scale);
        if (reflow) rows_.clear();
        viewport_ = box;
        size_ = cfg.fontSize*scale;
        weight_ = cfg.fontWeight;
        wrap_ = cfg.wrap;
        height_ = std::max(cfg.lineHeight*scale, size_);
        layout(&renderer);
        if (focused && (reveal_ || lastCaret_ != editor.caret || resized)) {
            Rect caret = caretRect();
            scrollY += std::min(caret.y-box.y, std::max(0.f, caret.bottom()-box.bottom()));
            editor.scrollX += std::min(caret.x-box.x, std::max(0.f, caret.right()-box.right()));
        }
        lastCaret_ = editor.caret;
        reveal_ = false;
        clampScroll();
        if (box.w > 0 && box.h > 0) {
            Vec4 clip{box.x,box.y,box.w,box.h};
            auto fill = [&](Rect r, Vec4 color) {
                rects.push_back(makeRectCmd(ctx, r, 0, color, {}, 0, {}, 0, 0, clip));
            };
            auto selection = tc.accentBlue;
            selection.w = ctx.darkMode ? .44f : .26f;
            for (size_t i = rowAt(box.y); i <= rowAt(box.bottom()); ++i) {
                const Row& row = rows_[i];
                float x = origin(row), y = box.y + i*height_ - scrollY;
                if (y >= box.bottom()) break;
                if (focused && editor.hasSelection() && editor.selMin() <= row.last() && editor.selMax() > row.first()) {
                    float left = x + row.xAt(editor.selMin());
                    float right = editor.selMax() > row.last() ? box.right() : x + row.xAt(editor.selMax());
                    if (right > left) fill({left,y,right-left,height_}, cfg.selectionColor.value_or(selection));
                }
                if (editor.empty() || row.first() < row.last())
                    putTextCmd(ctx, out, editor.empty() ? placeholder : editor.displayRange(row.first(),row.last()),
                               x, y+height_*.5f, cfg.fontSize, weight_,
                               editor.empty() ? cfg.placeholderColor.value_or(tc.textTertiary) : cfg.textColor.value_or(tc.textPrimary),
                               0, overlay ? 2 : 1, clip);
            }
            if (focused && editor.canEdit() && !editor.hasSelection() &&
                std::fmod(std::max(0.f, ctx.time-editor.lastEditTime),1.f) < .55f)
                fill(caretRect(), cfg.caretColor.value_or(tc.accentBlue));
        }
        if (drawOverlay) drawOverlay(ctx, out, frame, state_);
    }
};

using MultilineTextField = TextArea;

} // namespace lg
