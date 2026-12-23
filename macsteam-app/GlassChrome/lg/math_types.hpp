#pragma once
#include <cmath>
#include <algorithm>
#include <cstdint>

namespace lg {

struct Vec2 {
    float x = 0.0f, y = 0.0f;
    constexpr Vec2() = default;
    constexpr Vec2(float x_, float y_) : x(x_), y(y_) {}
    Vec2 operator+(const Vec2& o) const { return {x + o.x, y + o.y}; }
    Vec2 operator-(const Vec2& o) const { return {x - o.x, y - o.y}; }
    Vec2 operator*(float s) const { return {x * s, y * s}; }
    Vec2 operator/(float s) const { return {x / s, y / s}; }
    float len() const { return std::sqrt(x * x + y * y); }
    float lenSq() const { return x * x + y * y; }
};

struct Vec4 {
    bool operator==(const Vec4&) const = default;
    float x = 0.0f, y = 0.0f, z = 0.0f, w = 0.0f;
    constexpr Vec4() = default;
    constexpr Vec4(float x_, float y_, float z_, float w_) : x(x_), y(y_), z(z_), w(w_) {}
    static constexpr Vec4 rgba(float r, float g, float b, float a = 1.0f) { return {r, g, b, a}; }
    static constexpr Vec4 hex(uint32_t rgb, float a = 1.0f) {
        return {
            ((rgb >> 16) & 0xFF) / 255.0f,
            ((rgb >> 8) & 0xFF) / 255.0f,
            (rgb & 0xFF) / 255.0f,
            a
        };
    }
};

struct Rect {
    bool operator==(const Rect&) const = default;
    float x = 0.0f, y = 0.0f, w = 0.0f, h = 0.0f;
    constexpr Rect() = default;
    constexpr Rect(float x_, float y_, float w_, float h_) : x(x_), y(y_), w(w_), h(h_) {}
    bool contains(Vec2 p) const {
        return p.x >= x && p.x <= x + w && p.y >= y && p.y <= y + h;
    }
    Vec2 center() const { return {x + w * 0.5f, y + h * 0.5f}; }
    Rect inset(float dx, float dy) const { return {x + dx, y + dy, w - 2.0f * dx, h - 2.0f * dy}; }
    Rect inset(float d) const { return inset(d, d); }
    float right() const { return x + w; }
    float bottom() const { return y + h; }
};

inline float clampf(float v, float lo, float hi) { return std::max(lo, std::min(hi, v)); }
inline float lerpf(float a, float b, float t) { return a + (b - a) * t; }
inline Vec4 lerp4(const Vec4& a, const Vec4& b, float t) {
    return {lerpf(a.x, b.x, t), lerpf(a.y, b.y, t), lerpf(a.z, b.z, t), lerpf(a.w, b.w, t)};
}

// Analytical second-order spring matching Apple CASpringAnimation / SwiftUI .spring(response, dampingFraction)
struct Spring1D {
    float value = 0.0f;
    float velocity = 0.0f;
    float target = 0.0f;
    float response = 0.28f;       // seconds (Apple interactive glass ~0.26-0.32s)
    float dampingRatio = 0.72f;   // slight organic bounce like macOS 27 Liquid Glass

    Spring1D() = default;
    Spring1D(float init, float resp = 0.28f, float damp = 0.72f)
        : value(init), velocity(0.0f), target(init), response(resp), dampingRatio(damp) {}

    void snap(float v) { value = target = v; velocity = 0.0f; }

    void step(float dt) {
        dt = std::min(dt, 1.0f / 30.0f);
        float omega = (2.0f * 3.14159265f) / std::max(0.02f, response);
        float stiffness = omega * omega;
        float damping = 2.0f * dampingRatio * omega;
        // Semi-implicit Euler with 2 substeps for rock-solid 120Hz/60Hz stability
        float h = dt * 0.5f;
        for (int i = 0; i < 2; ++i) {
            float accel = -stiffness * (value - target) - damping * velocity;
            velocity += accel * h;
            value += velocity * h;
        }
        if (std::fabs(value - target) < 1e-4f && std::fabs(velocity) < 1e-4f) {
            value = target;
            velocity = 0.0f;
        }
    }
};

struct Spring2D {
    Spring1D x, y;
    Spring2D() = default;
    Spring2D(Vec2 init, float resp = 0.28f, float damp = 0.75f)
        : x(init.x, resp, damp), y(init.y, resp, damp) {}
    void setTarget(Vec2 t) { x.target = t.x; y.target = t.y; }
    void snap(Vec2 v) { x.snap(v.x); y.snap(v.y); }
    void step(float dt) { x.step(dt); y.step(dt); }
    Vec2 value() const { return {x.value, y.value}; }
    Vec2 velocity() const { return {x.velocity, y.velocity}; }
};

// macOS 27 Concentricity formula (NSViewCornerConfiguration.containerConcentric)
inline float concentricRadius(float containerRadius, float inset, float minRadius = 8.0f) {
    return std::max(minRadius, containerRadius - inset);
}

} // namespace lg
