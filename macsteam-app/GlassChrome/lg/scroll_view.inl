// Included by elements.hpp after view_elements.inl.
#pragma once

namespace lg {

// Distances are logical points. Paint children relative to the translated
// content rectangle. Feed native wheel phases directly, including zero-delta
// releases. Only pointer panning generates its own inertia.
class ScrollView {
public:
    Rect frame{};
    Vec2 contentSize{};
    bool horizontal = false, vertical = true;
    bool elastic = false, dragContent = false;
    bool alwaysBounceVertical = false;
    bool showsIndicators = true, autoHide = true;
    bool enabled = true;
    float pullThreshold = 48;
    ControlPainter content;
    std::function<void()> onPull;

    ControlState state() const {
        return {.hovered=hovered_, .pressed=drag_!=Drag::Idle, .focused=focused_, .enabled=enabled};
    }
    void focus() { focused_ = enabled; }
    void blur() { focused_ = false; }

    Vec2 maxOffset() const {
        return {horizontal ? std::max(0.f,contentSize.x-frame.w) : 0,
                vertical ? std::max(0.f,contentSize.y-frame.h) : 0};
    }
    Vec2 offset() const {
        auto limit = maxOffset();
        return {clampf(position_.x,0,limit.x),clampf(position_.y,0,limit.y)};
    }
    void scrollTo(Vec2 p) {
        stop();
        position_ = p;
        position_ = offset();
        reveal();
    }
    // offset() stays in bounds. The visual position also includes edge stretch.
    Vec2 visualOffset() const {
        auto limit = maxOffset();
        auto stretch = [](float distance, float viewport) {
            float range = std::max(80.f,viewport*.55f);
            return distance*.55f / (1 + .55f*std::abs(distance)/range);
        };
        auto p = offset();
        if (elastic && limit.x>0) p.x += stretch(excess_.x,frame.w);
        if (elastic && (limit.y>0 || (vertical && (onPull || alwaysBounceVertical)))) p.y += stretch(excess_.y,frame.h);
        return p;
    }
    Rect contentFrame() const {
        Vec2 p = visualOffset();
        return {frame.x-p.x,frame.y-p.y,std::max(frame.w,contentSize.x),std::max(frame.h,contentSize.y)};
    }
    float pullProgress() const {
        if (!onPull || !elastic || !vertical || !(pullThreshold>0)) return 0;
        return clampf(-visualOffset().y/pullThreshold,0,1);
    }

    // A track click pages toward the pointer. Alt-click centers the thumb.
    struct Scrollbar { Rect track, thumb; };
    Scrollbar scrollbar(bool horizontalBar) const {
        auto limit = maxOffset();
        float extent = horizontalBar ? limit.x : limit.y;
        float page = horizontalBar ? frame.w : frame.h;
        float cross = horizontalBar ? frame.h : frame.w;
        bool both = limit.x>0 && limit.y>0;
        float length = page - 4 - (both ? 14 : 0);
        if (!showsIndicators || extent<=0 || length<12 || cross<14) return {};
        float size = clampf(length*page/(page+extent),std::min(26.f,length*.65f),length-2);
        Vec2 p = visualOffset();
        float v = horizontalBar ? p.x : p.y;
        float edge = std::abs(v-clampf(v,0,extent));
        size = std::max(std::min(10.f,size),size-edge*.35f);
        float start = 2 + (length-size)*clampf(v/extent,0,1);
        if (horizontalBar)
            return {{frame.x+2,frame.bottom()-14,length,14},{frame.x+start,frame.bottom()-14,size,14}};
        return {{frame.right()-14,frame.y+2,14,length},{frame.right()-14,frame.y+start,14,size}};
    }

    void draw(const ElementContext& ctx, DrawList& out) {
        sync();
        if (frame.w<=0 || frame.h<=0) return;
        detail::PaintRange scope(out);
        if (content) content(ctx,out,contentFrame(),state());
        for (bool h : {false,true}) {
            auto bar = scrollbar(h);
            if (bar.track.w<=0) continue;
            bool pressed = drag_==Drag::Bar && h==dragHorizontal_;
            bool hot = enabled && (pressed || bar.track.contains(ctx.mouse));
            float alpha = !autoHide || hot ? 1 : clampf(visible_/.22f,0,1);
            if (alpha<=0) continue;
            auto ink = [&](float opacity) {
                return Vec4::hex(ctx.darkMode ? 0xffffff : 0,opacity*alpha*(enabled && ctx.windowActive ? 1 : .6f));
            };
            if (hot) out.uiOverlayRects.push_back(makeRectCmd(ctx,bar.track,7,ink(.07f)));
            float inset = hot ? 2.5f : 4.5f;
            Rect thumb = bar.thumb.inset(h ? 0 : inset,h ? inset : 0);
            auto border = Vec4::hex(ctx.darkMode ? 0 : 0xffffff,.35f*alpha);
            out.uiOverlayRects.push_back(makeRectCmd(ctx,thumb,7-inset,
                ink(pressed ? .66f : hot ? .5f : .38f),border,.5f));
        }
        scope.apply(out,1,frame);
    }

    void tick(float dt) {
        sync();
        if (!(dt>0) || !std::isfinite(dt)) return;
        if (drag_!=Drag::Idle || direct_) reveal();
        else visible_ = std::max(0.f,visible_-dt);
        if (drag_==Drag::Pan) {
            sampleAge_ += dt;
            if (sampleAge_>.09f) velocity_ = {};
        } else if (!direct_) {
            // Integrate exponential decay exactly even across a slow frame.
            float decay = std::exp(-6*dt);
            if (velocity_.lenSq()>1) {
                moveBy(velocity_*((1-decay)/6));
                velocity_ = velocity_*decay;
                if (excess_.x!=0) velocity_.x=0;
                if (excess_.y!=0) velocity_.y=0;
                reveal();
            }
            excess_ = excess_*std::exp(-16*dt);
            if (excess_.lenSq()<.0001f) excess_={};
        }
    }

    bool input(const InputEvent& e) {
        sync();
        using E = InputEvent;
        if (e.type==E::Cancel || e.type==E::FocusLost) {
            if (e.type==E::FocusLost) blur();
            hovered_=false;
            stop();
            return false;
        }
        if (!enabled || frame.w<=0 || frame.h<=0) return false;
        if (e.type==E::PointerLeave) {
            // A host may route subsequent wheel phases to a different view.
            hovered_=direct_=momentum_=false;
            return false;
        }
        if (e.type==E::KeyDown) {
            if (!focused_ || e.alt || e.cmd || e.ctrl) return false;
            auto p = offset();
            switch (e.keyCode) {
                case KeyCode::Home: p={}; break;
                case KeyCode::End: p=maxOffset(); break;
                case KeyCode::LeftArrow: p.x-=40; break;
                case KeyCode::RightArrow: p.x+=40; break;
                case KeyCode::UpArrow: p.y-=40; break;
                case KeyCode::DownArrow: p.y+=40; break;
                default: return false;
            }
            scrollTo(p);
            return true;
        }
        Vec2 pointer{e.x,e.y};
        hovered_ = frame.contains(pointer);
        if (e.type==E::Scroll) return drag_==Drag::Idle && wheel(e);
        if (e.type==E::MouseDown && !hovered_) blur();
        if (e.type==E::MouseDown && hovered_) {
            stop();
            focus();
            reveal();
            for (bool h : {false,true}) {
                auto bar = scrollbar(h);
                if (bar.track.w<=0 || !bar.track.contains(pointer)) continue;
                dragHorizontal_=h;
                float distance = h ? e.x-bar.thumb.x : e.y-bar.thumb.y;
                float size = h ? bar.thumb.w : bar.thumb.h;
                if (bar.thumb.contains(pointer) || e.alt) {
                    drag_=Drag::Bar;
                    grab_ = e.alt ? size/2 : distance;
                    dragBar(pointer);
                } else {
                    drag_=Drag::Track;
                    float page = (h ? frame.w : frame.h)*(distance<0 ? -.9f : .9f);
                    (h ? position_.x : position_.y) += page;
                    position_ = offset();
                }
                return true;
            }
            if (!dragContent) return false;
            drag_=Drag::Pan;
            previous_=pointer;
            sampleAge_=0;
            return true;
        }
        if (e.type==E::MouseMove && drag_!=Drag::Idle) {
            if (drag_==Drag::Bar) dragBar(pointer);
            if (drag_==Drag::Pan) {
                auto delta = previous_-pointer;
                moveBy(delta);
                auto sample = delta/clampf(sampleAge_,1.f/120,.1f);
                velocity_ = velocity_*.5f + sample*.5f;
                previous_=pointer;
                sampleAge_=0;
            }
            return true;
        }
        if (e.type==E::MouseUp && drag_!=Drag::Idle) {
            bool pan = drag_==Drag::Pan;
            drag_=Drag::Idle;
            if (pan) releasePull();
            return true;
        }
        return false;
    }

private:
    enum class Drag { Idle, Bar, Track, Pan };
    Drag drag_ = Drag::Idle;
    bool dragHorizontal_=false, hovered_=false, focused_=false, direct_=false, momentum_=false;
    Vec2 position_{}, excess_{}, velocity_{}, previous_{};
    float visible_=1, grab_=0, sampleAge_=0;

    void reveal() { visible_=1; }
    void stop() {
        drag_=Drag::Idle;
        direct_=momentum_=false;
        velocity_=excess_={};
    }
    void sync() {
        auto p=offset();
        if (!enabled || frame.w<=0 || frame.h<=0 || p.x!=position_.x || p.y!=position_.y) stop();
        auto limit=maxOffset();
        if (!elastic || !limit.x || (excess_.x>0 && p.x<limit.x)) excess_.x=0;
        if (!elastic || (!limit.y && !(vertical && (onPull || alwaysBounceVertical))) || (excess_.y>0 && p.y<limit.y)) excess_.y=0;
        position_=p;
    }
    void releasePull() {
        if (excess_.x!=0) velocity_.x=0;
        if (excess_.y!=0) velocity_.y=0;
        if (pullProgress()>=1) onPull();
    }
    bool moveBy(Vec2 delta) {
        auto limit=maxOffset();
        auto move = [&](float& pos, float& extra, float d, float end, float page, bool allowStart, bool allowEnd) {
            if (d==0 || (end<=0 && !allowStart && !allowEnd)) return false;
            float raw=pos+extra+d;
            float bounded=clampf(raw,0,end);
            float cap=std::max(240.f,2*page);
            float beyond=elastic ? clampf(raw-bounded,end>0 || allowStart ? -cap : 0,end>0 || allowEnd ? cap : 0) : 0;
            bool changed = pos!=bounded || extra!=beyond;
            pos=bounded;
            extra=beyond;
            return changed;
        };
        bool x=move(position_.x,excess_.x,delta.x,limit.x,frame.w,false,false);
        bool y=move(position_.y,excess_.y,delta.y,limit.y,frame.h,
                    vertical && (onPull || alwaysBounceVertical),vertical && alwaysBounceVertical);
        return x || y;
    }
    void dragBar(Vec2 pointer) {
        bool h=dragHorizontal_;
        auto bar=scrollbar(h);
        float track=h ? bar.track.w-bar.thumb.w : bar.track.h-bar.thumb.h;
        if (track<=0) return;
        float d=h ? pointer.x-bar.track.x : pointer.y-bar.track.y;
        auto limit=maxOffset();
        (h ? position_.x : position_.y) = clampf((d-grab_)/track,0,1)*(h ? limit.x : limit.y);
    }
    bool wheel(const InputEvent& e) {
        using P=ScrollPhase;
        if (e.phase==P::MayBegin) return false;
        if (e.phase==P::Cancelled) {
            bool active=direct_ || momentum_;
            direct_=momentum_=false;
            return active;
        }
        if (e.phase==P::Ended && !direct_) return false;
        if (e.phase==P::MomentumEnded && !momentum_) return false;
        if (!hovered_ && (e.phase==P::Began || e.phase==P::Unspecified || (!direct_ && !momentum_)))
            return false;
        if (maxOffset().lenSq()==0 && !(elastic && vertical && (onPull || alwaysBounceVertical))) return false;
        velocity_={};
        bool momentum = e.phase==P::MomentumBegan || e.phase==P::MomentumChanged;
        bool direct = e.phase==P::Began || e.phase==P::Changed;
        if (direct && (!direct_ || e.phase==P::Began)) excess_={};
        bool release = direct_ && e.phase==P::Ended;
        direct_=direct;
        momentum_=momentum;
        Vec2 delta{-e.dx,-e.dy};
        if (horizontal && (!vertical || e.shift) && !e.dx) delta={-e.dy,0};
        bool moved=moveBy(delta);
        if (moved || direct || momentum) reveal();
        if (release) releasePull();
        return moved || e.phase!=P::Unspecified;
    }
};

} // namespace lg
