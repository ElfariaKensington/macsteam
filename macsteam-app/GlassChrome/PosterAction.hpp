#pragma once
#include "platform.hpp"
#include "elements.hpp"

namespace macsteam {
// Use the same spring sample as the glass shader, including drag and recoil.
inline void drawPosterAction(const lg::ElementContext &ctx, lg::DrawList &out, char glyph) {
    if ((glyph != '+' && glyph != '-') || out.glassMain.empty() || !out.glassMain.back().shapeCount) return;
    const auto &shape = out.glassMain.back().shapes[0];
    auto stroke = [&](float width, float height, bool shadow) {
        width *= shape.scale * shape.stretchX;
        height *= shape.scale * shape.stretchY;
        lg::Rect rect{shape.cx - width/2, shape.cy - height/2, width, height};
        out.uiMainRects.push_back(makeRectCmd(ctx, rect, std::min(width, height)/2,
            shadow ? lg::Vec4{} : lg::Vec4::hex(0xffffff), {}, 0,
            shadow ? lg::Vec4::rgba(0,0,0,.45f) : lg::Vec4{}, shadow ? 4 : 0));
    };
    // Paint both shadows first so the second stroke never darkens the first.
    for (bool shadow : {true, false}) {
        stroke(28.5f, 4.5f, shadow);
        if (glyph == '+') stroke(4.5f, 28.5f, shadow);
    }
}
}
