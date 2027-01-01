// clang++ -std=c++20 -Imacsteam-app/.build/checkouts/LiquidGlassCPP/src macsteam-app/GlassChrome/Tests/glass_navigation.cpp -o /tmp/glass-navigation
#include "../Navigation.hpp"
#include "../Segment.hpp"
#include "../Contrast.hpp"
#include "../PosterAction.hpp"
#include <cassert>
using namespace macsteam;
int main() {
    for(char glyph : {'+', '-', ' '}) {
        ElementContext ctx;
        ctx.windowActive = true;
        ctx.showButtonFocusRings = false;
        ctx.vpW = ctx.vpH = 68;
        GlassButton button;
        button.frame = {8,8,52,52};
        button.input({InputEvent::MouseDown,34,34});
        button.input({InputEvent::MouseMove,86,41});
        for(int frame=0; frame<36; ++frame) {
            if(frame==16)button.input({InputEvent::MouseUp,34,34});
            button.tick(1.f/60,false);
            DrawList out;
            button.draw(ctx,out);
            const auto &shape=out.glassMain.at(0).shapes[0];
            if(frame==12)assert(shape.cx>34 && shape.stretchX>shape.stretchY);
            drawPosterAction(ctx,out,glyph);
            const size_t strokes=glyph=='+' ? 2 : glyph=='-' ? 1 : 0;
            assert(out.uiMainRects.size()==2*strokes);
            for(size_t i=0;i<strokes;++i){
                auto &shadow=out.uiMainRects[i];
                auto &r=out.uiMainRects[strokes+i];
                assert(shadow.x==r.x && shadow.y==r.y && shadow.w==r.w && shadow.h==r.h);
                assert(shadow.shadowColor.w>0 && r.shadowColor.w==0 && r.fillColor.w==1);
                assert(std::abs(r.x+r.w/2-shape.cx)<.001f);
                assert(std::abs(r.y+r.h/2-shape.cy)<.001f);
                assert(std::abs(r.w-(i ? 4.5f : 28.5f)*shape.scale*shape.stretchX)<.001f);
                assert(std::abs(r.h-(i ? 28.5f : 4.5f)*shape.scale*shape.stretchY)<.001f);
            }
        }
    }

    Contrast ink;
    ink.sample({},8,8,14,true);
    assert(ink.light && !ink.initialized);
    std::array<uint8_t,32*16*4> pixels{};
    auto sample=[&](int value){
        pixels.fill(value);
        for(size_t i=3;i<pixels.size();i+=4)pixels[i]=255;
        ink.sample(lg::Image::fromPixels(32,16,pixels),8,8,14,false);
    };
    sample(0);
    assert(ink.light && !ink.busy);
    sample(125);
    assert(ink.light && ink.busy);
    sample(255);
    assert(!ink.light && !ink.busy);
    sample(125);
    assert(!ink.light && ink.busy);
    // Retina 2x sampling + white-glass tint lifts dark midtones toward light luminance.
    Contrast retinaInk;
    std::array<uint8_t,64*32*4> retinaPixels{};
    retinaPixels.fill(90);
    for(size_t i=3;i<retinaPixels.size();i+=4)retinaPixels[i]=255;
    auto retinaImg=lg::Image::fromPixels(64,32,retinaPixels);
    retinaInk.sample(retinaImg,16,8,14,false,2.f,0.16f);
    assert(retinaInk.light);
    Contrast tintedInk;
    tintedInk.sample(retinaImg,16,8,14,true,2.f,0.42f);
    assert(!tintedInk.light);

    // Top-strip crop equivalence for toolbar controls (y in 16..52pt at 1.5x scale).
    {
        constexpr int fullW = 480, fullH = 240, stripH = 84; // 56pt * 1.5x = 84px
        std::vector<uint8_t> fullBuf(fullW * fullH * 4);
        for (int y = 0; y < fullH; ++y) {
            for (int x = 0; x < fullW; ++x) {
                size_t idx = size_t(y * fullW + x) * 4;
                fullBuf[idx + 0] = uint8_t((x * 13 + y * 7) & 255);
                fullBuf[idx + 1] = uint8_t((x * 5 + y * 19) & 255);
                fullBuf[idx + 2] = uint8_t((x * 23 + y * 3) & 255);
                fullBuf[idx + 3] = 255;
            }
        }
        auto fullImg = lg::Image::fromPixels(fullW, fullH, fullBuf);
        auto stripImg = lg::Image::fromPixels(fullW, stripH,
            std::span<const uint8_t>(fullBuf.data(), size_t(fullW * stripH * 4)));
        Contrast fullContrast, stripContrast;
        fullContrast.sample(fullImg, 36.f, 16.f, 36.f, false, 1.5f, 0.16f);
        stripContrast.sample(stripImg, 36.f, 16.f, 36.f, false, 1.5f, 0.16f);
        assert(fullContrast.light == stripContrast.light && fullContrast.busy == stripContrast.busy);
    }

    Navigation nav;
    nav.arrange({10,10,184,460},nav.Apps);
    int calls=0;
    for(int i:{nav.Apps,nav.Cloud,nav.Steam,nav.Settings})nav.items[i].onSelect=[&]{++calls;};
    auto send=[&](InputEvent::Type type,int row){
        auto p=nav.layout.rows[row].center();
        return nav.input({type,p.x,p.y});
    };
    assert(!send(InputEvent::MouseDown,0));
    send(InputEvent::MouseDown,nav.Apps);
    auto start=nav.y;
    send(InputEvent::MouseMove,nav.Steam);
    for(int step=0;step<20;step++)nav.tick(1.f/120,false);
    assert(nav.y>start && nav.lift>.75f && nav.selected==nav.Apps && !calls);
    // Releasing outside while dragging lands on the last previewed row (Steam).
    nav.input({InputEvent::MouseUp,404,181});
    for(int i=0;i<120;i++)nav.tick(1.f/120,false);
    assert(nav.selected==nav.Steam && nav.lift==0 && calls==1);
    // Return to Apps cleanly for subsequent checks.
    send(InputEvent::MouseDown,nav.Apps);
    send(InputEvent::MouseUp,nav.Apps);
    nav.tick(.01f,true);
    calls=0;
    assert(nav.selected==nav.Apps && nav.y==start);
    for(auto signal:{InputEvent::FocusLost,InputEvent::Cancel}){
        send(InputEvent::MouseDown,nav.Settings);
        nav.input(InputEvent::signal(signal));
        send(InputEvent::MouseUp,nav.Settings);
        assert(!calls && nav.selected==nav.Apps);
    }
    send(InputEvent::MouseDown,nav.Apps);
    send(InputEvent::MouseMove,nav.Settings);
    send(InputEvent::MouseUp,nav.Settings);
    send(InputEvent::MouseUp,nav.Settings);
    assert(calls==1 && nav.selected==nav.Settings);
    send(InputEvent::MouseDown,nav.Apps);
    assert(nav.y!=start);
    nav.tick(.016f,false);
    assert(nav.y>start && nav.y<nav.layout.rows[nav.Settings].y);
    send(InputEvent::MouseUp,nav.Apps);
    nav.tick(.01f,true);
    assert(calls==2 && nav.y==start);
    // Flat sidebar: 4 selectable rows (Apps, Cloud Saves, Steam, Settings), no nested children.
    for(bool dark:{false,true})for(auto surface:{lg::Rect{10,10,184,460},lg::Rect{10,10,184,646},lg::Rect{10,10,256,740}}){
        for(int current:{nav.Apps,nav.Cloud,nav.Steam,nav.Settings}){
            Navigation sidebar;
            sidebar.arrange(surface,current);
            sidebar.tick(.016f,true);
            assert(sidebar.layout.maxScroll==0);
            assert(sidebar.selected==current);
            assert(sidebar.items[nav.Cloud].label=="Cloud Saves" && sidebarSelectable(sidebar.items[nav.Cloud]));
            ElementContext ctx;
            ctx.darkMode=dark;
            ctx.windowActive=true;
            ctx.mouse={-10,-10};
            DrawList idle;
            sidebar.draw(ctx,idle,9,Vec4::hex(0x007aff));
            assert(idle.glassOverlay.size()==1 && idle.glassTopLens.empty());
            int selectableCount=0;
            for(size_t i=0;i<sidebar.items.size();++i){
                if(!sidebarSelectable(sidebar.items[i])) continue;
                ++selectableCount;
                assert(sidebar.items[i].indentLevel==0);
                auto r=sidebar.layout.rows[i];
                assert(r.bottom()<=sidebar.layout.viewport.bottom());
                for(float x:{r.x+2,r.center().x,r.right()-8}){
                    DrawList moved;
                    ctx.mouse={x,r.center().y};
                    sidebar.input({InputEvent::MouseMove,ctx.mouse.x,ctx.mouse.y});
                    sidebar.draw(ctx,moved,9,Vec4::hex(0x007aff));
                    assert(moved.texts==idle.texts);
                    assert(moved.uiOverlayRects.size()==idle.uiOverlayRects.size());
                    assert(moved.glassOverlay.size()==1 && moved.glassTopLens.empty());
                    auto &glass=moved.glassOverlay.front();
                    assert(glass.hoverAmount==0 && glass.hdrHoverShine==0 && glass.pressAmount==0);
                    assert(glass.pointerX==idle.glassOverlay.front().pointerX);
                    assert(glass.pointerY==idle.glassOverlay.front().pointerY);
                }
            }
            assert(selectableCount==4);
            auto point=sidebar.layout.rows[nav.Cloud].center();
            ctx.mouse=point;
            ctx.pointerDown=true;
            sidebar.input({InputEvent::MouseDown,point.x,point.y});
            sidebar.tick(.016f,true);
            DrawList held;
            sidebar.draw(ctx,held,9,Vec4::hex(0x007aff));
            assert(held.glassTopLens.size()==1 && held.glassTopLens.front().pressAmount==1);
            sidebar.input({InputEvent::MouseUp,-10,-10});
            sidebar.tick(.016f,true);
            assert(sidebar.lift==0);
            if(current==nav.Cloud) assert(sidebar.action==-1);
            else assert(sidebar.action==Navigation::rowAction+nav.Cloud);
        }
    }
    // 3-segment Cloud Saves toolbar pill works across all three segments and smoothly ramps track HDR on drag.
    {
        Segment cloudTab;
        cloudTab.control.frame={200,16,246,36};
        ElementContext hdrCtx;
        hdrCtx.windowActive=true;
        hdrCtx.darkMode=false;
        hdrCtx.displayHeadroom=2.0f;
        DrawList d;
        cloudTab.draw(hdrCtx,d,cloudTab.control.frame,{"Overview","Saves","Settings"},0,1.f/120,false,false);
        assert(d.glassOverlay.back().pressAmount==0.f);
        assert(d.uiOverlayRects.back().fillColor.w>0.9f && d.uiOverlayRects.back().borderWidth>0.f);
        cloudTab.input({InputEvent::MouseDown,240,34});
        float prevPress=0.f;
        for(int step=0;step<24;++step){
            d.clear();
            cloudTab.draw(hdrCtx,d,cloudTab.control.frame,{"Overview","Saves","Settings"},0,1.f/120,false,false);
            const auto &track=d.glassOverlay.back();
            assert(track.pressAmount>=prevPress-0.001f);
            prevPress=track.pressAmount;
        }
        assert(prevPress>0.5f && d.glassOverlay.back().hdrPressShine>0.2f && d.glassOverlay.back().hdrMaxHeadroom>1.4f);
        assert(cloudTab.input({InputEvent::MouseUp,323,34})==1 && cloudTab.control.value()==1);
        cloudTab.input({InputEvent::MouseDown,323,34});
        assert(cloudTab.input({InputEvent::MouseUp,420,34})==2 && cloudTab.control.value()==2);
        cloudTab.input({InputEvent::MouseDown,420,34});
        assert(cloudTab.input({InputEvent::MouseUp,220,34})==0 && cloudTab.control.value()==0);
    }
    for(float width:{126.f,146.f}){
        Segment tab;
        tab.control.frame={10,16,width,36};
        tab.control.labels={"A","B"};
        DrawList initial;
        tab.draw({},initial,tab.control.frame,{"A","B"},0,1.f/120,false,false);
        tab.input({InputEvent::MouseDown,35,34});
        tab.input({InputEvent::MouseMove,10+width/2,34});
        assert(tab.control.state().pressed && std::abs(tab.position.target-.5f)<.001f);
        DrawList frame;
        for(int i=0;i<300;++i) {
            frame.clear();
            tab.draw({},frame,tab.control.frame,{"A","B"},0,1.f/120,false,false);
        }
        assert(!tab.moving() && tab.control.state().pressed);
        tab.input({InputEvent::MouseMove,width,34});
        assert(tab.moving());
        tab.input({InputEvent::Cancel});
        assert(!tab.control.state().pressed && tab.position.target==0);
        tab.input({InputEvent::MouseDown,35,34});
        assert(tab.input({InputEvent::MouseUp,width,34})==1);
        tab.input({InputEvent::MouseDown,35,34});
        assert(tab.input({InputEvent::MouseUp,35,66})==-1 && tab.control.value()==1);
        tab.input({InputEvent::MouseDown,width,34});
        assert(tab.input({InputEvent::MouseMove,35,66})==-1 && tab.position.target==0);
        assert(tab.input({InputEvent::MouseUp,35,66})==0 && tab.control.value()==0);
        tab.input({InputEvent::MouseDown,35,34});
        tab.input({InputEvent::MouseMove,width+50,4});
        assert(tab.input({InputEvent::MouseUp,width+50,4})==1);
    }

    Switch toggle;
    toggle.frame={8,5,54,24};
    toggle.animated=true;
    toggle.continuous=false;
    assert(!toggle.needsAnimation());
    int changes=0;
    toggle.onChange=[&](bool){++changes;};
    toggle.input({InputEvent::MouseDown,12,16});
    assert(toggle.needsAnimation());
    toggle.input({InputEvent::MouseMove,53,16});
    assert(toggle.value() && toggle.state().pressed && changes==0);
    toggle.input({InputEvent::FocusLost});
    assert(!toggle.value() && !toggle.state().pressed && changes==0);
    toggle.input({InputEvent::MouseDown,12,16});
    toggle.input({InputEvent::MouseMove,53,16});
    toggle.input({InputEvent::MouseUp,53,16});
    assert(toggle.value() && changes==1);
    for(int i=0;i<180;i++)toggle.tick(1.f/120.f);
    assert(!toggle.needsAnimation());

    GlassButton button;
    button.frame={10,10,44,38};
    assert(!button.needsAnimation());
    button.config.onClick=[&]{++changes;};
    button.input({InputEvent::MouseDown,22,20});
    button.tick(1.f/120.f);
    assert(button.state().pressed && button.needsAnimation());
    button.input({InputEvent::MouseMove,90,20});
    assert(!button.state().pressed);
    button.input({InputEvent::MouseMove,20,20});
    assert(button.state().pressed);
    button.input({InputEvent::MouseUp,20,20});
    assert(changes==2 && !button.state().pressed);
    button.input({InputEvent::MouseMove,-10,-10});
    for(int i=0;i<180;i++)button.tick(1.f/120.f);
    assert(!button.needsAnimation());
}
