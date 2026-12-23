// Included by elements.hpp
#pragma once
namespace lg {

// Assign to View::layout. A zero column count adapts to the available width.
struct GridLayout {
    size_t columns = 0;
    float minWidth = 144, rowHeight = 100, columnGap = 12, rowGap = 12;
    size_t count(float width) const {
        float gap = std::max(0.f,columnGap);
        return columns ? columns : size_t(std::max(1.f,std::floor((width+gap)/(std::max(1.f,minWidth)+gap))));
    }
    float contentHeight(float width, size_t items) const {
        if (!items) return 0;
        auto rows = (items-1)/count(width)+1;
        return rows*std::max(0.f,rowHeight)+(rows-1)*std::max(0.f,rowGap);
    }
    std::vector<Rect> operator()(const View& view, Rect area, bool rtl) const {
        auto n = count(area.w);
        float gap = std::max(0.f,columnGap);
        float w = std::max(0.f,(area.w-gap*(n-1))/n);
        float h = std::max(0.f,rowHeight);
        std::vector<Rect> frames(view.children.size());
        for (size_t i=0; i<frames.size(); ++i) {
            auto col = rtl ? n-1-i%n : i%n;
            frames[i] = {area.x+col*(w+gap),area.y+(i/n)*(h+std::max(0.f,rowGap)),w,h};
        }
        return frames;
    }
};

// In-window alternative to a native WindowKind::Sheet. Route events here first.
// The host owns the content and can veto dismissal while validation is pending.
class ModalSheet {
    bool visible_ = false;
    bool closing_ = false;
    Rect frame_{};
    float openedAt_ = -1.f;
    float closedAt_ = -1.f;
    float closeStartP_ = 1.f;
    float lastP_ = 0.f;
    float lastTime_ = 0.f;
public:
    Vec2 size{420,280};
    float margin = 16;
    bool dismissOnEscape = true, dismissOnOutsideClick = false;
    bool dimBackdrop = true;
    bool drawGlassBacking = true;
    float verticalAlignment = 0.50f;
    GlassStyleOverride style;
    ControlPainter content;
    std::function<bool(const InputEvent&)> onInput;
    std::function<bool()> shouldDismiss;
    std::function<void()> onDismiss;

    bool isOpen() const { return visible_; }
    bool isRendered() const { return visible_ || closing_; }
    Rect frame() const { return frame_; }
    void open() {
        if (!visible_) {
            openedAt_ = -1.f;
            closing_ = false;
        }
        visible_ = true;
    }
    bool dismiss() {
        if (!visible_ || (shouldDismiss && !shouldDismiss())) return false;
        visible_ = false;
        closing_ = true;
        closeStartP_ = std::max(0.05f, lastP_);
        closedAt_ = lastTime_;
        openedAt_ = -1.f;
        if (auto notify = onDismiss) notify();
        return true;
    }
    bool input(const InputEvent& e) {
        if (!visible_) return false;
        using E = InputEvent;
        const bool lifecycle = e.type == E::FocusLost || e.type == E::FocusGained || e.type == E::Cancel;
        if (onInput && onInput(e)) return !lifecycle;
        if ((e.type == E::KeyDown && e.keyCode == KeyCode::Escape && dismissOnEscape) ||
            ((e.type == E::MouseDown || e.type == E::ContextMenu || e.type == E::MiddleMouseDown) &&
             dismissOnOutsideClick && !frame_.contains({e.x,e.y}))) dismiss();
        return !lifecycle;
    }
    void draw(const ElementContext& ctx, DrawList& out) {
        lastTime_ = ctx.time;
        if (!visible_ && !closing_) return;
        float pad = std::max(0.f,margin);
        float w = clampf(size.x,0,std::max(0.f,ctx.vpW-2*pad));
        float h = clampf(size.y,0,std::max(0.f,ctx.vpH-2*pad));
        if (w<=0 || h<=0) { closing_ = false; return; }
        float p = 1.f;
        if (visible_) {
            if (openedAt_ < 0.f) openedAt_ = ctx.time;
            constexpr float openDuration = 0.22f;
            float u = clampf((ctx.time - openedAt_) / openDuration, 0.f, 1.f);
            float inv = 1.f - u;
            p = 1.f - inv * inv * inv;
            lastP_ = p;
        } else {
            constexpr float closeDuration = 0.20f;
            float u = clampf((ctx.time - closedAt_) / closeDuration, 0.f, 1.f);
            if (u >= 1.f) {
                closing_ = false;
                lastP_ = 0.f;
                frame_ = {};
                return;
            }
            float inv = 1.f - u;
            float ease = 1.f - inv * inv * inv;
            p = closeStartP_ * (1.f - ease);
            lastP_ = p;
        }
        const float targetY = std::max(pad, std::round((ctx.vpH - h) * clampf(verticalAlignment, 0.f, 1.f)));
        const float y = std::round(targetY - 18.f * (1.f - p));
        frame_ = {std::round((ctx.vpW - w) * .5f), y, w, h};
        DrawList::ScopedOverlayGroup sheetScope(out, DrawList::OverlayLayer::Panel);
        if (dimBackdrop) {
            const float scrimAlpha = (ctx.darkMode ? 0.42f : 0.28f) * p;
            out.uiOverlayRects.push_back(makeRectCmd(ctx, {0.f, 0.f, ctx.vpW, ctx.vpH}, 0.f,
                                                     Vec4::rgba(0.f, 0.f, 0.f, scrimAlpha)));
        }
        const size_t glassStart = out.glassOverlay.size();
        const size_t rectStart = out.uiOverlayRects.size();
        const size_t textStart = out.texts.size();
        const size_t imageStart = out.images.size();
        if (drawGlassBacking) {
            drawFloatingPanel(ctx, out, frame_, style);
        } else {
            out.beginOverlayGroup(DrawList::OverlayLayer::Panel);
        }
        if (content) content(ctx,out,frame_,{});
        if (p < 0.999f) {
            for (size_t i = glassStart; i < out.glassOverlay.size(); ++i) {
                auto& g = out.glassOverlay[i];
                g.transparency = clampf(1.f - (1.f - g.transparency) * p, 0.f, 1.f);
                g.shadowAlpha *= p;
            }
            for (size_t i = rectStart; i < out.uiOverlayRects.size(); ++i) {
                auto& r = out.uiOverlayRects[i];
                r.fillColor.w *= p;
                r.borderColor.w *= p;
                r.shadowColor.w *= p;
            }
            for (size_t i = textStart; i < out.texts.size(); ++i) {
                out.texts[i].color.w *= p;
            }
            for (size_t i = imageStart; i < out.images.size(); ++i) {
                out.images[i].style.opacity *= p;
            }
        }
    }
};
} // namespace lg
