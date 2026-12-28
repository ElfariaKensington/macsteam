#pragma once
#include "platform.hpp"
#include "elements.hpp"

namespace macsteam {
using namespace lg;
struct Navigation {
    // Row numbers include section labels and match CloudSection in Swift.
    enum Page { Apps=1, Cloud=2, Games, Backups, Sync, Pins, Transfers, Steam=10, Settings=11 };
    static constexpr int rowAction=100, toggleCloud=90;
    SidebarConfig config;
    SidebarLayout layout;
    std::vector<SidebarItem> items{Settings+1};
    int selected=Apps, held=-1, preview=-1, action=-1;
    float y=-1, offset=0, lift=0, origin=0;
    Spring1D glide, bubble;
    bool dragging=false, disclosureHeld=false, disclosureInside=false, expanded=false;

    static bool child(int i) {return i>=Games && i<=Transfers;}
    Navigation() {
        auto row=[&](int index, std::string title, std::string symbol, float height) {
            auto &item=items[index];
            item.label=title;
            item.isSectionHeader=symbol.empty();
            item.style.height=height;
            if (!symbol.empty()) {
                item.sfIcon="sf:"+symbol;
                item.indentLevel=child(index)?1:0;
                item.style.indentWidth=17;
                item.style.fontSize=child(index)?13:14;
                item.style.iconSize=child(index)?14:16;
                item.style.iconGap=child(index)?7:8;
                item.style.fontWeight=child(index)?FontWeight::Regular:FontWeight::Medium;
                item.style.selectedFontWeight=FontWeight::Semibold;
            }
        };
        row(0,"Library","",20);
        row(Apps,"Apps","square.grid.2x2",34);
        row(Cloud,"Cloud Saves","icloud.circle",34);
        row(Games,"Game Saves","gamecontroller.circle",30);
        row(Backups,"Backups","clock.arrow.circlepath",30);
        row(Sync,"Sync Settings","slider.horizontal.3",30);
        row(Pins,"Manifest Pins","pin",30);
        row(Transfers,"Transfers","arrow.left.arrow.right",30);
        row(8,"","",20);
        row(9,"macSteam","",20);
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
    void arrange(lg::Rect surface,int page,float reveal,bool open) {
        SidebarMetrics metrics;
        metrics.floating=true;
        metrics.top=48;
        metrics.bottom=72;
        metrics.inset=8;
        expanded=open;
        // The smallest supported window still fits every destination above
        // the footer. Reveal each item at its own baseline, without scaling text.
        const float available=surface.h-metrics.top-metrics.bottom-4*34-2*20-items.size()*metrics.spacing;
        const float gap=clampf(available-5*30,6,20);
        const float childHeight=clampf(std::floor((available-gap)/5),24,30);
        items[8].style.height=20+(gap-20)*reveal;
        for(int i=Games;i<=Transfers;i++){
            const float h=clampf((5*reveal-(i-Games))*childHeight,0,childHeight);
            items[i].hidden=h<1;
            items[i].style.height=h;
            items[i].selectable=open && h>=childHeight-.5f;
        }
        layout=layoutSidebar(surface,items,config,metrics);
        selected=child(page) && !items[page].selectable?Cloud:page;
        if(held>=0 && !sidebarSelectable(items[held]))cancel();
        if(y<0)glide.snap(y=layout.rows[selected].y);
    }
    lg::Rect disclosure() const {
        const auto &row=layout.rows[Cloud];
        return {row.right()-30,row.y,30,row.h};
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
    void cancel() { held=preview=-1; dragging=disclosureHeld=disclosureInside=false; }
    bool input(const InputEvent& e) {
        using E=InputEvent;
        action=-1;
        if(e.type==E::Cancel || e.type==E::FocusLost ||
           (e.type==E::KeyDown && e.keyCode==KeyCode::Escape)) {
            bool captured=held>=0 || disclosureHeld;
            cancel();
            return captured;
        }
        int hit=layout.hitTest({e.x,e.y},items);
        const bool onArrow=hit==Cloud && disclosure().contains({e.x,e.y});
        if(e.type==E::MouseDown && onArrow){
            disclosureHeld=disclosureInside=true;
            return true;
        }
        if(disclosureHeld){
            disclosureInside=onArrow;
            if(e.type==E::MouseUp){
                if(onArrow)action=toggleCloud;
                cancel();
            }
            return true;
        }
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
            if(target>=0 && (target!=selected || target==Cloud || child(target))) {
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
        items[0].style.labelColor=items[9].style.labelColor=tc.textSecondary;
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
        auto arrow=disclosure().center();
        auto color=disclosureInside?tc.textPrimary:state.selected==Cloud?accent:tc.textSecondary;
        putTextCmd(ctx,out,expanded?"sf:chevron.down":"sf:chevron.right",arrow.x,arrow.y,
                   disclosureInside?10:11,FontWeight::Semibold,color,1,2);
    }
};
}
