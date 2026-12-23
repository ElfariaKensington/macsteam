#pragma once
#include <algorithm>
#include <cmath>
#include <cstdint>
#include <string>
#include <vector>

namespace lg {

// High-DPI analytic SDF rasterizer for SF Symbol names (`sf:*`) on Windows and Linux,
// producing crisp 2x anti-aliased alpha masks matching Apple SF Symbols visually.
namespace sficons {

inline float clamp01(float v) { return v < 0.0f ? 0.0f : (v > 1.0f ? 1.0f : v); }
inline float smoothstep(float a, float b, float x) {
    float t = clamp01((x - a) / (b - a));
    return t * t * (3.0f - 2.0f * t);
}

inline float sdCircle(float x, float y, float cx, float cy, float r) {
    return std::hypot(x - cx, y - cy) - r;
}

inline float sdBox(float x, float y, float cx, float cy, float hx, float hy, float r = 0.0f) {
    float qx = std::fabs(x - cx) - hx + r;
    float qy = std::fabs(y - cy) - hy + r;
    float ox = std::max(qx, 0.0f);
    float oy = std::max(qy, 0.0f);
    return std::hypot(ox, oy) + std::min(std::max(qx, qy), 0.0f) - r;
}

inline float sdSeg(float x, float y, float ax, float ay, float bx, float by, float r) {
    float pax = x - ax, pay = y - ay;
    float bax = bx - ax, bay = by - ay;
    float denom = bax * bax + bay * bay;
    float h = denom > 1e-6f ? clamp01((pax * bax + pay * bay) / denom) : 0.0f;
    return std::hypot(pax - bax * h, pay - bay * h) - r;
}

inline float sdTri(float px, float py, float ax, float ay, float bx, float by, float cx, float cy) {
    float e0x = bx - ax, e0y = by - ay;
    float e1x = cx - bx, e1y = cy - by;
    float e2x = ax - cx, e2y = ay - cy;
    float v0x = px - ax, v0y = py - ay;
    float v1x = px - bx, v1y = py - by;
    float v2x = px - cx, v2y = py - cy;

    auto dot2 = [](float x, float y) { return x * x + y * y; };
    auto proj = [&](float vx, float vy, float ex, float ey) {
        float t = clamp01((vx * ex + vy * ey) / std::max(1e-6f, dot2(ex, ey)));
        return dot2(vx - ex * t, vy - ey * t);
    };
    float d2 = std::min({proj(v0x, v0y, e0x, e0y), proj(v1x, v1y, e1x, e1y), proj(v2x, v2y, e2x, e2y)});
    float s = (e0x * e2y - e0y * e2x >= 0.0f) ? 1.0f : -1.0f;
    float c0 = s * (v0x * e0y - v0y * e0x);
    float c1 = s * (v1x * e1y - v1y * e1x);
    float c2 = s * (v2x * e2y - v2y * e2x);
    float sign = (c0 > 0.0f && c1 > 0.0f && c2 > 0.0f) ? -1.0f : 1.0f;
    return sign * std::sqrt(std::max(0.0f, d2));
}

inline float sdStar4(float x, float y, float cx, float cy, float r) {
    float ax = std::fabs(x - cx) / std::max(1e-4f, r);
    float ay = std::fabs(y - cy) / std::max(1e-4f, r);
    float d = std::pow(std::pow(ax, 0.55f) + std::pow(ay, 0.55f), 1.0f / 0.55f) - 1.0f;
    return d * r * 0.55f;
}

// Evaluates normalized signed distance (in [-1, 1] icon coordinate space) for `name` (without "sf:" prefix).
inline float evalSymbolSDF(const std::string& name, float x, float y) {
    const float stroke = 0.085f;
    if (name == "minus") return sdBox(x,y,0,0,.62f,.11f,.09f);
    if (name == "info.circle") {
        float ring=std::fabs(sdCircle(x,y,0,0,.71f))-.065f;
        return std::min({ring,sdCircle(x,y,0,-.31f,.075f),sdSeg(x,y,0,-.05f,0,.36f,.065f)});
    }
    if (name == "exclamationmark.triangle") {
        float triangle=std::fabs(sdTri(x,y,0,-.78f,-.77f,.62f,.77f,.62f))-.065f;
        return std::min({triangle,sdSeg(x,y,0,-.28f,0,.14f,.085f),sdCircle(x,y,0,.36f,.075f)});
    }
    if (name == "shield.fill" || name == "shield.lefthalf.filled") {
        float half = std::fabs(x);
        float top = -.63f-.11f*std::max(0.f,1.f-half*1.55f);
        float bottom = .775f - .8f * half * half - .24f * half;
        const float shield = std::max({half-.69f, top-y, y-bottom});
        if (name == "shield.lefthalf.filled") {
            const float outline = std::fabs(shield + .065f) - .065f;
            return std::min(outline, std::max(shield, x));
        }
        return shield;
    }
    if (name == "appearance") {
        float r = std::hypot(x,y);
        float disk = std::max(r-.71f, std::min(std::max(-x,.28f-r),std::max(x,r-.28f)));
        return std::min(disk,std::fabs(r-.66f)-.052f);
    }
    if (name == "gear") {
        float r = std::hypot(x,y);
        float spokes = 1.f;
        for (int i=0; i<3; ++i) {
            float a = i * 2.0943951f;
            spokes = std::min(spokes, sdSeg(x,y,0,0,.56f*std::cos(a),.56f*std::sin(a),.047f));
        }
        float teeth = std::max(std::fabs(r-.64f)-.094f, .57f-std::cos(20*std::atan2(y,x)));
        return std::min({std::fabs(r-.56f)-.064f,teeth,spokes});
    }
    if (name == "file.sheet") {
        return std::max(sdBox(x,y,0,0,.562f,.74f,.058f), (x-y-.88f)*.7071f);
    }
    if (name == "file.fold") {
        return sdTri(x,y,.15f,-.728f,.15f,-.333f,.545f,-.333f);
    }
    if (name == "file.edit") {
        float outer = std::fabs(sdBox(x,y,0,0,.306f,.306f,.03f))-.023f;
        float inner = std::fabs(sdBox(x,y,0,0,.19f,.19f,.01f))-.021f;
        float slash = sdSeg(x,y,-.286f,.288f,.34f,-.307f,.025f);
        return std::min(slash,std::max(std::min(outer,inner),.095f-std::fabs(x+y)));
    }
    if (name == "eye.slash") {
        float eye = std::max(sdCircle(x,y,0,.42f,.95f),sdCircle(x,y,0,-.42f,.95f));
        float lid = std::min(std::fabs(eye)-.065f,std::fabs(sdCircle(x,y,0,0,.23f))-.068f);
        return std::min(std::max(lid,.17f-std::fabs(x-y)),sdSeg(x,y,-.69f,-.69f,.69f,.69f,.068f));
    }
    if (name == "plus.app") {
        float box = std::fabs(sdBox(x,y,0,0,.68f,.68f,.22f))-.069f;
        return std::min({box,sdSeg(x,y,0,-.34f,0,.34f,.07f),sdSeg(x,y,-.34f,0,.34f,0,.07f)});
    }
    if (name == "bell") {
        float cap = sdCircle(x,y,0,-.19f,.47f);
        float body = sdBox(x,y,0,.10f,.47f,.34f,.05f);
        float base = sdBox(x,y,0,.37f,.61f,.09f,.08f);
        return std::min({std::fabs(std::min({cap,body,base}))-.058f,
            sdCircle(x,y,0,-.68f,.096f),sdCircle(x,y,0,.65f,.109f)});
    }
    if (name == "doc.text.magnifyingglass") {
        float doc = std::fabs(sdBox(x,y,-.09f,-.08f,.53f,.67f,.12f))-.055f;
        float lines = sdSeg(x,std::fabs(y+.34f),-.4f,.10f,.18f,.10f,.055f);
        float lens = sdCircle(x,y,.27f,.26f,.30f);
        return std::min({std::max(doc,.15f-lens),lines,std::fabs(lens)-.061f,
                         sdSeg(x,y,.47f,.47f,.77f,.77f,.07f)});
    }
    if (name == "wrench") {
        float jaw = sdCircle(x,y,.36f,-.36f,.32f);
        float mouth = sdSeg(x,y,.36f,-.36f,.75f,-.75f,.135f);
        float handle = sdSeg(x,y,-.55f,.55f,.18f,-.18f,.145f);
        return std::fabs(std::max(std::min(jaw,handle),-mouth))-.052f;
    }
    if (name == "wave.circle") {
        float edge = std::fabs(std::hypot(x,y) - .70f) - .071f;
        float wave = std::fabs(y - .12f - .11f * std::sin(4.35f*x)) - .075f;
        return std::min(edge, std::max(wave, std::fabs(x)-.66f));
    }
    if (name == "gearshape" || name == "gearshape.fill") {
        float radius = std::hypot(x,y);
        float outer = .65f+.085f*std::cos(10*std::atan2(y,x));
        if (name == "gearshape.fill") return std::max(radius-outer,.22f-radius);
        return std::min(std::fabs(radius-outer)-.07f,std::fabs(radius-.26f)-.075f);
    }
    if (name == "gearshape.2") {
        float big = .65f * evalSymbolSDF("gearshape", (x+.24f)/.65f, (y+.22f)/.65f);
        float minorGear = .48f * evalSymbolSDF("gearshape", (x-.37f)/.48f, (y-.34f)/.48f);
        return std::min(big, minorGear);
    }
    if (name == "lock") {
        float body = std::fabs(sdBox(x,y,0,.23f,.56f,.43f,.13f))-.065f;
        float shackle = std::fabs(sdCircle(x,y,0,-.20f,.36f))-.065f;
        shackle = std::max(shackle,y+.16f);
        float sides = std::min(sdSeg(x,y,-.36f,-.20f,-.36f,-.18f,.065f),
                               sdSeg(x,y,.36f,-.20f,.36f,-.18f,.065f));
        return std::min({body,shackle,sides,sdCircle(x,y,0,.23f,.095f)});
    }
    if (name == "rectangle.and.pencil.and.ellipsis") {
        float box = std::fabs(sdBox(x,y,-.16f,.11f,.65f,.43f,.12f))-.058f;
        float pen = sdSeg(x,y,.18f,.07f,.76f,-.51f,.092f);
        box = std::max(box,.17f-std::fabs(x+y-.25f));
        return std::min({box,pen,sdCircle(x,y,-.55f,.14f,.055f),
                         sdCircle(x,y,-.29f,.14f,.055f),sdCircle(x,y,-.03f,.14f,.055f)});
    }
    if (name == "hand.raised" || name == "hand.raised.fill") {
        float palm = sdBox(x,y,.07f,.31f,.42f,.35f,.18f);
        float index = sdBox(x,y,-.21f,-.27f,.11f,.43f,.10f);
        float middle = sdBox(x,y,.02f,-.34f,.11f,.44f,.10f);
        float ring = sdBox(x,y,.25f,-.25f,.11f,.43f,.10f);
        float pinky = sdBox(x,y,.47f,-.02f,.11f,.31f,.10f);
        float thumb = sdSeg(x,y,-.58f,.02f,-.28f,.35f,.12f);
        const float hand = std::min({palm,index,middle,ring,pinky,thumb});
        return name == "hand.raised.fill" ? hand : std::fabs(hand)-.048f;
    }
    if (name == "puzzlepiece.extension" || name == "puzzlepiece.extension.fill") {
        float piece = sdBox(x,y,-.08f,.09f,.53f,.56f,.09f);
        piece = std::min(piece,sdCircle(x,y,-.09f,-.53f,.21f));
        piece = std::min(piece,sdCircle(x,y,.49f,.08f,.22f));
        piece = std::max(piece,-sdCircle(x,y,-.61f,.10f,.20f));
        return name == "puzzlepiece.extension.fill" ? piece : std::fabs(piece)-.065f;
    }
    if (name == "wrench.and.screwdriver") {
        float wrench = .85f*evalSymbolSDF("wrench",x/.85f,y/.85f);
        float handle = sdSeg(x,y,.26f,.26f,.65f,.65f,.15f);
        float shaft = sdSeg(x,y,-.65f,-.65f,.29f,.29f,.065f);
        float tool = std::min(handle,shaft);
        return std::min(wrench,std::max(tool,.14f-std::fabs(x+y)));
    }
    if (name == "plus.magnifyingglass") {
        return std::min({evalSymbolSDF("magnifyingglass",x,y),
                         sdSeg(x,y,-.34f,-.14f,.06f,-.14f,.05f),
                         sdSeg(x,y,-.14f,-.34f,-.14f,.06f,.05f)});
    }
    if (name == "globe") {
        float outer=std::fabs(sdCircle(x,y,0,0,.74f))-.055f;
        float longitude=std::fabs(sdCircle(x*2,y,0,0,.74f))-.069f;
        float lines=std::min(std::fabs(x),std::fabs(std::fabs(y)-.23f))-.047f;
        return std::min({outer,longitude,std::max(lines,sdCircle(x,y,0,0,.71f))});
    }
    if (name == "magnifyingglass") {
        float ring = std::fabs(sdCircle(x, y, -0.14f, -0.14f, 0.44f)) - stroke;
        float handle = sdSeg(x, y, 0.19f, 0.19f, 0.66f, 0.66f, stroke * 1.05f);
        return std::min(ring, handle);
    }
    if (name == "sidebar.left") {
        float frame = std::fabs(sdBox(x, y, 0.0f, 0.0f, 0.78f, 0.60f, 0.16f)) - stroke * 0.90f;
        float div   = sdSeg(x, y, -0.24f, -0.56f, -0.24f, 0.56f, stroke * 0.85f);
        float l1    = sdSeg(x, y, -0.58f, -0.26f, -0.42f, -0.26f, stroke * 0.65f);
        float l2    = sdSeg(x, y, -0.58f,  0.00f, -0.42f,  0.00f, stroke * 0.65f);
        float l3    = sdSeg(x, y, -0.58f,  0.26f, -0.42f,  0.26f, stroke * 0.65f);
        return std::min({frame, div, l1, l2, l3});
    }
    if (name == "sun.max.fill" || name == "sun.max") {
        float core = (name == "sun.max.fill")
            ? sdCircle(x, y, 0.0f, 0.0f, 0.36f)
            : (std::fabs(sdCircle(x, y, 0.0f, 0.0f, 0.34f)) - stroke * 0.85f);
        float d = core;
        for (int i = 0; i < 8; ++i) {
            float a = i * 3.14159265f * 0.25f;
            float ca = std::cos(a), sa = std::sin(a);
            d = std::min(d, sdSeg(x, y, ca * 0.54f, sa * 0.54f, ca * 0.74f, sa * 0.74f, stroke * 0.82f));
        }
        return d;
    }
    if (name == "moon.fill" || name == "moon.stars.fill") {
        float c1 = sdCircle(x, y, 0.02f, 0.02f, 0.62f);
        float c2 = sdCircle(x, y, 0.34f, -0.24f, 0.52f);
        float d = std::max(c1, -c2);
        if (name == "moon.stars.fill") {
            d = std::min(d, sdStar4(x, y, 0.44f, -0.42f, 0.24f));
            d = std::min(d, sdStar4(x, y, 0.64f, -0.06f, 0.15f));
        }
        return d;
    }
    if (name == "cloud.sun.fill") {
        float sun = sdCircle(x, y, -0.24f, -0.26f, 0.28f);
        float c1  = sdCircle(x, y, -0.24f,  0.22f, 0.28f);
        float c2  = sdCircle(x, y,  0.14f,  0.10f, 0.36f);
        float c3  = sdCircle(x, y,  0.44f,  0.24f, 0.24f);
        float base = sdBox(x, y, 0.10f, 0.30f, 0.46f, 0.20f, 0.12f);
        return std::min({sun, c1, c2, c3, base});
    }
    if (name == "sparkles") {
        float s1 = sdStar4(x, y, -0.14f, 0.06f, 0.58f);
        float s2 = sdStar4(x, y,  0.46f, -0.44f, 0.28f);
        float s3 = sdStar4(x, y,  0.46f,  0.46f, 0.20f);
        return std::min({s1, s2, s3});
    }
    if (name == "wand.and.stars") {
        float wand = sdSeg(x, y, -0.62f, 0.62f, 0.36f, -0.36f, 0.10f);
        float s1   = sdStar4(x, y, 0.46f, -0.48f, 0.26f);
        float s2   = sdStar4(x, y, -0.28f, -0.44f, 0.19f);
        float s3   = sdStar4(x, y, 0.50f, 0.24f, 0.18f);
        return std::min({wand, s1, s2, s3});
    }
    if (name == "bolt" || name == "bolt.fill") {
        float t1 = sdTri(x, y, 0.12f, -0.78f, -0.48f, 0.06f, 0.10f, 0.06f);
        float t2 = sdTri(x, y, -0.12f, 0.78f, 0.48f, -0.06f, -0.10f, -0.06f);
        float shape = std::min(t1, t2);
        return (name == "bolt") ? (std::fabs(shape) - stroke * 0.85f) : shape;
    }
    if (name == "heart.fill") {
        float ax = std::fabs(x);
        float c  = sdCircle(ax, y, 0.30f, -0.22f, 0.34f);
        float t  = sdTri(ax, y, 0.0f, -0.16f, 0.62f, -0.12f, 0.0f, 0.68f);
        return std::min(c, t);
    }
    if (name == "clock" || name == "clock.fill") {
        const float disc = sdCircle(x, y, 0.0f, 0.0f, 0.68f);
        float ring = std::fabs(disc) - stroke * 0.90f;
        float h1   = sdSeg(x, y, 0.0f, 0.0f, 0.0f, -0.36f, stroke * 0.82f);
        float h2   = sdSeg(x, y, 0.0f, 0.0f, 0.28f, 0.16f, stroke * 0.82f);
        if (name == "clock.fill") return std::max(disc,-std::min(h1,h2));
        return std::min({ring, h1, h2});
    }
    if (name == "slider.horizontal.3") {
        float l1 = sdSeg(x, y, -0.68f, -0.44f, 0.68f, -0.44f, stroke * 0.75f);
        float l2 = sdSeg(x, y, -0.68f,  0.00f, 0.68f,  0.00f, stroke * 0.75f);
        float l3 = sdSeg(x, y, -0.68f,  0.44f, 0.68f,  0.44f, stroke * 0.75f);
        float k1 = sdCircle(x, y, -0.22f, -0.44f, 0.15f);
        float k2 = sdCircle(x, y,  0.26f,  0.00f, 0.15f);
        float k3 = sdCircle(x, y, -0.10f,  0.44f, 0.15f);
        return std::min({l1, l2, l3, k1, k2, k3});
    }
    if (name == "square.stack.3d.up") {
        auto diamondStroke = [&](float cy, float sx, float sy) {
            float e1 = sdSeg(x, y, 0.0f, cy - sy,  sx, cy, stroke * 0.72f);
            float e2 = sdSeg(x, y,  sx, cy, 0.0f, cy + sy, stroke * 0.72f);
            float e3 = sdSeg(x, y, 0.0f, cy + sy, -sx, cy, stroke * 0.72f);
            float e4 = sdSeg(x, y, -sx, cy, 0.0f, cy - sy, stroke * 0.72f);
            return std::min({e1, e2, e3, e4});
        };
        float top = diamondStroke(-0.30f, 0.64f, 0.30f);
        float mid1 = sdSeg(x, y, -0.62f, 0.04f, 0.0f, 0.34f, stroke * 0.72f);
        float mid2 = sdSeg(x, y,  0.62f, 0.04f, 0.0f, 0.34f, stroke * 0.72f);
        float bot1 = sdSeg(x, y, -0.62f, 0.32f, 0.0f, 0.62f, stroke * 0.72f);
        float bot2 = sdSeg(x, y,  0.62f, 0.32f, 0.0f, 0.62f, stroke * 0.72f);
        return std::min({top, mid1, mid2, bot1, bot2});
    }
    if (name == "rectangle.on.rectangle") {
        float front = std::fabs(sdBox(x, y, 0.14f, 0.14f, 0.54f, 0.42f, 0.12f)) - stroke * 0.85f;
        float back  = std::fabs(sdBox(x, y, -0.18f, -0.18f, 0.50f, 0.38f, 0.12f)) - stroke * 0.85f;
        float mask  = sdBox(x, y, 0.14f, 0.14f, 0.50f, 0.38f, 0.10f);
        return std::min(front, std::max(back, -mask));
    }
    if (name == "chevron.up.chevron.down") {
        float u1 = sdSeg(x, y, -0.38f, -0.18f, 0.0f, -0.54f, stroke * 0.90f);
        float u2 = sdSeg(x, y,  0.38f, -0.18f, 0.0f, -0.54f, stroke * 0.90f);
        float d1 = sdSeg(x, y, -0.38f,  0.18f, 0.0f,  0.54f, stroke * 0.90f);
        float d2 = sdSeg(x, y,  0.38f,  0.18f, 0.0f,  0.54f, stroke * 0.90f);
        return std::min({u1, u2, d1, d2});
    }
    if (name == "chevron.down" || name == "chevron.left" || name == "chevron.right") {
        float u = x, v = y;
        if (name == "chevron.left") {
            u = y;
            v = -x;
        } else if (name == "chevron.right") {
            u = y;
            v = x;
        }
        return std::min(sdSeg(u, v, -0.50f, -0.25f, 0.0f, 0.25f, stroke),
                        sdSeg(u, v,  0.50f, -0.25f, 0.0f, 0.25f, stroke));
    }
    if (name == "arrow.down.circle" || name == "play.circle" || name == "pause.circle") {
        float ring = std::fabs(sdCircle(x, y, 0.0f, 0.0f, 0.73f)) - stroke * 0.92f;
        if (name == "arrow.down.circle") {
            float shaft = sdSeg(x, y, 0.0f, -0.40f, 0.0f, 0.40f, stroke);
            float left = sdSeg(x, y, -0.30f, 0.08f, 0.0f, 0.40f, stroke);
            float right = sdSeg(x, y, 0.30f, 0.08f, 0.0f, 0.40f, stroke);
            return std::min({ring, shaft, left, right});
        }
        if (name == "play.circle") {
            float triangle = sdTri(x, y, -0.23f, -0.36f, -0.23f, 0.36f, 0.38f, 0.0f);
            return std::min(ring, triangle - 0.025f);
        }
        float left = sdBox(x, y, -0.15f, 0.0f, 0.085f, 0.34f, 0.035f);
        float right = sdBox(x, y, 0.15f, 0.0f, 0.085f, 0.34f, 0.035f);
        return std::min({ring, left, right});
    }
    if (name == "square.and.arrow.up") {
        float frame = std::fabs(sdBox(x, y, 0.0f, 0.23f, 0.54f, 0.49f, 0.13f)) - stroke;
        float opening = sdBox(x, y, 0.0f, -0.26f, 0.24f, 0.18f);
        float shaft = sdSeg(x, y, 0.0f, 0.20f, 0.0f, -0.78f, stroke);
        float left = sdSeg(x, y, -0.29f, -0.49f, 0.0f, -0.78f, stroke);
        float right = sdSeg(x, y, 0.29f, -0.49f, 0.0f, -0.78f, stroke);
        return std::min({std::max(frame, -opening), shaft, left, right});
    }
    if (name == "square.on.square") {
        float front = std::fabs(sdBox(x, y, 0.18f, 0.18f, 0.49f, 0.49f, 0.12f)) - stroke;
        float back = std::fabs(sdBox(x, y, -0.18f, -0.18f, 0.49f, 0.49f, 0.12f)) - stroke;
        float mask = sdBox(x, y, 0.18f, 0.18f, 0.49f, 0.49f, 0.12f);
        return std::min(front, std::max(back, -mask));
    }
    if (name == "line.3.horizontal.decrease") {
        float top = sdSeg(x, y, -0.69f, -0.40f, 0.69f, -0.40f, stroke);
        float middle = sdSeg(x, y, -0.47f, 0.0f, 0.47f, 0.0f, stroke);
        float bottom = sdSeg(x, y, -0.23f, 0.40f, 0.23f, 0.40f, stroke);
        return std::min({top, middle, bottom});
    }
    if (name == "arrow.clockwise") {
        // The open circular stroke ends at the upper right, with a bent arrowhead.
        const float radius = 0.58f;
        const float endX = radius * 0.8660254f;
        const float endY = -radius * 0.5f;
        float angle = std::atan2(y, x);
        float arc = std::fabs(sdCircle(x, y, 0.0f, 0.0f, radius)) - stroke;
        if (angle > -0.5235988f && angle < 0.5235988f) {
            arc = std::min(sdCircle(x, y, endX, -endY, stroke),
                           sdCircle(x, y, endX, endY, stroke));
        }
        float horizontal = sdSeg(x, y, endX, endY, endX - 0.31f, endY, stroke);
        float vertical = sdSeg(x, y, endX, endY, endX, endY - 0.34f, stroke);
        return std::min({arc, horizontal, vertical});
    }
    if (name == "xmark.circle.fill") {
        float disc = sdCircle(x, y, 0.0f, 0.0f, 0.73f);
        float a = sdSeg(x, y, -0.25f, -0.25f, 0.25f, 0.25f, stroke * 0.88f);
        float b = sdSeg(x, y, 0.25f, -0.25f, -0.25f, 0.25f, stroke * 0.88f);
        return std::max(disc, -std::min(a, b));
    }
    if (name == "doc.fill") {
        float body = sdBox(x, y, 0.0f, 0.0f, 0.53f, 0.73f, 0.12f);
        float cornerClip = (-y + x - 0.83f) * 0.70710678f;
        float foldGap = sdBox(x, y, 0.37f, -0.56f, 0.23f, 0.24f, 0.055f);
        float fold = sdTri(x, y, 0.17f, -0.70f, 0.17f, -0.38f, 0.49f, -0.38f);
        return std::min(std::max({body, cornerClip, -foldGap}), fold);
    }
    if (name == "star" || name == "star.fill") {
        float d = 2.0f;
        bool inside = false;
        for (int i = 0; i < 10; ++i) {
            float angleA = i * 0.62831853f - 1.57079633f;
            float angleB = (i + 1) * 0.62831853f - 1.57079633f;
            float radiusA = i % 2 == 0 ? 0.75f : 0.35f;
            float radiusB = i % 2 == 0 ? 0.35f : 0.75f;
            const float ax=std::cos(angleA)*radiusA, ay=std::sin(angleA)*radiusA;
            const float bx=std::cos(angleB)*radiusB, by=std::sin(angleB)*radiusB;
            d = std::min(d,sdSeg(x,y,ax,ay,bx,by,0.f));
            if ((ay > y) != (by > y) && x < ax + (bx-ax)*(y-ay)/(by-ay)) inside = !inside;
        }
        if (name == "star.fill") return inside ? -d : d;
        return d-stroke;
    }
    if (name == "arrow.up.left.and.arrow.down.right" ||
        name == "arrow.up.backward.and.arrow.down.forward") {
        float upperX = -std::fabs(x);
        float upperY = x <= 0.0f ? y : -y;
        float shaft = sdSeg(upperX, upperY, -0.14f, -0.14f, -0.62f, -0.62f, stroke);
        float horizontal = sdSeg(upperX, upperY, -0.62f, -0.62f, -0.24f, -0.62f, stroke);
        float vertical = sdSeg(upperX, upperY, -0.62f, -0.62f, -0.62f, -0.24f, stroke);
        return std::min({shaft, horizontal, vertical});
    }
    if (name == "play.fill") {
        return sdTri(x, y, -0.40f, -0.56f, -0.40f, 0.56f, 0.58f, 0.0f) - 0.04f;
    }
    if (name == "pause.fill") {
        float b1 = sdBox(x, y, -0.28f, 0.0f, 0.14f, 0.54f, 0.06f);
        float b2 = sdBox(x, y,  0.28f, 0.0f, 0.14f, 0.54f, 0.06f);
        return std::min(b1, b2);
    }
    if (name == "backward.fill") {
        float t1 = sdTri(x, y,  0.02f, -0.48f,  0.02f, 0.48f, -0.68f, 0.0f) - 0.02f;
        float t2 = sdTri(x, y,  0.68f, -0.48f,  0.68f, 0.48f, -0.02f, 0.0f) - 0.02f;
        return std::min(t1, t2);
    }
    if (name == "forward.fill") {
        float t1 = sdTri(x, y, -0.68f, -0.48f, -0.68f, 0.48f,  0.02f, 0.0f) - 0.02f;
        float t2 = sdTri(x, y, -0.02f, -0.48f, -0.02f, 0.48f,  0.68f, 0.0f) - 0.02f;
        return std::min(t1, t2);
    }
    if (name == "circle.lefthalf.filled") {
        float ring = std::fabs(sdCircle(x, y, 0.0f, 0.0f, 0.66f)) - stroke * 0.92f;
        float left = std::max(sdCircle(x, y, 0.0f, 0.0f, 0.66f), x);
        return std::min(ring, left);
    }
    if (name == "drop.fill") {
        float c = sdCircle(x, y, 0.0f, 0.22f, 0.44f);
        float t = sdTri(x, y, 0.0f, -0.74f, -0.42f, 0.12f, 0.42f, 0.12f);
        return std::min(c, t);
    }
    if (name == "diamond") {
        float d = (std::fabs(x) + std::fabs(y)) * 0.70710678f - 0.54f;
        return std::fabs(d) - stroke * 0.92f;
    }
    if (name == "xmark") {
        return std::min(sdSeg(x, y, -0.48f, -0.48f, 0.48f, 0.48f, stroke),
                        sdSeg(x, y,  0.48f, -0.48f, -0.48f, 0.48f, stroke));
    }
    if (name == "checkmark") {
        return std::min(sdSeg(x, y, -0.52f, 0.04f, -0.14f, 0.44f, stroke * 1.1f),
                        sdSeg(x, y, -0.14f, 0.44f,  0.56f, -0.42f, stroke * 1.1f));
    }
    if (name == "plus") {
        return std::min(sdSeg(x, y, -0.54f, 0.0f, 0.54f, 0.0f, stroke),
                        sdSeg(x, y, 0.0f, -0.54f, 0.0f, 0.54f, stroke));
    }
    if (name == "chevron.backward") return evalSymbolSDF("chevron.left", x, y);
    if (name == "chevron.up") return evalSymbolSDF("chevron.down", x, -y);
    if (name == "chevron.right.2") {
        return std::min(evalSymbolSDF("chevron.right", (x + .28f) * 1.35f, y * 1.35f),
                        evalSymbolSDF("chevron.right", (x - .28f) * 1.35f, y * 1.35f)) / 1.35f;
    }
    if (name == "ellipsis") {
        return std::min({sdCircle(x,y,-.48f,0,.105f), sdCircle(x,y,0,0,.105f),
                         sdCircle(x,y,.48f,0,.105f)});
    }
    if (name == "arrow.down") {
        return std::min({sdSeg(x,y,0,-.68f,0,.68f,stroke),
                         sdSeg(x,y,-.40f,.28f,0,.68f,stroke),
                         sdSeg(x,y,.40f,.28f,0,.68f,stroke)});
    }
    if (name == "arrow.down.circle.fill" || name == "checkmark.circle.fill" ||
        name == "exclamationmark.circle.fill" || name == "eye.slash.circle.fill") {
        const float disk = sdCircle(x,y,0,0,.76f);
        float mark;
        if (name == "exclamationmark.circle.fill") {
            mark = std::min(sdSeg(x,y,0,-.38f,0,.12f,.09f), sdCircle(x,y,0,.38f,.09f));
        } else {
            const char* glyph = name == "arrow.down.circle.fill" ? "arrow.down" :
                                name == "checkmark.circle.fill" ? "checkmark" : "eye.slash";
            mark = evalSymbolSDF(glyph,x/.66f,y/.66f) * .66f - .035f;
        }
        return std::max(disk,-mark);
    }
    if (name == "checkmark.shield.fill" || name == "lock.shield.fill" ||
        name == "exclamationmark.shield.fill" || name == "shield.slash.fill") {
        const float shield = evalSymbolSDF("shield.fill",x,y);
        float mark;
        if (name == "exclamationmark.shield.fill") {
            mark = std::min(sdSeg(x,y,0,-.42f,0,.04f,.09f),sdCircle(x,y,0,.27f,.09f));
        } else if (name == "shield.slash.fill") {
            mark = sdSeg(x,y,-.65f,-.65f,.65f,.65f,.11f);
        } else {
            const char* glyph = name == "checkmark.shield.fill" ? "checkmark" : "lock";
            mark = evalSymbolSDF(glyph,x/.66f,(y+.09f)/.66f) * .66f - .035f;
        }
        return std::max(shield,-mark);
    }
    if (name == "book") {
        const float left = sdBox(x,y,-.36f,0,.35f,.57f,.08f);
        const float right = sdBox(x,y,.36f,0,.35f,.57f,.08f);
        return std::min(std::fabs(left),std::fabs(right))-.065f;
    }
    if (name == "video.fill") {
        return std::min(sdBox(x,y,-.22f,0,.48f,.43f,.10f),
                        sdTri(x,y,.22f,0,.73f,-.39f,.73f,.39f));
    }
    if (name == "mic.fill") {
        return std::min({sdBox(x,y,0,-.22f,.24f,.49f,.23f),
            std::max(std::fabs(sdCircle(x,y,0,-.04f,.45f))-.065f,-y-.06f),
            sdSeg(x,y,0,.40f,0,.70f,.065f),sdSeg(x,y,-.30f,.70f,.30f,.70f,.065f)});
    }
    if (name == "location.fill") {
        return sdTri(x,y,-.68f,-.15f,.72f,-.72f,.10f,.73f);
    }
    if (name == "eyeglasses") {
        const float lenses = std::fabs(sdCircle(std::fabs(x),y,.37f,.12f,.30f))-.065f;
        return std::min(lenses,sdSeg(x,y,-.10f,.06f,.10f,.06f,.065f));
    }
    if (name == "safari") {
        const float ring = std::fabs(sdCircle(x,y,0,0,.73f))-.065f;
        const float needle = std::min(sdTri(x,y,.44f,-.44f,-.20f,.04f,-.04f,.20f),
                                      sdTri(x,y,-.44f,.44f,.20f,-.04f,.04f,-.20f));
        return std::min(ring,needle);
    }
    if (name == "link") {
        const float u = (x-y)*.70710678f, v=(x+y)*.70710678f;
        const float a=std::fabs(sdBox(u,v,-.37f,0,.40f,.23f,.23f))-.065f;
        const float b=std::fabs(sdBox(u,v,.37f,0,.40f,.23f,.23f))-.065f;
        return std::min({a,b,sdSeg(u,v,-.20f,0,.20f,0,.065f)});
    }
    if (name == "speaker.slash.fill" || name == "speaker.wave.2.fill") {
        const float body = sdBox(x,y,-.54f,0,.17f,.25f,.04f);
        const float cone = sdTri(x,y,-.48f,0,.02f,-.57f,.02f,.57f);
        float shape = std::min(body,cone);
        if (name == "speaker.slash.fill") {
            return std::min(std::max(shape,.16f-std::fabs(x+y)),
                            sdSeg(x,y,-.68f,.68f,.68f,-.68f,.065f));
        }
        for (float radius : {.36f,.64f}) {
            const float arc = std::fabs(sdCircle(x,y,.02f,0,radius))-.06f;
            shape = std::min(shape,std::max(arc,.06f-x));
        }
        return shape;
    }
    if (name == "printer") {
        float tray = std::fabs(sdBox(x,y,0,.33f,.40f,.36f,.045f))-.055f;
        float top = std::fabs(sdBox(x,y,0,-.43f,.40f,.25f,.04f))-.055f;
        float body = std::fabs(sdBox(x,y,0,-.035f,.68f,.32f,.12f))-.065f;
        return std::min({tray,top,body,sdCircle(x,y,.48f,-.11f,.07f)});
    }
    if (name == "person.crop.circle") {
        const float edge = std::fabs(sdCircle(x,y,0,0,.74f))-.065f;
        const float head = sdCircle(x,y,0,-.22f,.25f);
        const float shoulders = std::max(sdCircle(x,y,0,.63f,.48f),sdCircle(x,y,0,0,.68f));
        return std::min({edge,head,shoulders});
    }
    if (name == "photo") {
        const float box = std::fabs(sdBox(x,y,0,0,.69f,.55f,.10f))-.06f;
        return std::min({box,sdCircle(x,y,-.32f,-.23f,.10f),
            sdTri(x,y,-.57f,.40f,-.18f,-.04f,.20f,.40f),
            sdTri(x,y,-.08f,.40f,.28f,-.17f,.57f,.40f)});
    }
    if (name == "laptopcomputer") {
        const float screen=std::fabs(sdBox(x,y,0,-.12f,.61f,.43f,.07f))-.065f;
        const float base=sdBox(x,y,0,.46f,.79f,.07f,.05f);
        return std::min(screen,base);
    }
    if (name == "return" || name == "arrow.uturn.backward") {
        return std::min({sdSeg(x,y,.61f,-.49f,.61f,.24f,.075f),
            sdSeg(x,y,.61f,.24f,-.61f,.24f,.075f),
            sdSeg(x,y,-.61f,.24f,-.25f,-.12f,.075f),
            sdSeg(x,y,-.61f,.24f,-.25f,.60f,.075f)});
    }
    if (name == "hammer.fill" || name == "paintbrush.fill") {
        const float u=(x+y)*.70710678f, v=(x-y)*.70710678f;
        const float handle=sdBox(u,v,0,-.20f,.11f,.52f,.10f);
        const float head = name == "hammer.fill" ? sdBox(u,v,0,.40f,.43f,.20f,.08f)
                                                : sdBox(u,v,0,.40f,.26f,.29f,.09f);
        return std::min(handle,head);
    }
    if (name == "bell.badge.fill") {
        return std::min(evalSymbolSDF("bell",x,y),sdCircle(x,y,.48f,-.48f,.20f));
    }
    if (name == "exclamationmark.triangle.fill") {
        const float triangle=sdTri(x,y,0,-.78f,-.77f,.62f,.77f,.62f);
        return std::max(triangle,-std::min(sdSeg(x,y,0,-.31f,0,.15f,.09f),sdCircle(x,y,0,.39f,.09f)));
    }
    if (name == "square.stack.fill" || name == "square.stack" || name == "doc.on.doc")
        return evalSymbolSDF("square.on.square",x,y);
    if (name == "macwindow.on.rectangle" || name == "rectangle.stack")
        return evalSymbolSDF("rectangle.on.rectangle",x,y);
    if (name == "fireworks") return evalSymbolSDF("sparkles",x,y);
    if (name == "eye.slash.fill") return evalSymbolSDF("eye.slash",x,y)-.025f;
    // Generic clean geometric fallback
    return std::fabs(sdCircle(x, y, 0.0f, 0.0f, 0.56f)) - stroke;
}

// Rasterizes an `sf:*` icon into an R8 alpha bitmap (`outW x outH` pixels).
inline void rasterizeSymbol(const std::string& sfName, float sizePt, float scale,
                            std::vector<uint8_t>& outAlpha, int& outW, int& outH,
                            bool matchNativeMetrics = false) {
    int side = std::max(12, (int)std::ceil(sizePt * 1.32f * scale));
    float centerX = 0.0f, centerY = 0.0f;
    float strokeInset = 0.f;
    float invHalf = 2.0f / (float)side;
    if (matchNativeMetrics && sizePt > 0.f && scale > 0.f) {
        // Measured regular-weight native symbol ink extents relative to point size.
        // Match the toolbar symbol's optical size while preserving the analytic artwork.
        struct Metric { const char* name; float width, height; };
        static constexpr Metric metrics[] = {
            {"sidebar.left", 1.156f, .906f}, {"chevron.down", .844f, .469f},
            {"chevron.left", .469f, .844f}, {"chevron.right", .469f, .844f},
            {"shield.lefthalf.filled", .813f, .969f}, {"arrow.down.circle", 1.f, 1.f},
            {"square.and.arrow.up", .875f, 1.094f}, {"plus", .813f, .813f},
            {"square.on.square", 1.031f, 1.031f}, {"line.3.horizontal.decrease", 1.f, .594f},
            {"arrow.clockwise", .875f, 1.031f}, {"xmark", .781f, .781f},
            {"magnifyingglass", .938f, .969f}
        };
        for (const auto& metric : metrics) {
            if (sfName != metric.name) continue;
            float minX = 1.f, minY = 1.f, maxX = -1.f, maxY = -1.f;
            constexpr int resolution = 64;
            for (int y = 0; y < resolution; ++y) {
                for (int x = 0; x < resolution; ++x) {
                    const float px = (x + .5f) * 2.f / resolution - 1.f;
                    const float py = (y + .5f) * 2.f / resolution - 1.f;
                    if (evalSymbolSDF(sfName, px, py) > 0.f) continue;
                    minX = std::min(minX, px); maxX = std::max(maxX, px);
                    minY = std::min(minY, py); maxY = std::max(maxY, py);
                }
            }
            if (maxX > minX && maxY > minY) {
                const float unitsPerPoint = std::max((maxX - minX + 2.f / resolution) / metric.width,
                                                     (maxY - minY + 2.f / resolution) / metric.height) / sizePt;
                side = std::max(12, static_cast<int>(std::ceil((sizePt * std::max(metric.width, metric.height) + 4.f) * scale)));
                // Analytic strokes otherwise appear heavier than native regular
                // symbols at the toolbar's small display sizes.
                invHalf = unitsPerPoint / scale;
                strokeInset = .022f;
                centerX = (minX + maxX) * .5f;
                centerY = (minY + maxY) * .5f;
            }
            break;
        }
    }
    outW = side;
    outH = side;
    outAlpha.assign((size_t)side * side, 0);
    float aa = 1.6f * invHalf;
    for (int py = 0; py < side; ++py) {
        float y = (py + 0.5f - side * .5f) * invHalf + centerY;
        for (int px = 0; px < side; ++px) {
            float x = (px + 0.5f - side * .5f) * invHalf + centerX;
            float d = evalSymbolSDF(sfName, x, y) + strokeInset;
            float cov = 1.0f - smoothstep(-aa * 0.5f, aa * 0.5f, d);
            outAlpha[(size_t)py * side + px] = (uint8_t)std::clamp(cov * 255.0f + 0.5f, 0.0f, 255.0f);
        }
    }
}

} // namespace sficons
} // namespace lg
