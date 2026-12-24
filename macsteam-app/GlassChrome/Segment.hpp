#pragma once
#include "elements.hpp"

namespace macsteam {
// Same springs and lift layer as the LiquidGlassCPP demo toolbar.
// SegmentedControl owns capture and commits, including outside releases.
struct Segment {
    lg::SegmentedControl control;
    Segment() {
        control.tracksOutside = true;
        control.continuous = false;
    }
    lg::Spring1D position{0,.28f,.72f}, lift{0,.42f,.82f};
    int selection=-1;
    int input(const lg::InputEvent &event) {
        int result=-1;
        control.onCommit=[&](int value){result=value;};
        control.input(event);
        control.onCommit={};
        if(control.state().pressed && (event.type==lg::InputEvent::MouseMove || event.type==lg::InputEvent::MouseDown)){
            auto r=control.frame;
            position.target=lg::clampf((event.x-r.x-4)/std::max(1.f,(r.w-8)/2)-.5f,0,1);
        } else if(!control.state().pressed) position.target=control.value();
        return result;
    }
    bool moving()const{
        return position.moving() || lift.moving() || lift.target!=float(control.state().pressed);
    }
    void draw(lg::ElementContext ctx,lg::DrawList &out,lg::Rect box,
              const std::vector<std::string>& names,int selected,float dt,bool reduced,bool artwork,float reveal=1){
        using namespace lg;
        control.labels=names;
        control.frame=box;
        if(selection!=selected){
            if(selection<0)position.snap(selected);
            control.setValue(selected);
            selection=selected;
        }
        if(!control.state().pressed)position.target=selected;
        if(reduced){position.snap(position.target);lift.snap(control.state().pressed);}
        else {position.step(dt);stepLensBubbleSpring(lift,control.state().pressed,dt);}
        if(reveal<=0)return;
        auto rects=out.uiOverlayRects.size(),texts=out.texts.size();
        drawToolbarSegmented(ctx,out,themeFor(ctx),box,names,selected,position.value,lift.value,true);
        // Keep the active segment pill crisp translucent white instead of gray.
        for(auto i=rects;i<out.uiOverlayRects.size();++i){
            float alpha=out.uiOverlayRects[i].fillColor.w;
            if(alpha>0.001f){
                float liftFade=alpha/(ctx.darkMode?0.14f:0.065f);
                float whiteAlpha=((ctx.darkMode||artwork)?0.16f:0.38f)*clampf(liftFade,0.f,1.f);
                out.uiOverlayRects[i].fillColor=Vec4::rgba(1.f,1.f,1.f,whiteAlpha);
            }
        }
        for(auto i=texts;i<out.texts.size();i++)out.texts[i].weight=FontWeight::Regular;
        auto &track=out.glassOverlay.back();
        if(reveal<1){
            Vec4 clip{box.x,box.y-6,box.w*reveal,box.h+12};
            track.clipRect=clip;
            for(;rects<out.uiOverlayRects.size();++rects)out.uiOverlayRects[rects].clipRect=clip;
            for(;texts<out.texts.size();++texts)out.texts[texts].clipRect=clip;
        }
    }
};
}
