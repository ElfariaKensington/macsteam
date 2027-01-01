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
            const int count=std::max(1,int(control.labels.size()));
            const float segW=std::max(1.f,(r.w-8)/float(count));
            position.target=lg::clampf((event.x-r.x-4)/segW-.5f,0.f,float(count-1));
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
        auto rects=out.uiOverlayRects.size(),texts=out.texts.size(),trackIdx=out.glassOverlay.size();
        drawToolbarSegmented(ctx,out,themeFor(ctx),box,names,selected,position.value,lift.value,true);
        // Style the active segment pill for crisp contrast in both dark/artwork and light modes.
        for(auto i=rects;i<out.uiOverlayRects.size();++i){
            auto &pill=out.uiOverlayRects[i];
            float alpha=pill.fillColor.w;
            if(alpha>0.001f){
                float liftFade=clampf(alpha/(ctx.darkMode?0.14f:0.065f),0.f,1.f);
                if(ctx.darkMode || artwork){
                    pill.fillColor=Vec4::rgba(1.f,1.f,1.f,(ctx.darkMode?0.16f:0.38f)*liftFade);
                }else{
                    pill.fillColor=Vec4::rgba(1.f,1.f,1.f,0.95f*liftFade);
                    pill.borderColor=Vec4::rgba(0.f,0.f,0.f,0.08f*liftFade);
                    pill.borderWidth=0.5f;
                    pill.shadowColor=Vec4::rgba(0.f,0.f,0.f,0.14f*liftFade);
                    pill.shadowBlur=4.f;
                    pill.shadowOffsetY=1.f;
                }
            }
        }
        for(auto i=texts;i<out.texts.size();++i){
            const int idx=int(i-texts);
            out.texts[i].weight=(idx==selected)?FontWeight::Semibold:FontWeight::Regular;
        }
        auto &track=out.glassOverlay[trackIdx];
        // Drive smooth HDR press shine on the underlying ControlPill track as the tab bubble lifts/drags;
        // the LensKnob bubble on top refracts the underlying >1.0 HDR highlight without clipping it.
        const float t=clampf(lift.value,0.f,1.f);
        if(t>0.001f && ctx.windowActive){
            const float ease=t*t*(3.f-2.f*t);
            const int count=std::max(1,int(names.size()));
            const float sw=(box.w-8.f)/float(count);
            const Vec2 bubbleCenter{box.x+4.f+(position.value+.5f)*sw,box.center().y};
            track.pressAmount=ease;
            track.hdrPressShine=ctx.darkMode?0.62f:0.46f;
            track.hdrMaxHeadroom=std::max(track.hdrMaxHeadroom,ctx.darkMode?1.65f:1.52f);
            detail::placeGlassShine(track,bubbleCenter);
        }
        if(reveal<1){
            Vec4 clip{box.x,box.y-6,box.w*reveal,box.h+12};
            track.clipRect=clip;
            for(;rects<out.uiOverlayRects.size();++rects)out.uiOverlayRects[rects].clipRect=clip;
            for(;texts<out.texts.size();++texts)out.texts[texts].clipRect=clip;
        }
    }
};
}
