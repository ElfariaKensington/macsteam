// Included by elements.hpp
#pragma once
namespace lg {

// One independent namespace of named material shapes. Only the host paints
// content. Shape identity is independent of its array position or union.
class GlassGroup {
  public:
    enum class Transition { Identity, MatchedGeometry, Materialize };
    struct Shape {
        std::string id;
        Rect frame;
        std::string unionId;
        ControlPainter content;
        ControlState state;
        Transition transition = Transition::MatchedGeometry;
    };
    GlassEffect effect;
    float spacing = 0;

  private:
    struct Slot {
        Shape shape;
        Animated<Rect> frame;
        Animated<float> alpha;
        bool exiting = false;
    };
    std::vector<Slot> slots_;
    static Rect center(Rect r) { return {r.center().x,r.center().y,0,0}; }
    void purge() {
        std::erase_if(slots_,[](const auto& s) { return s.exiting && !s.alpha.running() && !s.frame.running(); });
    }
  public:
    // Animation is explicit. Removed shapes keep their previous material
    // geometry only, so callbacks cannot outlive their content owners.
    bool update(const std::vector<Shape>& next, Playback motion = {.duration=0}, bool reduceMotion = false) {
        std::map<std::string,size_t> ids;
        for (size_t i=0;i<next.size();++i)
            if (next[i].id.empty() || !ids.emplace(next[i].id,i).second) return false;
        motion.repeats=1;
        motion.autoreverses=false;
        std::vector<Slot> result;
        result.reserve(next.size()+slots_.size());
        for (auto& shape:next) {
            auto old=std::find_if(slots_.begin(),slots_.end(),[&](auto& s){return s.shape.id==shape.id;});
            bool immediate = reduceMotion || motion.duration<=0 || shape.transition==Transition::Identity;
            bool fade=shape.transition==Transition::Materialize;
            bool changed=old==slots_.end() || old->exiting;
            if (!changed) {
                auto a=old->shape.frame, b=shape.frame;
                changed=a.x!=b.x || a.y!=b.y || a.w!=b.w || a.h!=b.h;
            }
            if (old==slots_.end())
                result.push_back({shape,Animated<Rect>(fade?shape.frame:center(shape.frame)),Animated<float>(fade?0:1)});
            else {
                result.push_back(std::move(*old));
                old->shape.id.clear();
                result.back().shape=shape;
            }
            auto& slot=result.back();
            slot.exiting=false;
            if (changed || immediate) {
                slot.frame.animateTo(shape.frame,motion,immediate || fade);
                slot.alpha.animateTo(1,motion,immediate);
            }
        }
        for (auto& s:slots_) {
            if (s.shape.id.empty() || ids.contains(s.shape.id) || reduceMotion || motion.duration<=0 ||
                s.shape.transition==Transition::Identity) continue;
            if (!s.exiting) {
                s.shape.content={};
                s.exiting=true;
                if (s.shape.transition==Transition::Materialize) s.alpha.animateTo(0,motion);
                else s.frame.animateTo(center(s.frame.value()),motion);
            }
            result.push_back(std::move(s));
        }
        slots_=std::move(result);
        purge();
        return true;
    }
    void tick(float seconds) {
        for (auto& s:slots_) { s.frame.tick(seconds); s.alpha.tick(seconds); }
        purge();
    }
    std::optional<Rect> frame(const std::string& id) const {
        for (auto& s:slots_) if (s.shape.id==id) return s.frame.value();
        return {};
    }
    void draw(const ElementContext& ctx, DrawList& out) const {
        struct Batch { std::string key; float alpha; std::vector<Rect> shapes; ControlState state; };
        std::vector<Batch> batches;
        for (auto& s:slots_) {
            auto r=s.frame.value();
            float a=clampf(s.alpha.value(),0,1);
            if (a<=0 || r.w<=0 || r.h<=0) continue;
            auto& key=s.shape.unionId;
            auto b=std::find_if(batches.begin(),batches.end(),[&](auto& batch){
                return !key.empty() && batch.key==key && batch.alpha==a;
            });
            if (b==batches.end()) batches.push_back({key,a,{r},s.shape.state});
            else {
                b->shapes.push_back(r);
                b->state.enabled |= s.shape.state.enabled;
                b->state.hovered |= s.shape.state.hovered;
                b->state.pressed |= s.shape.state.pressed;
                b->state.focused |= s.shape.state.focused;
            }
        }
        auto material=effect;
        material.content={};
        for (auto& b:batches) {
            detail::PaintRange mark(out);
            material.drawGroup(ctx,out,b.shapes,spacing,b.state);
            mark.apply(out,b.alpha,{});
        }
        for (auto& s:slots_) {
            auto r=s.frame.value();
            const auto& paint=s.shape.content ? s.shape.content : effect.content;
            if (!s.exiting && paint && r.w>0 && r.h>0 && s.alpha.value()>0) {
                detail::PaintRange mark(out);
                paint(ctx,out,r,s.shape.state);
                mark.apply(out,clampf(s.alpha.value(),0,1),{});
            }
        }
    }
};

} // namespace lg
