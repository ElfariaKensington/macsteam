// Included by elements.hpp
#pragma once
namespace lg {
namespace detail {

// Share capture, rollback and keyboard dispatch across the three value controls.
// A host assignment is silent. Only edits send changes, including a rollback on cancel.
template<class D, class T, class Config> class ValueControl {
    D& control() { return static_cast<D&>(*this); }
    const D& control() const { return static_cast<const D&>(*this); }
    T current_{}, original_{};
    Animated<float> position_{0};
    Spring1D lift_;
    LiquidGelWobble gel_;

  protected:
    enum class Edit { Assign, Key, Begin, Drag, End, Cancel };
    void settle(Edit, T, bool&, bool&) {}
    bool acceptsAlt() const { return false; }
    float axis(const InputEvent& e) const { return e.x; }
    bool commits() const { return true; }

  private:
    void update(T next, Edit edit) {
        auto old = value();
        current_ = control().normalize(next);
        auto target = float(current_);
        bool animate = edit == Edit::Assign || edit == Edit::Key || edit == Edit::End;
        if (animated && animate && current_ != old)
            position_.animateTo(target, transition.value_or(Playback{
                config.spring.response, Animation::spring(1, config.spring.damping)}));
        else if (!animate || !animated)
            position_.snap(target);
        if (edit == Edit::Assign) return;
        // Copy everything before dispatch. A callback may remove the control.
        auto result = current_;
        auto editing = onEditingChanged;
        auto changed = onChange;
        auto committed = onCommit;
        bool commit = edit == Edit::Key || (edit == Edit::End && control().commits());
        bool notify = continuous || edit == Edit::Key ? result != old : commit && result != original_;
        control().settle(edit, result, notify, commit);
        if (edit == Edit::Begin && editing) editing(true);
        if (notify && changed) changed(result);
        if (commit && committed) committed(result);
        if ((edit == Edit::End || edit == Edit::Cancel) && editing) editing(false);
    }
    void cancel() {
        state_.hovered = false;
        if (std::exchange(state_.pressed, false)) update(original_, Edit::Cancel);
    }

  protected:
    ControlState state_;
    float pointerX_ = 0, downX_ = 0;
    float position() const {
        return animated && position_.running() ? position_.value() : float(value());
    }
    Rect scaled(Rect r) const {
        float scale = state_.pressed ? config.spring.pressScale : state_.hovered ? config.spring.hoverScale : 1;
        return r.inset(r.w * (1 - scale) / 2, r.h * (1 - scale) / 2);
    }
    Vec4 ink(Vec4 c) const {
        if (!state_.enabled) c.w *= .42f;
        return c;
    }
    void finish(const ElementContext& c, DrawList& out, Rect r) const {
        if (drawLabel) drawLabel(c, out, r, state());
        if (c.showButtonFocusRings && showsFocusRing && state_.focused && c.windowActive)
            drawFocusRing(c, out, r.inset(-2));
    }
    void knob(const ElementContext& c, DrawList& out, Rect track, float x, float w, float h,
              Vec4 color, bool wobble, bool vertical = false) const {
        float t = animated ? clampf(lift_.value, 0, 1) : float(state_.pressed);
        w = lerpf(w, config.lensWidth, t);
        h = lerpf(h, config.lensHeight, t);
        Rect r = scaled(vertical ? Rect{track.center().x - h / 2, x - w / 2, h, w}
                                 : Rect{x - w / 2, track.center().y - h / 2, w, h});
        if (r.w <= 0 || r.h <= 0) return;
        if (drawThumb) return drawThumb(c, out, r, state());
        if (t > .02f) {
            const auto& style = config.lensGlass;
            auto variant = style.variant.value_or(GlassVariant::LensKnob);
            float sx = 1 + (wobble ? clampf(gel_.wobble.value, -.16f, .24f) * t : 0);
            float sy = 1 / std::sqrt(sx);
            if (vertical) std::swap(sx, sy);
            auto cmd = makeGlassCmd(c, r, std::min(r.h, r.w) / 2, variant, {}, {}, state_.hovered, state_.pressed,
                                    c.showButtonFocusRings && state_.focused, 1, sx, sy);
            applyGlassOverride(cmd, style, variant == GlassVariant::LensKnob && c.windowActive);
            cmd.refractionAmount *= t;
            cmd.dispersion *= t;
            cmd.rimHighlightAmount *= t;
            cmd.shadowAlpha *= t;
            out.glassOverlay.push_back(cmd);
        }
        if (t < .96f) {
            color.w *= 1 - t;
            auto& layer = (overlay || t > .02f) ? out.uiOverlayRects : out.uiMainRects;
            layer.push_back(makeRectCmd(c, r, std::min(r.h, r.w) / 2, ink(color), {}, 0,
                                        Vec4::hex(0, .12f * color.w), 3.5f, 1.f));
        }
    }

  public:
    Config config;
    Rect frame{};
    bool overlay = false;
    bool animated = false;
    std::optional<Playback> transition; // Otherwise use the configured spring.
    bool showsFocusRing = true;
    std::function<bool(Rect, Vec2)> hitTest;
    ControlPainter drawTrack, drawThumb, drawLabel;
    // With continuous off, value() previews the drag and onChange waits for release.
    bool continuous = true;
    std::function<void(T)> onChange, onCommit;
    std::function<void(bool)> onEditingChanged;

    T value() const { return control().normalize(current_); }
    void setValue(T v) {
        if (state_.pressed && control().normalize(v) != value()) original_ = control().normalize(v);
        update(v, Edit::Assign);
    }
    ControlState state() const {
        auto s = state_;
        s.selected = control().selected();
        return s;
    }
    void focus() { state_.focused = state_.enabled; }
    void blur() { state_.focused = false; cancel(); }
    void setEnabled(bool enabled) {
        state_.enabled = enabled;
        if (!enabled) blur();
    }
    bool moving() const {
        if (!animated) return false;
        const float liftTarget = state_.pressed ? 1.0f : 0.0f;
        auto sp = [](const Spring1D& s, float target) {
            return std::abs(s.value - target) > 0.002f || std::abs(s.velocity) > 0.02f;
        };
        return position_.running() || sp(lift_, liftTarget) || sp(gel_.wobble, gel_.wobble.target);
    }
    void tick(float seconds) {
        if (seconds <= 0) return;
        if (animated) {
            position_.tick(seconds);
            stepLensBubbleSpring(lift_, state_.pressed, seconds);
            gel_.step(seconds, pointerX_, state_.pressed, state_.pressed);
        } else {
            position_.snap(float(value()));
            lift_.snap(state_.pressed);
        }
    }
    bool input(const InputEvent& e) {
        using E = InputEvent;
        if (!state_.enabled) return false;
        bool held = state_.pressed;
        if (e.type == E::FocusLost || e.type == E::Cancel ||
            (held && e.type == E::KeyDown && e.keyCode == KeyCode::Escape)) {
            if (e.type == E::FocusLost) state_.focused = false;
            cancel();
            return held;
        }
        if (e.type == E::KeyDown) {
            if (held || !state_.focused || e.cmd || e.ctrl || (e.alt && !control().acceptsAlt())) return false;
            auto next = control().key(e);
            if (!next) return false;
            update(*next, Edit::Key);
            return true;
        }
        if (e.type == E::PointerLeave) { state_.hovered = false; return held; }
        if (e.type != E::MouseDown && e.type != E::MouseMove && e.type != E::MouseUp) return false;
        Rect r = control().bounds();
        pointerX_ = control().axis(e);
        state_.hovered = r.w > 0 && r.h > 0 && (hitTest ? hitTest(r, {e.x,e.y}) : r.contains({e.x,e.y}));
        bool begin = e.type == E::MouseDown, end = e.type == E::MouseUp;
        if (begin) {
            if (held) return true;
            if (!state_.hovered || !control().accepts(e.x)) { blur(); return false; }
            original_ = value();
            downX_ = pointerX_;
            focus();
            gel_.reset();
        } else if (!held) return false;
        state_.pressed = !end;
        update(control().pointer(e, original_), begin ? Edit::Begin : end ? Edit::End : Edit::Drag);
        return true;
    }
};

inline int arrowDirection(uint32_t key) {
    if (key == KeyCode::RightArrow || key == KeyCode::UpArrow) return 1;
    if (key == KeyCode::LeftArrow || key == KeyCode::DownArrow) return -1;
    return 0;
}

} // namespace detail

class Slider : public detail::ValueControl<Slider, float, SliderConfig> {
    friend class detail::ValueControl<Slider, float, SliderConfig>;
    float low_ = 0, high_ = 1, step_ = 0, grab_ = 0;
    bool accepts(float) const { return high_ > low_; }
    bool acceptsAlt() const { return altIncrement > 0; }
    bool selected() const { return false; }
    float normalize(float x) const {
        if (snapToTicks && ticks > 0) return closestTickValue(x);
        if (x <= low_) return low_;
        if (x >= high_) return high_;
        if (step_ > 0) x = low_ + std::round((x - low_) / step_) * step_;
        return clampf(x, low_, high_);
    }
    float length() const { return vertical ? frame.h : frame.w; }
    float axis(const InputEvent& e) const { return vertical ? frame.bottom() - e.y : e.x - frame.x; }
    float half() const { return clampf(config.thumbWidth / 2, 0, length() / 2); }
    float center(float v) const {
        float t = high_ > low_ ? clampf((v - low_) / (high_ - low_), 0, 1) : 0;
        return lerpf(half(), length() - half(), t);
    }
    float screen(float offset) const { return vertical ? frame.bottom() - offset : frame.x + offset; }
    Rect trackRect() const {
        Rect r = bounds();
        float h = std::max(0.f, config.trackHeight);
        return vertical ? Rect{r.center().x - h / 2, r.y, h, r.h} : Rect{r.x, r.center().y - h / 2, r.w, h};
    }
    float pointer(const InputEvent& e, float original) {
        if (e.type == InputEvent::MouseDown) {
            grab_ = axis(e) - center(original);
            if (std::abs(grab_) > half()) grab_ = 0;
        }
        float pad = length() > 2 * half() ? half() : 0;
        float t = (axis(e) - grab_ - pad) / std::max(.001f, length() - 2 * pad);
        return lerpf(low_, high_, clampf(t, 0, 1));
    }
    std::optional<float> key(const InputEvent& e) const {
        if (e.keyCode == KeyCode::Home) return low_;
        if (e.keyCode == KeyCode::End) return high_;
        int dir = detail::arrowDirection(e.keyCode);
        if (!dir) return {};
        if (e.alt) return value() + dir * altIncrement;
        if (snapToTicks && ticks > 1) return value() + dir * (high_ - low_) / (ticks - 1);
        if (step_ > 0 && dir < 0 && value() == high_)
            return low_ + (std::ceil((high_ - low_) / step_) - 1) * step_;
        return value() + dir * (step_ > 0 ? step_ : (high_ - low_) / 100);
    }

  public:
    enum class TickPosition { Before, After }; // Above/below, or left/right for vertical tracks.
    TickPosition tickPosition = TickPosition::After;
    int ticks = 0;
    bool vertical = false, snapToTicks = false;
    float altIncrement = 0;
    std::optional<float> neutralValue;
    float minimum() const { return low_; }
    float maximum() const { return high_; }
    float tickValue(int i) const {
        if (ticks <= 0) return low_;
        return lerpf(low_, high_, ticks == 1 ? .5f : clampf(float(i) / (ticks - 1), 0, 1));
    }
    float closestTickValue(float v) const {
        if (ticks <= 0 || high_ <= low_) return clampf(v, low_, high_);
        float t = clampf((v - low_) / (high_ - low_), 0, 1);
        return tickValue(int(std::round(t * (ticks - 1))));
    }
    Rect tickRect(int i) const {
        if (i < 0 || i >= ticks) return {};
        auto track = trackRect();
        float x = screen(center(tickValue(i)));
        bool before = tickPosition == TickPosition::Before;
        if (vertical) return {before ? track.x - 9 : track.right() + 4, x - 1, 5, 2};
        return {x - 1, before ? track.y - 9 : track.bottom() + 4, 2, 5};
    }
    int tickAt(Vec2 point) const {
        for (int i = 0; i < ticks; ++i)
            if (tickRect(i).contains(point)) return i;
        return -1;
    }
    void setRange(float min, float max, float step = 0) {
        float old = value();
        low_ = min;
        high_ = std::max(min, max);
        step_ = std::max(0.f, step);
        setValue(old);
    }
    Rect bounds() const {
        float size = std::max(config.thumbHeight, config.trackHeight);
        if (vertical) return {frame.x, frame.y, frame.w > 0 ? frame.w : size, frame.h};
        return {frame.x, frame.y, frame.w, frame.h > 0 ? frame.h : size};
    }
    void draw(const ElementContext& c, DrawList& out) const {
        auto r = bounds();
        if (r.w <= 0 || r.h <= 0) return;
        auto theme = themeFor(c);
        Rect track = trackRect();
        float x = screen(center(position()));
        if (drawTrack) drawTrack(c, out, track, state());
        else {
            float radius = resolveCornerRadius(config.trackRadius, std::min(track.w, track.h));
            auto bg = config.trackColor.value_or(toolbarInk(c, c.darkMode ? .16f : .12f));
            out.uiMainRects.push_back(makeRectCmd(c, track, radius, ink(bg)));
            float start = screen(neutralValue ? center(*neutralValue) : 0);
            if (neutralValue || position() > low_) {
                float end = !neutralValue && position() >= high_ ? screen(length()) : x;
                float first = std::min(start, end), span = std::abs(end - start);
                Rect fill = vertical ? Rect{track.x, first, track.w, span} : Rect{first, track.y, span, track.h};
                if (span > 0) out.uiMainRects.push_back(makeRectCmd(c, fill, radius,
                    ink(config.fillColor.value_or(theme.accentBlue))));
            }
            for (int i = 0; i < ticks; ++i)
                out.uiMainRects.push_back(makeRectCmd(c, tickRect(i), 1, ink(config.tickColor.value_or(theme.separator))));
        }
        knob(c, out, track, x, config.thumbWidth, config.thumbHeight,
             config.thumbColor.value_or(Vec4::hex(0xffffff)), config.enableGelWobble, vertical);
        finish(c, out, r);
    }
};

class Switch : public detail::ValueControl<Switch, bool, SwitchConfig> {
    friend class detail::ValueControl<Switch, bool, SwitchConfig>;
    bool accepts(float) const { return true; }
    bool commits() const { return state_.hovered; }
    bool selected() const { return value(); }
    bool normalize(bool x) const { return x; }
    bool dragged_ = false;
    bool pointer(const InputEvent& e, bool original) {
        if (e.type == InputEvent::MouseDown) dragged_ = false;
        if (std::abs(e.x - downX_) > 3) dragged_ = true;
        if (e.type == InputEvent::MouseUp && !state_.hovered) return original;
        if (dragged_) return e.x >= bounds().center().x;
        return e.type == InputEvent::MouseUp ? !original : original;
    }
    std::optional<bool> key(const InputEvent& e) const {
        if (e.ch == ' ' || e.keyCode == KeyCode::Return || e.keyCode == KeyCode::KeypadEnter) return !value();
        int dir = detail::arrowDirection(e.keyCode);
        if (dir) return dir > 0;
        return {};
    }

  public:
    Rect bounds() const {
        return {frame.x, frame.y, frame.w > 0 ? frame.w : config.trackWidth,
                frame.h > 0 ? frame.h : config.trackHeight};
    }
    void draw(const ElementContext& c, DrawList& out) const {
        Rect r = bounds();
        if (r.w <= 0 || r.h <= 0) return;
        float t = clampf(position(), 0, 1);
        auto theme = themeFor(c);
        auto color = lerp4(config.offTrackColor.value_or(theme.controlOffIdle),
                           config.onTrackColor.value_or(theme.systemGreen), t);
        auto& rects = overlay ? out.uiOverlayRects : out.uiMainRects;
        if (drawTrack) drawTrack(c, out, r, state());
        else rects.push_back(makeRectCmd(c, r, resolveCornerRadius(config.trackRadius, r.h), ink(color)));
        if (config.showOnOffLabels) {
            if (t > 0.15f) {
                const float barH = std::max(6.f, r.h * 0.38f);
                const float barX = r.x + std::max(7.f, (r.w - config.knobWidth) * 0.45f);
                rects.push_back(makeRectCmd(
                    c, {barX - 0.75f, r.center().y - barH * 0.5f, 1.5f, barH}, 0.75f,
                    Vec4::rgba(1.f, 1.f, 1.f, 0.85f * t)));
            }
            if (t < 0.85f) {
                const float ringD = std::max(6.f, r.h * 0.36f);
                const float ringX = r.right() - std::max(7.f, (r.w - config.knobWidth) * 0.45f);
                rects.push_back(makeRectCmd(
                    c, {ringX - ringD * 0.5f, r.center().y - ringD * 0.5f, ringD, ringD}, ringD * 0.5f,
                    {}, Vec4::rgba(c.darkMode ? 1.f : 0.f, c.darkMode ? 1.f : 0.f, c.darkMode ? 1.f : 0.f,
                                   (c.darkMode ? 0.42f : 0.28f) * (1.f - t)), 1.35f));
            }
        }
        float pad = std::min(r.w / 2, config.knobWidth / 2 + 2);
        knob(c, out, r, lerpf(r.x + pad, r.right() - pad, t), config.knobWidth, config.knobHeight,
             config.knobColor.value_or(Vec4::hex(0xffffff)), true);
        finish(c, out, r);
    }
};

class SegmentedControl : public detail::ValueControl<SegmentedControl, int, SegmentedControlConfig> {
    friend class detail::ValueControl<SegmentedControl, int, SegmentedControlConfig>;
  public:
    enum class TrackingMode { SelectOne, SelectAny, Momentary };
    enum class Distribution { FillEqually, Fit, Fill, FillProportionally };
    enum class Alignment { Leading, Center, Trailing };
    TrackingMode trackingMode = TrackingMode::SelectOne;
    Distribution distribution = Distribution::FillEqually;
    std::vector<std::string> labels;
    // Return the intrinsic width in points, including padding, for non-equal layouts.
    std::function<float(size_t)> measureSegment;
    std::function<void(const ElementContext&, DrawList&, Rect, ControlState, int)> drawSegment;

  private:
    struct Segment {
        float width = 0;
        bool enabled = true, selected = false;
        int tag = 0;
        Alignment alignment = Alignment::Center;
    };
    std::vector<Segment> options_;
    const Segment& option(size_t i) const {
        static const Segment defaults;
        return i < options_.size() ? options_[i] : defaults;
    }
    Segment& edit(size_t i) {
        options_.resize(labels.size());
        return options_[i];
    }
    int normalize(int x) const { return labels.empty() ? -1 : std::clamp(x, 0, int(labels.size()) - 1); }
    bool selected() const {
        for (size_t i = 0; i < labels.size(); ++i)
            if (isSegmentSelected(i)) return true;
        return false;
    }
    // Fixed widths reserve space first. Compress overfull groups proportionally.
    std::vector<Rect> layout() const {
        Rect r = bounds();
        std::vector<Rect> slots(labels.size());
        float fixed = 0, natural = 0;
        size_t flexible = 0;
        for (size_t i = 0; i < labels.size(); ++i) {
            if (option(i).width > 0) {
                fixed += option(i).width;
                continue;
            }
            ++flexible;
            float w = 1;
            if (distribution != Distribution::FillEqually)
                w = measureSegment ? measureSegment(i) : 16.f + 7.f * labels[i].size();
            natural += slots[i].w = std::max(0.f, w);
        }
        float free = std::max(0.f, r.w - fixed);
        float x = r.x;
        for (size_t i = 0; i < slots.size(); ++i) {
            float w = option(i).width;
            if (w > 0) {
                if (fixed > r.w) w *= std::max(0.f, r.w) / fixed;
            } else if (distribution == Distribution::FillEqually || natural == 0)
                w = free / flexible;
            else if (distribution == Distribution::FillProportionally || natural > free)
                w = slots[i].w * free / natural;
            else
                w = slots[i].w + (distribution == Distribution::Fill ? (free - natural) / flexible : 0);
            slots[i] = {x, r.y, w, r.h};
            x += w;
        }
        return slots;
    }
    static int hit(const std::vector<Rect>& slots, float x) {
        for (size_t i = 0; i < slots.size(); ++i)
            if (slots[i].w > 0 && x >= slots[i].x &&
                (x < slots[i].right() || (i + 1 == slots.size() && x == slots[i].right()))) return int(i);
        return -1;
    }
    int candidate_ = -1;
    bool navigating_ = false;
    bool accepts(float x) const { return isSegmentEnabled(hit(layout(), x)); }
    bool commits() const { return candidate_ >= 0; }
    int pointer(const InputEvent& e, int original) {
        candidate_ = state_.hovered ? hit(layout(), e.x) : -1;
        if (!isSegmentEnabled(candidate_)) candidate_ = -1;
        return candidate_ >= 0 ? candidate_ : original;
    }
    // In SelectAny and Momentary, value() is the keyboard cursor. Only activate
    // on an enabled release or Space/Return. Repeated activations are significant.
    void settle(Edit phase, int i, bool& notify, bool& commit) {
        if (trackingMode == TrackingMode::SelectOne) return;
        if (phase == Edit::Key && navigating_) commit = false;
        notify = commit;
        if (commit && trackingMode == TrackingMode::SelectAny) edit(i).selected = !option(i).selected;
    }
    std::optional<int> key(const InputEvent& e) {
        int dir = detail::arrowDirection(e.keyCode), i = value();
        navigating_ = false;
        if (e.ch == ' ' || e.keyCode == KeyCode::Return || e.keyCode == KeyCode::KeypadEnter) {
            if (isSegmentEnabled(i)) return i;
            return {};
        }
        if (e.keyCode == KeyCode::Home) { dir = 1; i = -1; }
        if (e.keyCode == KeyCode::End) { dir = -1; i = int(labels.size()); }
        if (!dir) return {};
        navigating_ = true;
        for (i += dir; i >= 0 && i < int(labels.size()); i += dir)
            if (isSegmentEnabled(i)) return i;
        return {};
    }
    void paintThumb(const ElementContext& c, DrawList& out, Rect slot, ControlState s) const {
        if (slot.w <= 0) return;
        s.focused &= c.showButtonFocusRings;
        Rect thumb = scaled(slot.inset(std::min({2.f, slot.w / 4, slot.h / 4})));
        if (drawThumb) drawThumb(c, out, thumb, s);
        else if (config.useGlassThumb) {
            GlassEffect effect;
            effect.radius = config.thumbRadius;
            effect.style = config.thumbGlass;
            if (config.activeColor) effect.style.fillColor = ink(*config.activeColor);
            effect.draw(c, out, thumb, s);
        } else {
            out.uiMainRects.push_back(makeRectCmd(c, thumb, resolveCornerRadius(config.thumbRadius, thumb.h),
                                                  ink(config.activeColor.value_or(themeFor(c).accentBlue))));
        }
    }

  public:
    void setSegmentEnabled(size_t i, bool active) {
        if (i >= labels.size()) return;
        edit(i).enabled = active;
        if (!active && state_.pressed && value() == int(i)) input(InputEvent::signal(InputEvent::Cancel));
    }
    bool isSegmentEnabled(size_t i) const { return i < labels.size() && option(i).enabled; }
    void setSegmentSelected(size_t i, bool active) {
        if (i >= labels.size()) return;
        if (trackingMode == TrackingMode::SelectAny) edit(i).selected = active;
        if (trackingMode == TrackingMode::SelectOne && active) setValue(int(i));
    }
    bool isSegmentSelected(size_t i) const {
        if (i >= labels.size()) return false;
        if (trackingMode == TrackingMode::SelectOne) return value() == int(i);
        bool preview = state_.pressed && state_.hovered && candidate_ == int(i);
        return trackingMode == TrackingMode::Momentary ? preview : option(i).selected != preview;
    }
    void setSegmentWidth(size_t i, float width) {
        if (i < labels.size()) edit(i).width = std::max(0.f, width);
    }
    void setSegmentAlignment(size_t i, Alignment a) {
        if (i < labels.size()) edit(i).alignment = a;
    }
    Alignment segmentAlignment(size_t i) const { return option(i).alignment; }
    void setSegmentTag(size_t i, int tag) {
        if (i < labels.size()) edit(i).tag = tag;
    }
    int segmentTag(size_t i) const { return option(i).tag; }
    bool selectSegmentWithTag(int tag) {
        if (trackingMode == TrackingMode::Momentary) return false;
        for (size_t i = 0; i < labels.size(); ++i)
            if (isSegmentEnabled(i) && segmentTag(i) == tag) {
                setSegmentSelected(i, true);
                return true;
            }
        return false;
    }
    Rect segmentRect(size_t i) const { return i < labels.size() ? layout()[i] : Rect{}; }
    Rect bounds() const {
        return {frame.x, frame.y, frame.w, frame.h > 0 ? frame.h : config.height};
    }
    void draw(const ElementContext& c, DrawList& out) const {
        auto r = bounds();
        if (labels.empty() || r.w <= 0 || r.h <= 0) return;
        auto slots = layout();
        auto theme = themeFor(c);
        auto group = state();
        if (drawTrack) drawTrack(c, out, r, group);
        else {
            GlassEffect track;
            track.radius = config.outerRadius;
            track.style = config.trackGlass;
            if (config.trackColor) track.style.fillColor = ink(*config.trackColor);
            track.draw(c, out, r, group);
            for (size_t i = 1; i < labels.size(); ++i) {
                if (isSegmentSelected(i) || isSegmentSelected(i - 1) || slots[i].w <= 0) continue;
                Rect line{slots[i].x - .5f, r.y + r.h / 4, 1, r.h / 2};
                out.uiMainRects.push_back(makeRectCmd(c, line, .5f, ink(config.separatorColor.value_or(theme.separator))));
            }
        }
        if (trackingMode == TrackingMode::SelectOne) {
            float x = clampf(position(), 0, float(labels.size() - 1));
            size_t i = size_t(x);
            auto next = std::min(i + 1, slots.size() - 1);
            paintThumb(c, out, Interpolate<Rect>{}(slots[i], slots[next], x - i), group);
        }
        int hovered = hit(slots, pointerX_);
        for (int i = 0; i < int(labels.size()); ++i) {
            Rect slot = slots[i];
            if (slot.w <= 0) continue;
            auto s = group;
            s.selected = isSegmentSelected(i);
            s.enabled &= isSegmentEnabled(i);
            s.hovered &= hovered == i;
            s.pressed &= s.hovered && s.enabled;
            s.focused &= i == value();
            if (trackingMode != TrackingMode::SelectOne) {
                if (s.selected) paintThumb(c, out, slot, s);
                if (c.showButtonFocusRings && showsFocusRing && s.focused && c.windowActive)
                    drawFocusRing(c, out, slot.inset(1));
            }
            if (drawSegment) drawSegment(c, out, slot, s, i);
            else {
                auto color = s.selected ? config.activeTextColor.value_or(config.useGlassThumb ?
                    theme.textPrimary : Vec4::hex(0xffffff)) : config.textColor.value_or(theme.textPrimary);
                if (!s.enabled) color.w *= .42f;
                auto a = segmentAlignment(i);
                float pad = std::min(8.f, slot.w / 2);
                float x = a == Alignment::Leading ? slot.x + pad :
                          a == Alignment::Trailing ? slot.right() - pad : slot.center().x;
                putTextCmd(c, out, labels[i], x, slot.center().y, 12.5f, FontWeight::Medium,
                           color, int(a), 1, {slot.x, slot.y, slot.w, slot.h});
            }
        }
        if (trackingMode == TrackingMode::SelectOne) finish(c, out, r);
        else if (drawLabel) drawLabel(c, out, r, group);
    }
};
} // namespace lg
