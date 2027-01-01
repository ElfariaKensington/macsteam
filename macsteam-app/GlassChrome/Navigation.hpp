#pragma once
#include "platform.hpp"
#include "elements.hpp"

namespace macsteam {
using namespace lg;
struct Navigation {
    // Row numbers include section labels and spacers.
    enum Page { Apps=1, Cloud=2, Steam=5, Settings=6 };
    static constexpr int rowAction=100;
    SidebarConfig config;
    SidebarLayout layout;
    std::vector<SidebarItem> items{Settings+1};
    int selected=Apps, held=-1, preview=-1, action=-1;
    float y=-1, offset=0, lift=0, origin=0;
    Spring1D glide, bubble;
    bool dragging=false;

    Navigation() {
        auto row=[&](int index, std::string title, std::string symbol, float height) {
            auto &item=items[index];
            item.label=title;
            item.isSectionHeader=symbol.empty();
            item.style.height=height;
            if (!symbol.empty()) {
                item.sfIcon="sf:"+symbol;
                item.indentLevel=0;
                item.style.fontSize=14;
                item.style.iconSize=16;
                item.style.iconGap=8;
                item.style.fontWeight=FontWeight::Medium;
                item.style.selectedFontWeight=FontWeight::Semibold;
            }
        };
        row(0,"Library","",20);
        row(Apps,"Apps","square.grid.2x2",34);
        row(Cloud,"Cloud Saves","icloud.circle",34);
        row(3,"","",20);
        row(4,"macSteam","",20);
        row(Steam,"Steam","wrench.and.screwdriver",34);
        row(Settings,"Settings","gearshape",34);
        config.selection.mode=SidebarSelectionConfig::Mode::LiquidGlassBubble;
        config.selection.cornerRadius=-1;
        config.selection.tintFollowsBubble=true;
        config.selection.pressColor=Vec4{};
        config.selection.hoverColor=Vec4{};
        config.selection.bubbleGlass.enableHoverHdrShine=false;
        config.surfaceGlass.enableHoverHdrShine=false;
    }
    void arrange(lg::Rect surface,int page) {
        SidebarMetrics metrics;
        metrics.floating=true;
        metrics.top=48;
        metrics.bottom=72;
        metrics.inset=8;
        layout=layoutSidebar(surface,items,config,metrics);
        selected=(page>=0 && size_t(page)<items.size() && sidebarSelectable(items[page]))?page:Apps;
        if(held>=0 && !sidebarSelectable(items[held]))cancel();
        if(y<0)glide.snap(y=layout.rows[selected].y);
    }
    int nearestRow(float bubbleY) const {
        const int ref = preview >= 0 ? preview : selected;
        const float halfH = (ref >= 0 && size_t(ref) < layout.rows.size() && layout.rows[ref].h > 0)
            ? layout.rows[ref].h * .5f : 17.f;
        const float centerY = bubbleY + halfH;
        int best = -1;
        float bestDist = 1e9f;
        for (size_t i = 0; i < std::min(items.size(), layout.rows.size()); ++i) {
            const auto &r = layout.rows[i];
            if (r.h <= 0 || !sidebarSelectable(items[i])) continue;
            const float d = std::abs(centerY - r.center().y);
            if (d < bestDist) { bestDist = d; best = int(i); }
        }
        return best;
    }
    void cancel() { held=preview=-1; dragging=false; }
    bool input(const InputEvent& e) {
        using E=InputEvent;
        action=-1;
        if(e.type==E::Cancel || e.type==E::FocusLost ||
           (e.type==E::KeyDown && e.keyCode==KeyCode::Escape)) {
            bool captured=held>=0;
            cancel();
            return captured;
        }
        int hit=layout.hitTest({e.x,e.y},items);
        if(e.type==E::MouseDown && hit>=0) {
            held=preview=hit;
            offset=e.y-layout.rows[hit].y;
            origin=e.y;
            return true;
        }
        if(held<0) return false;
        if(e.type==E::MouseMove) {
            if(!dragging && std::abs(e.y-origin)<3)return true;
            dragging=true;
            glide.snap(y=std::clamp(e.y-offset,layout.rows[Apps].y,layout.rows[Settings].y));
            if(hit>=0) {
                preview=hit;
            } else {
                const int near=nearestRow(y);
                if(near>=0) preview=near;
            }
        }
        if(e.type==E::MouseUp) {
            // Match LiquidGlassCPP's sidebar bubble: releasing outside lands on
            // the last/nearest row under the bubble instead of snapping back.
            const int target=dragging ? (hit>=0 ? hit : preview) : held;
            cancel();
            if(target>=0 && target!=selected) {
                selected=target;
                action=rowAction+target;
                activateSidebarItem(items[target]);
            }
        }
        return true;
    }
    void tick(float dt,bool reduce) {
        if(!dragging){
            glide.target=layout.rows[held>=0?held:selected].y;
            if(reduce)glide.snap(glide.target);
            else glide.step(dt);
            if(std::abs(glide.value-glide.target)<.01f && std::abs(glide.velocity)<.15f)
                glide.snap(glide.target);
            y=glide.value;
        }
        if(reduce)bubble.snap(held>=0);
        else stepLensBubbleSpring(bubble,held>=0,dt);
        if(std::abs(bubble.value-bubble.target)<.001f && std::abs(bubble.velocity)<.02f)
            bubble.snap(bubble.target);
        lift=clampf(bubble.value,0,1);
    }
    void draw(ElementContext &ctx,DrawList &out,int count,Vec4 accent) {
        for(auto &item:items){
            item.style.selectedLabelColor=accent;
            item.style.selectedIconColor=accent;
        }
        auto tc=themeFor(ctx);
        items[Apps].badge=std::to_string(count);
        items[Apps].style.badgeBgColor=Vec4{};
        items[0].style.labelColor=items[4].style.labelColor=tc.textSecondary;
        SidebarState state;
        state.selected=preview<0?selected:preview;
        state.pressed=preview;
        state.lift=lift;
        auto frame=layout.rows[state.selected];
        frame.y=y;
        state.selectionFrame=frame;
        // Only the row renderer uses this context. An idle pointer must
        // never change a row or the selected lens. Keep press and drag input.
        auto rows=ctx;
        if(held<0)rows.mouse={-10000,-10000};
        drawSidebarContent(rows,out,tc,layout,items,config,state);
    }
};
}
