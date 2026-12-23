#pragma once
#include "animation.hpp"
#include <vector>

namespace lg {

// A binding borrows the source. A projected binding writes through the
// source's setter so validation and observation still happen at the owner.
template<class T> class Binding {
    std::function<T()> read_;
    std::function<void(T)> write_;
  public:
    explicit Binding(T& source) : read_([&source] { return source; }),
        write_([&source](T value) { source = std::move(value); }) {}
    Binding(std::function<T()> get, std::function<void(T)> set)
        : read_(std::move(get)), write_(std::move(set)) {}
    static Binding constant(T value) { return {[value=std::move(value)] { return value; }, {}}; }
    T get() const { return read_(); }
    void set(T value) const { if (write_) write_(std::move(value)); }
    bool writable() const { return bool(write_); }
    template<class U, class Owner = T> Binding<U> member(U Owner::*key) const {
        auto get = [base=*this,key] { return base.get().*key; };
        if (!writable()) return {get, {}};
        return {get, [base=*this,key](U next) {
            T whole = base.get();
            whole.*key = std::move(next);
            base.set(std::move(whole));
        }};
    }
};

// Durations are relative to the preceding key. A move has no duration.
// Sampling is stateless so scrubbing, reversing and dropped frames agree.
template<class T, class Mix = Interpolate<T>> class KeyframeTimeline {
    struct Segment { float start, end; T value; Animation curve; };
    T initial_;
    Mix mix_;
    std::vector<Segment> segments_;
  public:
    explicit KeyframeTimeline(T initial, Mix mix = {}) : initial_(std::move(initial)), mix_(std::move(mix)) {}
    float duration() const { return segments_.empty() ? 0 : segments_.back().end; }
    KeyframeTimeline& to(T value, float seconds, Animation curve = {}) {
        float start = duration();
        segments_.push_back({start, start + std::max(0.f, seconds), std::move(value), std::move(curve)});
        return *this;
    }
    KeyframeTimeline& hold(float seconds) { return to(segments_.empty() ? initial_ : segments_.back().value, seconds); }
    KeyframeTimeline& move(T value) { return to(std::move(value), 0); }
    T valueAt(float time) const {
        if (time < 0) return initial_;
        auto next = std::upper_bound(segments_.begin(), segments_.end(), time,
            [](float t, const Segment& segment) { return t < segment.end; });
        const auto& prior = next == segments_.begin() ? initial_ : (next-1)->value;
        if (next == segments_.end()) return prior;
        float t = (time-next->start)/(next->end-next->start);
        return mix_(prior, next->value, next->curve(t));
    }
    T valueAtProgress(float t) const { return valueAt(clampf(t, 0, 1)*duration()); }
};

} // namespace lg
