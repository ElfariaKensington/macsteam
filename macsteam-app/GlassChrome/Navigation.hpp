#pragma once
#include "platform.hpp"
#include "elements.hpp"

namespace macsteam {
using namespace lg;
struct Navigation {
    enum Page { Apps=1, Steam=4, Settings=5 };
    SidebarConfig config;
    SidebarLayout layout;
    std::vector<SidebarItem> items{6};
    int selected=Apps, held=-1, preview=-1;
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
                item.style.fontSize=14;
                item.style.iconSize=16;
                item.style.iconGap=8;
                item.style.fontWeight=FontWeight::Medium;
                item.style.selectedFontWeight=FontWeight::Semibold;
                item.style.selectedLabelColor=Vec4::hex(0x007aff);
                item.style.selectedIconColor=item.style.selectedLabelColor;
            }
        };
        row(0,"Library","",20);
        row(Apps,"Apps","square.grid.2x2",34);
        row(2,"","",20);
        row(3,"macSteam","",20);
        row(Steam,"Steam","wrench.and.screwdriver",34);
        row(Settings,"Settings","gearshape",34);
        config.selection.mode=SidebarSelectionConfig::Mode::LiquidGlassBubble;
        config.selection.cornerRadius=-1;
        config.selection.tintFollowsBubble=true;
        config.selection.pressColor=Vec4{};
    }
    void arrange(lg::Rect surface) {
        SidebarMetrics metrics;
        metrics.floating=true;
        metrics.top=48;
        metrics.bottom=72;
        metrics.inset=8;
        layout=layoutSidebar(surface,items,config,metrics);
        if(y<0)glide.snap(y=layout.rows[selected].y);
    }
    void cancel() { held=preview=-1; dragging=false; }
    bool input(const InputEvent& e) {
        using E=InputEvent;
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
            preview=hit;
            glide.snap(y=std::clamp(e.y-offset,layout.rows[Apps].y,layout.rows[Settings].y));
        }
        if(e.type==E::MouseUp) {
            cancel();
            if(hit>=0 && hit!=selected) {
                selected=hit;
                activateSidebarItem(items[hit]);
            }
        }
        return true;
    }
    void tick(float dt,bool reduce) {
        if(!dragging){
            glide.target=layout.rows[held>=0?held:selected].y;
            if(reduce)glide.snap(glide.target);
            else glide.step(dt);
            // Stop at subpixel precision, before float rounding stalls the spring.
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
        for(int index:{Apps,Steam,Settings}){
            items[index].style.selectedLabelColor=accent;
            items[index].style.selectedIconColor=accent;
        }
        auto tc=themeFor(ctx);
        items[Apps].badge=std::to_string(count);
        items[Apps].style.badgeBgColor=Vec4{};
        items[0].style.labelColor=items[3].style.labelColor=tc.textSecondary;
        SidebarState state;
        state.selected=preview<0?selected:preview;
        state.pressed=preview;
        state.lift=lift;
        auto frame=layout.rows[state.selected];
        frame.y=y;
        state.selectionFrame=frame;
        drawSidebarContent(ctx,out,tc,layout,items,config,state);
    }
};
}
