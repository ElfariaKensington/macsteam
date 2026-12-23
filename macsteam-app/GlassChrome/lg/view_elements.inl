// Included by elements.hpp
#pragma once
#include <map>
#include <numeric>
#include <stdexcept>

namespace lg {

struct Insets {
    float top = 0, leading = 0, bottom = 0, trailing = 0;
    static Insets all(float d) { return {d,d,d,d}; }
};

struct ViewStyle {
    enum class Axis { Overlay, Horizontal, Vertical };
    Axis axis = Axis::Overlay;
    Insets padding{};
    float spacing = 0;
    Vec2 minimum{}, maximum{1e7f,1e7f}, alignment{.5f,.5f}, offset{};
    float weight = 1, zIndex = 0, opacity = 1;
    bool hidden = false, clipped = false, disabled = false, allowsHitTesting = true;
    std::optional<bool> darkMode, rightToLeft, reduceMotion;
    std::optional<float> fontScale;
    std::optional<Vec4> foreground, tint, fill, border, shadow;
    float cornerRadius = 0, borderWidth = 1, shadowBlur = 8;
    Vec2 shadowOffset{0,2};
    std::optional<FontWeight> fontWeight;
    std::optional<Playback> animation;
    std::function<void(AppCustomization&)> environment;
    ControlPainter background, overlay;
    void width(float w) { minimum.x = maximum.x = std::max(0.f,w); }
    void height(float h) { minimum.y = maximum.y = std::max(0.f,h); }
};

// Portable semantic information for a host accessibility adapter.
struct Semantics {
    std::string identifier, role, label, value, hint;
    bool hidden = false;
    std::function<void()> activate, increment, decrement;
    bool secureEntry = false;
};

struct ViewEvents {
    bool focusable = false;
    std::function<bool(Rect,Vec2)> contentShape;
    std::function<bool(const InputEvent&, const ElementContext&)> onInput;
    std::function<void()> onAppear, onDisappear, onTap, onLongPress;
    std::function<void(bool)> onFocus, onHover, syncFocus;
    std::function<void(Vec2,Vec2)> onDrag;
    std::function<void(Rect)> onGeometryChange;
    std::function<void(float)> onTick;
    std::function<bool()> menuOpen;
    std::function<bool()> enabled, endEditing, hasFocus, protectedValue;
    std::function<bool(const InputEvent&)> keyEquivalent;
    ContextMenu::Shortcut shortcut;
    float minimumDuration = .5f, maximumDistance = 10;
    int tapCount = 1;

};

struct View : ViewEvents {
    std::string id;
    ViewStyle style;
    Semantics semantics;
    std::vector<View> children;
    // Return one slot per child, in insertion order, in window points.
    std::function<std::vector<Rect>(const View&, Rect, bool)> layout;
    ControlPainter content;
    explicit View(std::string key = {}, ControlPainter paint = {}) : id(std::move(key)), content(std::move(paint)) {}
    View& add(View child) { return children.emplace_back(std::move(child)); }
    View& modifier(const std::function<void(View&)>& apply) { apply(*this); return *this; }

    // The control must outlive its registration. Pass a renderer for fields.
    template<class T> static View control(std::string id, T& item, Renderer* renderer = nullptr) {
        View view(std::move(id));
        view.focusable = true;
        if constexpr (requires { item.isSecureEntry(); }) {
            view.protectedValue = [&item] { return item.isSecureEntry(); };
            if (item.isSecureEntry()) { view.semantics.role = "secureTextField"; view.semantics.secureEntry = true; }
        }
        view.enabled = [&item] { return item.state().enabled; };
        view.syncFocus = [&item](bool focused) { if (focused) item.focus(); else item.blur(); };
        if constexpr (requires { item.endEditing(); }) {
            view.endEditing = [&item] { return item.endEditing(); };
            view.hasFocus = [&item] { return item.state().focused; };
        }
        if constexpr (requires(InputEvent e) { item.performKeyEquivalent(e); })
            view.keyEquivalent = [&item](const InputEvent& e) { return item.performKeyEquivalent(e); };
        if constexpr (requires { item.tick(0.f); }) view.onTick = [&item](float dt) { item.tick(dt); };
        if constexpr (requires { item.contextMenu.isOpen(); })
            view.menuOpen = [&item] { return item.contextMenu.isOpen(); };
        view.onInput = [&item](const InputEvent& e, const ElementContext& c) {
            if constexpr (requires { item.input(e,c); }) return item.input(e,c);
            else if constexpr (requires { item.input(e,c.time); }) return item.input(e,c.time);
            else return item.input(e);
        };
        view.content = [&item,renderer](const ElementContext& c, DrawList& out, Rect frame, ControlState) {
            item.frame = frame;
            if constexpr (requires { item.draw(c,out,renderer); }) item.draw(c,out,renderer);
            else if constexpr (requires { item.draw(c,out); }) item.draw(c,out);
            else {
                if (!renderer) throw std::invalid_argument("A text field requires a renderer");
                item.draw(c,out,*renderer);
            }
        };
        return view;
    }

    // Programmatic refresh is silent. The caller may replace onChange after
    // mounting if it also forwards writes into the binding.
    template<class T, class Value> static View bound(std::string key, T& item, Binding<Value> binding,
                                                    Renderer* renderer = nullptr) {
        View view = control(std::move(key), item, renderer);
        view.style.disabled = !binding.writable();
        auto draw = std::move(view.content);
        view.content = [binding,draw,&item](const ElementContext& c, DrawList& out, Rect r, ControlState s) {
            if (!item.state().pressed) {
                auto source = binding.get();
                if (item.value() != source) item.setValue(source);
            }
            draw(c,out,r,s);
        };
        item.onChange = [binding](Value value) { binding.set(std::move(value)); };
        return view;
    }
};

namespace detail {
inline Rect intersectBounds(Rect a, Rect b) {
    float x = std::max(a.x,b.x), y = std::max(a.y,b.y);
    return {x,y,std::max(0.f,std::min(a.right(),b.right())-x),std::max(0.f,std::min(a.bottom(),b.bottom())-y)};
}

// Scope clipping and fading to newly emitted commands. Each tier keeps its
// own order and pre-existing clips can only become narrower.
struct PaintRange {
    size_t back, main, chrome, overlay, lens, ui, top, text, image;
    uint8_t basePriority;
    explicit PaintRange(const DrawList& o)
        : back(o.backdropRects.size()), main(o.glassMain.size()), chrome(o.glassChrome.size()),
          overlay(o.glassOverlay.size()), lens(o.glassTopLens.size()), ui(o.uiMainRects.size()),
          top(o.uiOverlayRects.size()), text(o.texts.size()), image(o.images.size()),
          basePriority(o.currentOverlayPriority()) {}
    void apply(DrawList& o, float alpha, std::optional<Rect> clip) const {
        if (alpha >= 1 && !clip) return;
        const uint8_t minEscape = static_cast<uint8_t>(DrawList::OverlayLayer::Menu);
        auto escapesClip = [&](uint8_t prio) { return prio > basePriority && prio >= minEscape; };
        auto mask = [&](Vec4& original) {
            if (!clip) return;
            Rect r = *clip;
            if (original.z > 0 && original.w > 0)
                r = intersectBounds(r, {original.x,original.y,original.z,original.w});
            // A zero width means unbounded to the renderer.
            original = r.w > 0 && r.h > 0 ? Vec4{r.x,r.y,r.w,r.h} : Vec4{-2,-2,1,1};
        };
        auto glass = [&](auto& commands, size_t i, bool checkEscape) {
            for (;i<commands.size();++i) {
                auto& g = commands[i];
                if (!checkEscape || !escapesClip(o.overlayPriorityAtGlass(i))) mask(g.clipRect);
                if (alpha < 1) g.transparency = 1 - alpha*(1-g.transparency);
            }
        };
        auto rects = [&](auto& commands, size_t i, bool checkEscape) {
            for (;i<commands.size();++i) {
                auto& r = commands[i];
                if (!checkEscape || !escapesClip(o.overlayPriorityAtRect(i))) mask(r.clipRect);
                r.fillColor.w *= alpha;
                r.borderColor.w *= alpha;
                r.shadowColor.w *= alpha;
            }
        };
        glass(o.glassMain,main,false); glass(o.glassChrome,chrome,false);
        glass(o.glassOverlay,overlay,true); glass(o.glassTopLens,lens,false);
        rects(o.backdropRects,back,false); rects(o.uiMainRects,ui,false); rects(o.uiOverlayRects,top,true);
        for (auto i=image;i<o.images.size();++i) {
            if (o.images[i].style.layer != ImageLayer::Overlay || !escapesClip(o.overlayPriorityAtImage(i)))
                mask(o.images[i].style.clipRect);
            o.images[i].style.opacity *= alpha;
        }
        for (auto i=text;i<o.texts.size();++i) {
            if (o.texts[i].tier != 2 || !escapesClip(o.overlayPriorityAtText(i)))
                mask(o.texts[i].clipRect);
            o.texts[i].color.w *= alpha;
        }
    }
};

inline Rect fitView(Rect slot, const ViewStyle& s, bool rtl) {
    auto limit = [](float available, float low, float high) {
        return clampf(available,std::max(0.f,low),std::max({0.f,low,high}));
    };
    float w = limit(slot.w,s.minimum.x,s.maximum.x), h = limit(slot.h,s.minimum.y,s.maximum.y);
    return {slot.x+(slot.w-w)*(rtl ? 1-s.alignment.x : s.alignment.x)+s.offset.x,
            slot.y+(slot.h-h)*s.alignment.y+s.offset.y,w,h};
}
} // namespace detail

// Allocate minimums first. Re-distribute space left by capped children.
// If the minimums exceed the proposal, the parent chooses whether to clip.
inline std::vector<Rect> layoutViews(const View& view, Rect frame, bool rtl = false) {
    using Axis = ViewStyle::Axis;
    auto& s = view.style;
    auto& p = s.padding;
    Rect area{frame.x+(rtl?p.trailing:p.leading),frame.y+p.top,
              std::max(0.f,frame.w-p.leading-p.trailing),std::max(0.f,frame.h-p.top-p.bottom)};
    auto n = view.children.size();
    std::vector<Rect> result(n,area);
    if (view.layout) {
        auto slots = view.layout(view,area,rtl);
        if (slots.size()!=n) throw std::invalid_argument("Layout must return one slot per child");
        return slots;
    }
    if (!n || s.axis == Axis::Overlay) return result;
    bool horizontal = s.axis == Axis::Horizontal;
    auto axis = [&](Vec2 v) { return horizontal ? v.x : v.y; };
    float free = (horizontal ? area.w : area.h) - s.spacing*(n-1);
    std::vector<float> sizes(n), caps(n), weights(n);
    for (size_t i=0;i<n;++i) {
        auto& child = view.children[i].style;
        sizes[i] = std::max(0.f,axis(child.minimum));
        caps[i] = std::max(sizes[i],axis(child.maximum));
        weights[i] = std::max(0.f,child.weight);
        free -= sizes[i];
    }
    for (size_t round=0;round<n && free>.0001f;++round) {
        float total = 0;
        for (size_t i=0;i<n;++i) if (sizes[i] < caps[i]) total += weights[i];
        if (total <= 0) break;
        float budget = free;
        for (size_t i=0;i<n;++i) {
            float share = std::min(caps[i]-sizes[i], budget*weights[i]/total);
            sizes[i] += share;
            free -= share;
        }
    }
    float cursor = horizontal ? (rtl ? area.right() : area.x) : area.y;
    for (size_t i=0;i<n;++i) {
        auto& r = result[i];
        if (horizontal) {
            r.w = sizes[i];
            r.x = rtl ? cursor-r.w : cursor;
        } else { r.h = sizes[i]; r.y = cursor; }
        cursor += (horizontal && rtl ? -1 : 1)*(sizes[i]+s.spacing);
    }
    return result;
}

class ViewHost {
    struct Node : ViewEvents {
        std::string id;
        Rect frame{};
        std::optional<Rect> clip;
        bool available = true, acceptsPointer = true;
        bool contains(Vec2 p) const {
            return acceptsPointer && available && (!clip || (clip->w>0 && clip->h>0 && clip->contains(p))) &&
                (contentShape ? contentShape(frame,p) : frame.contains(p));
        }
    };
    struct Motion {
        Animated<Rect> rect;
        Rect target;
        explicit Motion(Rect r) : rect(r), target(r) {}
    };
    std::map<std::string, Motion> motion_;
    std::vector<Node> nodes_;
    std::map<std::string,size_t> index_;
    std::string focus_, hover_, capture_;
    Vec2 start_{}, pointer_{};
    int clicks_ = 1;
    float held_ = 0;
    bool moved_ = false, fired_ = false, middle_ = false;
    ElementContext context_{};

    const Node* find(const std::string& id) const {
        auto it=index_.find(id);
        return it==index_.end() ? nullptr : &nodes_[it->second];
    }
    std::string hit(Vec2 p) const {
        for (auto i=nodes_.rbegin();i!=nodes_.rend();++i) {
            if ((i->onTap || i->onLongPress || i->onHover || i->onDrag || i->onInput || i->focusable)
                && i->contains(p)) return i->id;
        }
        return {};
    }
    bool send(const std::string& id, const InputEvent& event) {
        auto node = find(id);
        if (!node || !node->onInput) return false;
        auto input = node->onInput;
        return input(event,context_);
    }
    void cancel() {
        auto id = std::exchange(capture_,{});
        if (!id.empty()) send(id, InputEvent::signal(InputEvent::Cancel));
    }
    void hover(std::string id) {
        if (hover_ == id) return;
        auto old = std::exchange(hover_,id);
        if (auto previous = find(old)) {
            auto callback = previous->onHover;
            send(old,InputEvent::signal(InputEvent::PointerLeave));
            if (callback) callback(false);
        }
        if (auto node = find(id)) if (auto callback = node->onHover) callback(true);
    }
    void paint(const View& v, Rect slot, const std::string& path, ElementContext ctx,
               DrawList& out, bool rtl, bool reduced, bool enabled, bool pointer,
               std::optional<Rect> clip, bool accessible, std::optional<Playback> animation,
               std::optional<FontWeight> weight = {}) {
        const auto& s = v.style;
        if (s.hidden) return;
        std::string id = v.id.empty() ? path : v.id;
        if (find(id)) throw std::invalid_argument("View identifiers must be unique within a host");
        rtl = s.rightToLeft.value_or(rtl);
        reduced = reduced || s.reduceMotion.value_or(false);
        ctx.darkMode = s.darkMode.value_or(ctx.darkMode);
        const Rect target = detail::fitView(slot,s,rtl);
        Rect r = target;
        if (s.animation) animation = s.animation;
        if (animation && !reduced) {
            auto& m = motion_.try_emplace(id,r).first->second;
            if (r.x != m.target.x || r.y != m.target.y || r.w != m.target.w || r.h != m.target.h) {
                m.target = r;
                m.rect.animateTo(r,*animation);
            }
            r = m.rect.value();
        } else motion_.erase(id);
        if (r.w<=0 || r.h<=0) return;
        std::optional<AppCustomization> custom;
        if (s.environment || s.tint || s.foreground || s.fontScale) {
            if (ctx.custom) custom.emplace(*ctx.custom);
            else custom.emplace();
            if (s.environment) s.environment(*custom);
            if (s.tint) custom->theme.accentColor = *s.tint;
            if (s.foreground) custom->theme.textPrimary = *s.foreground;
            if (s.fontScale) custom->theme.fontScale = *s.fontScale;
            ctx.custom = &*custom;
        }
        if (s.clipped) clip = clip ? detail::intersectBounds(*clip,r) : r;
        enabled = enabled && !s.disabled && (!v.enabled || v.enabled());
        pointer = pointer && s.allowsHitTesting;
        accessible = accessible && !v.semantics.hidden;
        Node node;
        static_cast<ViewEvents&>(node) = v;
        node.id = id; node.available = enabled; node.acceptsPointer = pointer;
        node.frame = r; node.clip = clip;
        index_.emplace(id,nodes_.size());
        nodes_.push_back(std::move(node));
        const auto& sem = v.semantics;
        bool protectedValue = sem.secureEntry || (v.protectedValue && v.protectedValue());
        if (accessible && (protectedValue || !sem.identifier.empty() || !sem.label.empty() || !sem.role.empty())) {
            Rect visible = clip ? detail::intersectBounds(*clip,r) : r;
            if (visible.w>0 && visible.h>0) {
                Semantics info;
                if (protectedValue) {
                    info.identifier = sem.identifier; info.role = "secureTextField";
                    info.label = sem.label; info.hint = sem.hint; info.hidden = sem.hidden;
                    info.activate = sem.activate; info.secureEntry = true;
                    // Never copy the supplied value into the accessibility result.
                } else info = sem;
                if (info.identifier.empty()) info.identifier = id;
                if (!info.activate) info.activate = v.onTap;
                if (!enabled) info.activate = info.increment = info.decrement = {};
                elements.push_back({std::move(info),visible,enabled,id==focus_});
            }
        }
        ControlState state{false,enabled && id==hover_,enabled && id==capture_ && id==hover_,
                           enabled && id==focus_,enabled};
        detail::PaintRange mark(out);
        auto radius = resolveCornerRadius(s.cornerRadius,std::min(r.w,r.h));
        if (s.shadow || s.fill)
            out.backdropRects.push_back(makeRectCmd(ctx,r,radius,s.fill.value_or(Vec4{})));
        if (s.shadow) {
            auto& surface=out.backdropRects.back();
            if (s.shadowOffset.x==0) {
                surface.shadowColor=*s.shadow;
                surface.shadowBlur=s.shadowBlur;
                surface.shadowOffsetY=s.shadowOffset.y;
            } else {
                auto shape=r;
                shape.x+=s.shadowOffset.x;
                auto shadow=makeRectCmd(ctx,shape,radius,{}, {},0,*s.shadow,s.shadowBlur,s.shadowOffset.y);
                out.backdropRects.insert(out.backdropRects.end()-1,shadow);
            }
        }
        auto textStart=out.texts.size();
        if (s.background) s.background(ctx,out,r,state);
        if (v.content) v.content(ctx,out,r,state);
        if (s.fontWeight) weight=s.fontWeight;
        if (weight) for (size_t i=textStart;i<out.texts.size();++i) out.texts[i].weight=*weight;
        if (!v.children.empty()) {
            // Give descendants the destination slots. Using the interpolated
            // frame would restart each child's transition on every draw.
            auto frames = layoutViews(v,target,rtl);
            std::vector<size_t> indices(frames.size());
            std::iota(indices.begin(),indices.end(),0);
            std::stable_sort(indices.begin(),indices.end(),[&](size_t a,size_t b) {
                return v.children[a].style.zIndex < v.children[b].style.zIndex;
            });
            for (auto i:indices)
                paint(v.children[i],frames[i],path+"/"+std::to_string(i),ctx,out,rtl,reduced,enabled,
                      pointer,clip,accessible,animation,weight);
        }
        if (s.border && s.borderWidth>0)
            out.uiOverlayRects.push_back(makeRectCmd(ctx,r,radius,{},*s.border,s.borderWidth));
        if (s.overlay) s.overlay(ctx,out,r,state);
        float alpha = clampf(s.opacity,0,1);
        if (s.disabled) alpha *= .42f;
        mark.apply(out,alpha,s.clipped ? clip : std::nullopt);
    }

  public:
    struct AccessibleElement { Semantics info; Rect frame; bool enabled, focused; };
    std::vector<AccessibleElement> elements;
    std::vector<AccessibilityNode> accessibilityNodes() const {
        std::vector<AccessibilityNode> out;
        out.reserve(elements.size());
        for (const auto& el : elements) {
            if (el.info.hidden) continue;
            AccessibilityNode node;
            node.identifier = el.info.identifier;
            node.role = el.info.secureEntry ? "secureTextField" : el.info.role;
            node.label = el.info.label;
            node.value = el.info.secureEntry ? std::string{} : el.info.value;
            node.hint = el.info.hint;
            node.frame = el.frame;
            node.enabled = el.enabled;
            node.focused = el.focused;
            node.secureEntry = el.info.secureEntry;
            node.onActivate = el.info.activate;
            node.onIncrement = el.info.increment;
            node.onDecrement = el.info.decrement;
            out.push_back(std::move(node));
        }
        return out;
    }
    bool reduceMotion = false;
    const std::string& focused() const { return focus_; }
    std::optional<Rect> frame(const std::string& id) const {
        if (auto node=find(id)) return node->frame;
        return {};
    }
    bool focus(std::string id) {
        if (!id.empty()) {
            auto node=find(id);
            if (!node || !node->available || !node->focusable) return false;
        }
        if (focus_==id) return true;
        auto previous = find(focus_);
        if (previous && previous->endEditing && !previous->endEditing()) return false;
        focus_ = id;
        if (previous && previous->syncFocus) previous->syncFocus(false);
        if (previous) if (auto callback=previous->onFocus) callback(false);
        if (auto node=find(id)) {
            if (node->syncFocus) node->syncFocus(true);
            if (node->hasFocus && !node->hasFocus()) { focus_.clear(); return false; }
            if (auto callback=node->onFocus) callback(true);
        }
        return true;
    }
    bool advanceFocus(bool backwards=false) {
        std::vector<std::string> order;
        for (auto& node:nodes_) if (node.available && node.focusable) order.push_back(node.id);
        if (order.empty()) return false;
        if (backwards) std::reverse(order.begin(),order.end());
        auto it = std::find(order.begin(),order.end(),focus_);
        return focus(it==order.end() || ++it==order.end() ? order.front() : *it);
    }

    // Rebuilding with the same IDs preserves capture, focus and animation.
    // Call clear before releasing borrowed controls or callback owners.
    void draw(const View& root, Rect frame, const ElementContext& ctx, DrawList& out) {
        auto prior = std::move(nodes_);
        auto priorIndex=std::move(index_);
        index_.clear();
        nodes_.clear();
        context_=ctx;
        elements.clear();
        paint(root,frame,"/root",ctx,out,false,reduceMotion,true,true,{},true,{});
        for (auto& old:prior) {
            auto next = find(old.id);
            if (!next || !next->available || !next->acceptsPointer) {
                if (old.id==capture_) {
                    capture_.clear();
                    if (old.onInput) old.onInput(InputEvent::signal(InputEvent::Cancel),ctx);
                }
                if (old.id==hover_) {
                    hover_.clear();
                    if (old.onInput) old.onInput(InputEvent::signal(InputEvent::PointerLeave),ctx);
                    if (old.onHover) old.onHover(false);
                }
            }
            if ((!next || !next->available || !next->focusable) && old.id==focus_) {
                focus_.clear();
                if (old.syncFocus) old.syncFocus(false);
                if (old.onFocus) old.onFocus(false);
            }
            if (!next && old.onDisappear) old.onDisappear();
        }
        std::erase_if(motion_,[&](const auto& entry){ return !find(entry.first); });
        for (auto& node:nodes_) {
            auto it=priorIndex.find(node.id);
            bool added=it==priorIndex.end();
            if (added && node.onAppear) node.onAppear();
            if (!node.onGeometryChange) continue;
            auto r=node.frame, before=added ? Rect{} : prior[it->second].frame;
            if (added || r.x!=before.x || r.y!=before.y || r.w!=before.w || r.h!=before.h)
                node.onGeometryChange(r);
        }
    }
    void clear() {
        cancel();
        hover({});
        if (auto n=find(focus_); n && n->syncFocus) n->syncFocus(false);
        if (auto n=find(focus_)) if (auto callback=n->onFocus) callback(false);
        focus_.clear();
        auto old=std::move(nodes_);
        index_.clear();
        nodes_.clear();
        elements.clear();
        motion_.clear();
        for (auto& n:old) if (n.onDisappear) n.onDisappear();
    }
    void tick(float seconds) {
        if (seconds<=0) return;
        for (auto& pair:motion_) pair.second.rect.tick(seconds);
        for (auto& node:nodes_) if (node.onTick) node.onTick(seconds);
        auto node=find(capture_);
        if (!node || middle_ || moved_ || fired_ || !node->onLongPress) return;
        held_ += seconds;
        if (held_ >= node->minimumDuration) {
            fired_=true;
            auto action=node->onLongPress;
            cancel();
            action();
        }
    }
    bool input(const InputEvent& e) {
        using E = InputEvent;
        if (e.type==E::FocusLost || e.type==E::Cancel) {
            capture_.clear();
            hover({});
            for (auto& node:nodes_) if (node.onInput) node.onInput(e,context_);
            if (e.type==E::FocusLost) focus({});
            return false;
        }
        for (auto i=nodes_.rbegin();i!=nodes_.rend();++i)
            if (i->available && i->menuOpen && i->menuOpen()) {
                if (capture_ == i->id) capture_.clear();
                else if (!capture_.empty()) cancel();
                return send(i->id,e);
            }
        if (e.type==E::PointerLeave) { hover({}); moved_=true; return !capture_.empty(); }
        if (e.type==E::KeyDown) {
            if (e.keyCode==KeyCode::Tab && !e.ctrl && !e.cmd && !e.alt) return advanceFocus(e.shift);
            if (e.keyCode==KeyCode::Escape && !capture_.empty()) { cancel(); return true; }
            for (auto& n:nodes_) if (n.available && n.shortcut.matches(e) && n.onTap) {
                auto action=n.onTap; action(); return true;
            }
            for (auto& n:nodes_) if (n.available && n.keyEquivalent && n.keyEquivalent(e)) return true;
            if (send(focus_,e)) {
                if (auto n=find(focus_); n && n->hasFocus && !n->hasFocus()) focus_.clear();
                return true;
            }
            if (!e.cmd && !e.alt && !e.ctrl && (e.ch==' ' || e.keyCode==KeyCode::Return)) {
                if (auto n=find(focus_)) if (auto action=n->onTap) { action(); return true; }
            }
            return false;
        }
        if (e.type==E::FocusGained) return false;
        pointer_={e.x,e.y};
        auto target=hit(pointer_);
        hover(target);
        if (e.type==E::MiddleMouseDown) {
            cancel();
            if (!send(target,e)) return false;
            capture_=target;
            middle_=true;
            return true;
        }
        if (e.type==E::MouseDown) {
            cancel();
            middle_=false;
            capture_=target;
            start_=pointer_; held_=0; fired_=moved_=false;
            clicks_=std::max(1,e.clickCount);
            auto node=find(target);
            if (!middle_ && !focus(node && node->focusable ? target : "")) {
                capture_.clear();
                return true;
            }
        }
        if (e.type==E::MouseMove && !capture_.empty()) {
            auto node=find(capture_);
            if (node && !middle_) {
                if ((pointer_-start_).len()>node->maximumDistance) moved_=true;
                if (auto drag=node->onDrag) drag(start_,pointer_);
            }
        }
        if (e.type==E::MouseUp || e.type==E::MiddleMouseUp) {
            if (capture_.empty() || middle_!=(e.type==E::MiddleMouseUp)) return false;
            auto id=std::exchange(capture_,{});
            auto node=find(id);
            std::function<void()> action;
            if (node && !middle_ && id==target && !moved_ && !fired_ && node->tapCount==clicks_) action=node->onTap;
            send(id,e);
            if (action) action();
            return true;
        }
        auto id=capture_.empty() ? target : capture_;
        if (send(id,e)) return true;
        // Leave scroll, context and auxiliary events available to the host.
        return !id.empty() && (e.type==E::MouseDown || e.type==E::MouseMove);
    }
};
} // namespace lg
