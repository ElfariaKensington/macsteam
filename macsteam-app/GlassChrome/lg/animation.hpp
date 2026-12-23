#pragma once
#include "math_types.hpp"
#include <functional>
#include <utility>

namespace lg {

// A normalized curve can be shared by controls with different durations.
// The caller chooses the clock. No animation is started by drawing a view.
struct Animation {
    std::function<float(float)> sample{};
    float operator()(float t) const {
        if (t <= 0) return 0;
        if (t >= 1) return 1;
        return sample ? sample(t) : t;
    }

    static Animation linear() { return {}; }
    static Animation timingCurve(float x1, float y1, float x2, float y2) {
        x1 = clampf(x1, 0, 1);
        x2 = clampf(x2, 0, 1);
        return {[=](float t) {
            auto cubic = [](float u, float a, float b) {
                float v = 1 - u;
                return u * (3 * v * (v * a + u * b) + u * u);
            };
            // Invert x(u) before evaluating y(u), including vertical tangents.
            float lo = 0, hi = 1;
            for (int i = 0; i < 22; ++i) {
                float u = (lo + hi) * .5f;
                if (cubic(u, x1, x2) < t) lo = u;
                else hi = u;
            }
            return cubic((lo + hi) * .5f, y1, y2);
        }};
    }
    static Animation easeIn() { return timingCurve(.42f, 0, 1, 1); }
    static Animation easeOut() { return timingCurve(0, 0, .58f, 1); }
    static Animation easeInOut() { return timingCurve(.42f, 0, .58f, 1); }

    // Unit step response over a normalized interval. cycles is the undamped
    // frequency in cycles per interval. Remove residual error at the endpoint.
    static Animation spring(float cycles = 1.6f, float dampingRatio = .72f) {
        const double w = 6.283185307179586 * std::max(.01f, cycles);
        const double z = std::max(0.f, dampingRatio);
        auto response = [=](double t) {
            double x = w * t;
            if (z == 1) return 1 - std::exp(-x) * (1 + x);
            if (z < 1) {
                double d = std::sqrt(1 - z*z);
                return 1 - std::exp(-z*x) * (std::cos(d*x) + z/d * std::sin(d*x));
            }
            double b = z + std::sqrt(z*z - 1), a = 1 / b;
            return 1 - (b * std::exp(-a*x) - a * std::exp(-b*x)) / (b - a);
        };
        double error = 1 - response(1);
        return {[=](float t) { return float(response(t) + t*t*(3 - 2*t)*error); }};
    }
};

struct Playback {
    float duration = .25f;
    Animation curve{};
    float delay = 0;
    float speed = 1;
    int repeats = 1; // Total passes. Zero loops until stopped.
    bool autoreverses = false; // Each pass includes a return trip.
};

template<class T> struct Interpolate {
    T operator()(const T& a, const T& b, float t) const { return a + (b - a) * t; }
};
template<> struct Interpolate<Vec4> {
    Vec4 operator()(Vec4 a, Vec4 b, float t) const { return lerp4(a, b, t); }
};
template<> struct Interpolate<Rect> {
    Rect operator()(Rect a, Rect b, float t) const {
        return {lerpf(a.x,b.x,t), lerpf(a.y,b.y,t), lerpf(a.w,b.w,t), lerpf(a.h,b.h,t)};
    }
};

template<class T, class Mix = Interpolate<T>> class Animated {
    T value_, from_, to_;
    Mix mix_;
    Playback playback_;
    double elapsed_ = 0;
    bool running_ = false;
  public:
    explicit Animated(T value, Mix mix = {}) : value_(value), from_(value), to_(value), mix_(std::move(mix)) {}
    const T& value() const { return value_; }
    bool running() const { return running_; }
    void stop() { running_ = false; }
    void snap(T value) { value_ = std::move(value); stop(); }
    void animateTo(T target, Playback playback = {}, bool reduceMotion = false) {
        if (reduceMotion || playback.duration <= 0) return snap(std::move(target));
        from_ = value_;
        to_ = std::move(target);
        playback_ = std::move(playback);
        elapsed_ = -std::max(0.f, playback_.delay);
        running_ = true;
    }
    const T& tick(float seconds) {
        if (!running_ || seconds <= 0 || playback_.speed <= 0) return value_;
        elapsed_ += double(seconds) * playback_.speed;
        if (elapsed_ < 0) return value_;
        double progress = elapsed_ / playback_.duration;
        int period = playback_.autoreverses ? 2 : 1;
        if (playback_.repeats != 0 && progress >= double(period) * std::max(1, playback_.repeats)) {
            snap(playback_.autoreverses ? from_ : to_);
        } else {
            double t = std::fmod(progress, period);
            value_ = mix_(from_, to_, playback_.curve(float(t > 1 ? 2 - t : t)));
        }
        return value_;
    }
};
} // namespace lg
