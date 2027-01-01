#include "Chrome.h"
#include "Navigation.hpp"
#include "Segment.hpp"
#include "Contrast.hpp"
#include "PosterAction.hpp"
#import <AppKit/AppKit.h>
#import <Metal/Metal.h>
#import <QuartzCore/CAMetalLayer.h>
using namespace lg;
using macsteam::Navigation;

// Keep a bounded set of uploads. The renderer samples these on its shared
// queue, so a texture cannot be refilled until its backdrop pass finishes.
struct ArtworkSurface final : NativeImageSurface {
    id<MTLTexture> texture;
    std::atomic<bool> available{true};
    explicit ArtworkSurface(id<MTLTexture> value) : texture(value) {}
    void* metalTexture() const override { return (__bridge void*)texture; }
};

struct ArtworkUploads {
    std::array<std::shared_ptr<ArtworkSurface>,2> slots;
    std::shared_ptr<ArtworkSurface> upload(const uint8_t* data,int width,int height,size_t stride) {
        for(auto& slot:slots) {
            if(slot && !slot->available.load())continue;
            if(!slot || slot->texture.width!=width || slot->texture.height!=height) {
                auto device=(__bridge id<MTLDevice>)sharedMetalDeviceHandle();
                auto desc=[MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatRGBA8Unorm
                                                                          width:width height:height mipmapped:NO];
                desc.usage=MTLTextureUsageShaderRead;
                desc.storageMode=MTLStorageModeShared;
                auto texture=[device newTextureWithDescriptor:desc];
                if(!texture)return {};
                slot=std::make_shared<ArtworkSurface>(texture);
            }
            [slot->texture replaceRegion:MTLRegionMake2D(0,0,width,height) mipmapLevel:0
                              withBytes:data bytesPerRow:stride];
            return slot;
        }
        return {};
    }
};

static Image image(CGImageRef source) {
    if (!source) return {};
    size_t w=CGImageGetWidth(source), h=CGImageGetHeight(source);
    if (!w || !h || w*h>16000000) return {};
    std::vector<uint8_t> pixels(4*w*h);
    auto space=CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
    auto ctx=CGBitmapContextCreate(pixels.data(),w,h,8,w*4,space,kCGImageAlphaPremultipliedLast);
    CGColorSpaceRelease(space);
    if (!ctx) return {};
    CGContextDrawImage(ctx,CGRectMake(0,0,w,h),source);
    CGContextRelease(ctx);
    return Image::fromPixels(int(w),int(h),pixels,PixelFormat::PremultipliedRGBA8);
}

// LiquidGlassCPP Optics lab, preset 2 (Prismatic Crystal).
// Keep each control's own bevel and specular rim. Scale only the optics,
// using pure white tint instead of gray so buttons stay crystal clear.
static void prism(GlassCmdGPU &g,bool dark,bool tinted=false){
    if(!g.shapeCount || g.refractionHeight<=0)return;
    const float size=std::min(g.shapes[0].hx,g.shapes[0].hy);
    const float bevel=4+.78f*36;
    const float fit=std::min(1.f,.84f*size/bevel);
    g.refractionAmount=.86f*64*fit;
    g.blurMix=.03f;
    g.dispersion=.92f*4.5f*fit;
    g.saturation=.5f+.56f*1.7f;
    g.faceWhite=1.f;
    g.maxLuma=1.f;
    g.bleedAmount=-1.f;
    g.faceBlack=.03f*.26f;
    g.rimHighlightAmount=dark?.14f:.36f;
    if(!tinted)g.fillColor=Vec4::rgba(1.f,1.f,1.f,dark?.05f*.65f:.08f);
    g.shadowAlpha=0;
    g.shadowBlur=0;
    g.shadowOffsetY=0;
}

struct WindowChrome {
    Navigation nav;
    Image toolbarStrip, icon;
    ArtworkUploads uploads;
    float stripPtH = 0;
    std::array<macsteam::Contrast,16> ink;
    MSLayout old{};
    int light = -1;
    int hoveredAction = -1;
    bool hoveredSearch = false;
    std::array<GlassButton,9> actions;
    TextEditState search;
    Spring1D searchHover{0,.22f,.85f}, searchPress{0,.16f,.68f}, searchScale{1,.24f,.65f};
    bool searchHeld = false;
    macsteam::Segment tabs, source, cloudTabs;
};

struct PopupChrome {
    PopUpButton picker;
    ContextMenu menu;
};

struct MSChrome {
    MetalRenderer renderer;
    void *layer;
    ElementContext ctx;
    WindowConfig window;
    AppCustomization style;
    Image widgetBackdrop;
    CGImageRef previous = nullptr;
    float widgetW = 0, widgetScale = 0;
    bool initial = true;
    GlassButton button;
    Switch toggle;
    Slider slider;
    Checkbox check;
    TextEditState searchField;
    Spring1D searchHover{0,.22f,.85f}, searchPress{0,.16f,.68f}, searchScale{1,.24f,.65f};
    bool searchHeld = false;
    bool searchHovered = false;
    lg::Rect searchBox{};
    std::unique_ptr<WindowChrome> win;
    std::unique_ptr<PopupChrome> popup;

    WindowChrome& ensureWin() {
        if (!win) win = std::make_unique<WindowChrome>();
        return *win;
    }
    PopupChrome& ensurePopup() {
        if (!popup) popup = std::make_unique<PopupChrome>();
        return *popup;
    }
    ~MSChrome(){if(previous)CGImageRelease(previous);}
};
static float currentDisplayHeadroom() {
    NSScreen *screen = NSApp.keyWindow.screen ?: NSApp.mainWindow.screen ?: NSScreen.mainScreen;
    if (!screen) return 1.0f;
    return std::max(1.0f, float(screen.maximumExtendedDynamicRangeColorComponentValue));
}

MSChrome *msCreate(void *layer){
    auto state=std::make_unique<MSChrome>();
    if (!state->renderer.init(layer,2)) return nullptr;
    state->renderer.setDarkBevel(1.6f,.03f,.03f);
    state->layer=layer;
    state->ctx.displayHeadroom=currentDisplayHeadroom();
    state->ctx.custom=&state->style;
    state->ctx.showButtonFocusRings=false;
    state->ctx.retainInactiveGlass=true;
    state->window.cornerRadius=36;
    auto &lights=state->window.trafficLights;
    lights.spacing=23;
    lights.offsetX=23; lights.offsetY=27;
    return state.release();
}
void msDestroy(MSChrome *state){delete state;}

void msReleaseScratch(MSChrome *state) {
    if(!state)return;
    state->renderer.releaseTransientResources();
    if(state->win)state->win->uploads={};
}

int msInput(MSChrome *s,int type,float x,float y){
    static const InputEvent::Type kinds[]={InputEvent::MouseMove,InputEvent::MouseDown,
                                         InputEvent::MouseUp,InputEvent::Cancel};
    if(!s||type<0||type>3)return -1;
    auto &w=s->ensureWin();
    auto &ctx=s->ctx;
    ctx.mouse={x,y};
    if(type)ctx.pointerDown=type==1;
    const bool overSearch=w.old.apps && lg::Rect{w.old.searchX,16,std::max(0.f,w.old.width-w.old.searchX-16),36}.contains(ctx.mouse);
    if(type==1)w.searchHeld=overSearch;
    if(type==2 || type==3){
        if(w.searchHeld && type==2)w.searchScale.velocity+=2.2f;
        w.searchHeld=false;
    }
    int hit=hitTestTrafficLights(ctx.mouse,s->window.trafficLights);
    if(type==3)w.light=-1;
    if(type==1)w.light=hit;
    if(w.light>=0){
        if(type==2 && std::exchange(w.light,-1)==hit)return hit+10;
        return -1;
    }
    InputEvent event{kinds[type],x,y};
    if(w.old.apps || type==3){
        int tab=w.tabs.input(event);
        if(tab>=0)return 20+tab;
        if(w.old.store || type==3){
            int source=w.source.input(event);
            if(source>=0)return 22+source;
        }
    }
    if(w.old.cloud || type==3){
        int ctab=w.cloudTabs.input(event);
        if(ctab>=0)return 24+ctab;
    }
    int clicked=-1;
    int nowHover=-1;
    for(int i=1;i<=8;i++){
        auto &b=w.actions[i];
        if(b.frame.w>0 && b.frame.contains(ctx.mouse))nowHover=i;
        b.config.onClick=[&]{clicked=30+i;};
        b.input(event);
        b.config.onClick={};
    }
    bool changed=type!=0;
    if(type!=0 || nowHover!=w.hoveredAction || overSearch!=w.hoveredSearch){
        w.hoveredAction=nowHover;
        w.hoveredSearch=overSearch;
        changed=true;
    }
    if((clicked>=31 && clicked<=35) || clicked==38)return clicked;
    auto &nav=w.nav;
    if(!w.old.sidebar||nav.layout.rows.empty())return changed?-1:-2;
    auto beforePreview=nav.preview;
    auto beforeHeld=nav.held;
    bool navHandled=nav.input({kinds[type],x,y});
    if(nav.action>=0)return nav.action;
    if(changed || navHandled || beforePreview!=nav.preview || beforeHeld!=nav.held)return -1;
    return -2;
}
int msMoving(MSChrome *s){
    if(!s || !s->win)return 0;
    auto &w=*s->win;
    auto &nav=w.nav;
    auto springMoving=[](const Spring1D &sp){
        return std::abs(sp.value-sp.target)>.002f || std::abs(sp.velocity)>.02f;
    };
    bool actionsMoving=false;
    for(int i=1;i<=8;++i){
        if(w.actions[i].frame.w>0 && w.actions[i].needsAnimation()){
            actionsMoving=true;
            break;
        }
    }
    const bool searchAnim=w.old.apps && (springMoving(w.searchHover) || springMoving(w.searchPress) || springMoving(w.searchScale));
    return actionsMoving || searchAnim || (w.old.apps && (w.tabs.moving() || w.source.moving())) || (w.old.cloud && w.cloudTabs.moving()) || (w.old.sidebar && !nav.layout.rows.empty() &&
        (nav.lift!=(nav.held>=0?1.f:0.f) || (!nav.dragging && nav.y!=nav.layout.rows[nav.held>=0?nav.held:nav.selected].y)));
}

CGRect msSidebarRow(MSChrome *s,int row){
    if(!s || !s->win) return CGRectZero;
    auto &nav=s->win->nav;
    if(!s->win->old.sidebar || row<0 || size_t(row)>=nav.layout.rows.size())return CGRectZero;
    auto r=nav.layout.rows[row];
    return CGRectMake(r.x,r.y,r.w,r.h);
}

int msSearchInk(MSChrome *s){
    return (s && s->win) ? int(s->win->ink[0].light)+2*int(s->win->ink[0].busy) : 0;
}
void msDraw(MSChrome *s,MSLayout l,CGContextRef art,CGImageRef icon,const char *version,float dt){
    if(!s||l.width<2||l.height<2)return;
    auto &w=s->ensureWin();
    auto &ctx=s->ctx;
    auto &nav=w.nav;
    auto &renderer=s->renderer;
    auto &old=w.old;
    const bool resize=l.width!=old.width||l.height!=old.height||l.scale!=old.scale;
    if(resize)renderer.resize(roundf(l.width*l.scale),roundf(l.height*l.scale),l.scale);
    ctx.vpW=l.width;ctx.vpH=l.height;
    ctx.darkMode=l.dark;ctx.windowActive=l.active;
    ctx.displayHeadroom=currentDisplayHeadroom();
    ctx.time+=dt;
    s->style.theme.accentColor=Vec4{l.accentR,l.accentG,l.accentB,1};
    auto tc=themeFor(ctx);
    DrawList out;
    out.popupFrame={0,0,l.width,l.height};
    if(resize || art || l.dark!=old.dark || l.apps!=old.apps) {
        Image background;
        std::shared_ptr<ArtworkSurface> upload;
        float backgroundHeight = 0;
        if(!l.apps){
            w.toolbarStrip={};
            w.uploads={};
            w.stripPtH=0;
        } else if(art){
            int width=int(CGBitmapContextGetWidth(art)),height=int(CGBitmapContextGetHeight(art));
            auto stride=CGBitmapContextGetBytesPerRow(art);
            const auto *data=static_cast<const uint8_t*>(CGBitmapContextGetData(art));
            const float heroPtH=l.backdropH>1.f?l.backdropH:float(height);
            const float bScale=(height>0 && heroPtH>1.f)?float(height)/heroPtH:1.f;
            const int stripRows=std::min(height,std::max(1,int(std::ceil(52.f*bScale))+4));
            auto stripPixels=std::span(data,stride*stripRows);
            if(w.toolbarStrip.width()==width && w.toolbarStrip.height()==stripRows)
                w.toolbarStrip.update(stripPixels,PixelFormat::PremultipliedRGBA8,stride);
            else
                w.toolbarStrip=Image::fromPixels(width,stripRows,stripPixels,PixelFormat::PremultipliedRGBA8,stride);
            w.stripPtH=bScale>0.f?float(stripRows)/bScale:float(stripRows);
            if(stripRows==height) {
                background=w.toolbarStrip;
                w.uploads={};
            } else {
                upload=w.uploads.upload(data,width,height,stride);
                background=upload ? Image::fromNativeSurface(width,height,upload) :
                    Image::fromPixels(width,height,std::span(data,stride*height),PixelFormat::PremultipliedRGBA8,stride);
            }
            backgroundHeight=heroPtH;
        } else if(w.toolbarStrip){
            background=w.toolbarStrip;
            backgroundHeight=w.stripPtH;
        }
        if(!renderer.setPopupBackdrop(Vec4::hex(l.dark?0x1e1e1e:0xffffff),background,
                                      {0,0,l.width,backgroundHeight}))return;
        // A completion marker on the same queue protects each upload from
        // reuse while the GPU is reading it, without blocking the UI thread.
        if(upload){
            auto queue=(__bridge id<MTLCommandQueue>)sharedMetalCommandQueueHandle();
            auto fence=[queue commandBuffer];
            upload->available.store(false);
            [fence addCompletedHandler:^(id<MTLCommandBuffer>){ upload->available.store(true); }];
            [fence commit];
        }
    }
    const float backdropScale=(w.toolbarStrip && w.stripPtH>1.f)?float(w.toolbarStrip.height())/w.stripPtH:1.f;
    if(l.sidebar!=old.sidebar || l.active!=old.active || l.page!=old.page)nav.cancel();
    if(l.sidebar>3){
        nav.config.surfaceGlass.fillColor=ctx.darkMode?Vec4::rgba(.14,.145,.165,.58):Vec4::rgba(.968,.97,.976,.56);
        nav.config.surfaceGlass.cornerRadius=30;
        nav.config.surfaceGlass.rimHighlightAmount=ctx.darkMode?.08f:.38f;
        nav.config.selection.bubbleGlass.rimHighlightAmount=ctx.darkMode?.10f:.34f;
        nav.config.selection.bubbleGlass.bleedAmount=0.f;
        auto panel=drawSidebarSurface(ctx,out,tc,l.panelWidth-20,l.sidebar/l.panelWidth,true,s->window.cornerRadius,&nav.config);
        nav.arrange(panel,l.page);
        nav.tick(dt,l.reduceMotion);
        auto firstTopLens=out.glassTopLens.size();
        nav.draw(ctx,out,l.count,{l.accentR,l.accentG,l.accentB,1});
        if(nav.lift>0.f){
            const float t=clampf(nav.lift,0.f,1.f);
            for(size_t i=firstTopLens;i<out.glassTopLens.size();++i){
                auto &g=out.glassTopLens[i];
                // Bold Prismatic Crystal rim refraction (8.0pt bevel, 26pt refraction, 3.0 dispersion)
                // that keeps strong meniscus depth on the glass rim while staying clear of the row icon center.
                g.refractionHeight=4.0f+4.0f*t;
                g.refractionAmount=6.0f+20.0f*t;
                g.dispersion=0.8f+2.2f*t;
                g.saturation=1.05f+.40f*t;
                g.rimHighlightAmount=(ctx.darkMode?.34f:.48f)*t;
            }
        }
        float y=panel.bottom()-34;
        out.uiOverlayRects.push_back(makeRectCmd(ctx,{panel.x+14,y-32,panel.w-28,1},0,tc.separator));
        if(!w.icon)w.icon=image(icon);
        out.drawImage(w.icon,{panel.x+10,y-19,38,38},{.layer=ImageLayer::Overlay});
        putTextCmd(ctx,out,"macSteam",panel.x+52,y-8,13,FontWeight::Semibold,tc.textPrimary,0,2);
        putTextCmd(ctx,out,version,panel.x+52,y+8,11,FontWeight::Regular,tc.textSecondary,0,2);
        putTextCmd(ctx,out,"sf:arrow.triangle.2.circlepath",panel.right()-24,y,14,FontWeight::Regular,tc.textSecondary,1,2);
    }
    auto &lights=s->window.trafficLights;
    lights.visible=!l.fullscreen;
    int over=hitTestTrafficLights(ctx.mouse,lights);
    drawTrafficLights(ctx,out,lights,over>=0,w.light==over?over:-1);
    const bool artwork=l.heroH+l.heroY>52 && l.heroH>0;
    for(auto &b:w.actions)b.frame={};
    auto action=[&](int id,lg::Rect box,const char *iconName,float size,bool overlay,bool bright){
        auto &b=w.actions[id];
        b.frame=box;
        b.overlay=overlay;
        b.config.icon=iconName;
        b.config.label.clear();
        b.config.fontWeight=FontWeight::Medium;
        b.imageSize=size;
        b.config.labelColor=bright?Vec4::hex(0xffffff):tc.textPrimary;
        b.config.glass.variant=GlassVariant::Clear;
        b.tick(dt,l.reduceMotion);
        b.draw(ctx,out);
    };
    auto firstSidebarBtn=out.glassOverlay.size();
    if(l.sidebar>96){
        action(8,{l.themeX,18,32,32},ctx.darkMode?"sf:sun.max":"sf:moon",15,true,false);
    }
    auto toggleLabelIdx=out.texts.size();
    action(6,{l.toggleX,18,32,32},"sf:sidebar.left",17,true,false);
    auto endSidebarBtn=out.glassOverlay.size();
    size_t lightCloudTrack=SIZE_MAX;
    auto firstLabel=out.texts.size();
    if(l.apps){
        action(7,{l.addX,16,36,36},"sf:plus",18,true,artwork);
        w.tabs.draw(ctx,out,{l.tabsX,16,l.groupWidth,36},{"Installed","Store"},l.store,dt,l.reduceMotion,artwork);
        float reveal=l.reveal;
        w.source.draw(ctx,out,{l.sourceX,16,l.groupWidth,36},{"Hubcap","Lua"},l.provider,dt,l.reduceMotion,artwork,reveal);
        lg::Rect search{l.searchX,16,std::max(0.f,l.width-l.searchX-16),36};
        bool hover=search.contains(ctx.mouse);
        auto step=[&](Spring1D &spring,float target){
            spring.target=target;
            if(l.reduceMotion)spring.snap(target);
            else spring.step(dt);
        };
        step(w.searchHover,hover);
        step(w.searchPress,w.searchHeld);
        step(w.searchScale,w.searchHeld?1.032f:hover?1.012f:1.f);
        if(w.searchHeld)w.search.pressShine.update(search,ctx.mouse);
        else w.search.pressShine={};
        auto &config=s->style.searchBar;
        config.placeholder.clear();
        config.focusRingWidth=0;
        drawGlassSearchBar(ctx,out,renderer,tc,search,w.search,
                           false,0,"",true,&config,w.searchHover.value,w.searchPress.value,w.searchScale.value);
        if(l.showHint){
            const char *hint=l.width-l.searchX<210?"Search":!l.store?"Search Apps":l.provider?"Search Steam":"Search Hubcap";
            putTextCmd(ctx,out,hint,l.searchX+35,34,14,FontWeight::Regular,tc.textPrimary,0,2);
        }
    }else if(l.cloud){
        putTextCmd(ctx,out,nav.items[Navigation::Cloud].label,l.addX+10,34,
                   16,FontWeight::Semibold,tc.textPrimary,0,2);
        if(!ctx.darkMode)lightCloudTrack=out.glassOverlay.size();
        w.cloudTabs.draw(ctx,out,{l.cloudTabsX,16,l.cloudTabsW,36},{"Overview","Saves","Settings"},l.cloudTab,dt,l.reduceMotion,false);
    }else if(l.page>=0 && size_t(l.page)<nav.items.size()){
        putTextCmd(ctx,out,nav.items[l.page].label,l.addX+10,34,
                   16,FontWeight::Semibold,tc.textPrimary,0,2);
    }
    auto endToolbarLabel=out.texts.size();
    auto firstHeroGlass=out.glassOverlay.size();
    if(l.heroH>0 && l.apps){
        const float y=l.heroY+l.heroH-61;
        const float edge=l.width-28;
        auto heroButton=[&](int id,float x,float width,const char *iconName){
            lg::Rect box{x,y,width,38};
            if(box.bottom()<=0 || y>=l.height)return;
            action(id,box,iconName,14,true,true);
        };
        if(l.arrows){
            heroButton(4,edge-90,44,"sf:chevron.left");
            heroButton(5,edge-42,44,"sf:chevron.right");
        }
        if(l.shortcuts&1)heroButton(1,edge-236,40,"sf:trophy");
        if(l.shortcuts&2)heroButton(2,edge-192,40,"sf:network");
        if(l.shortcuts&4)heroButton(3,edge-148,40,"sf:cross.case");
    }
    std::vector<DrawList::TextCall> outlines;
    auto pushBusyHalo=[&](const DrawList::TextCall &t,bool lightInk){
        for(auto d:{Vec2{-.5f,0},Vec2{.5f,0},Vec2{0,-.5f},Vec2{0,.5f}}){
            auto edge=t;
            edge.x+=d.x;edge.y+=d.y;
            edge.color=Vec4::hex(lightInk?0:0xffffff,.42f);
            edge.snapToPixels=false;
            outlines.push_back(std::move(edge));
        }
    };
    const bool darkToolbar=ctx.darkMode || (l.apps && artwork);
    const float pillWhiteTint=darkToolbar?.035f:.08f;
    // When sidebar is hidden, adapt the sidebar toggle icon color to the
    // background luminance directly behind it so it stays legible everywhere.
    if(l.sidebar<=24 && toggleLabelIdx<out.texts.size()){
        auto &t=out.texts[toggleLabelIdx];
        w.ink[14].sample(w.toolbarStrip,t.x,t.y,18.f,darkToolbar,backdropScale,pillWhiteTint);
        t.color=Vec4::hex(w.ink[14].light?0xffffff:0x111113);
        if(w.ink[14].busy)pushBusyHalo(t,w.ink[14].light);
    }
    if(l.apps){
        // Choose foreground independently for each toolbar label, including the
        // leading text of a search field that spans multiple covers.
        w.ink[0].sample(w.toolbarStrip,l.searchX+75,34,84,darkToolbar,backdropScale,pillWhiteTint);
        for(size_t i=firstLabel;i<endToolbarLabel;++i){
            auto &t=out.texts[i];
            const bool symbol=t.text.starts_with("sf:");
            const bool search=t.text=="sf:magnifyingglass";
            bool hint=t.text.starts_with("Search");
            auto &ink=w.ink[hint?0:search?1:std::min<size_t>(13,2+i-firstLabel)];
            if(!hint)ink.sample(w.toolbarStrip,t.x,t.y,symbol?14.f:t.text.size()*6.f,darkToolbar,backdropScale,pillWhiteTint);
            t.color=Vec4::hex(ink.light?0xffffff:0x111113);
            if(ink.busy)pushBusyHalo(t,ink.light);
        }
    }
    if(!outlines.empty()){
        out.texts.insert(out.texts.begin()+toggleLabelIdx,outlines.begin(),outlines.end());
    }
    for(size_t i=firstSidebarBtn;i<endSidebarBtn;++i){
        auto &g=out.glassOverlay[i];
        if(l.sidebar>24 && !ctx.darkMode){
            // Clean white circular buttons on the Light Mode sidebar (no gray fill or dark ring).
            g.fillColor=Vec4::rgba(1.f,1.f,1.f,.82f);
            g.blurMix=.28f;
            g.refractionAmount=6.f;
            g.refractionHeight=6.f;
            g.dispersion=0.f;
            g.faceWhite=1.f;
            g.faceBlack=0.f;
            g.maxLuma=1.f;
            g.bleedAmount=-1.f;
            g.rimHighlightAmount=.32f;
            g.shadowAlpha=.05f;
            g.shadowBlur=4.f;
            g.shadowOffsetY=1.f;
        }else{
            prism(g,l.sidebar>24?ctx.darkMode:darkToolbar);
        }
    }
    for(size_t i=endSidebarBtn;i<firstHeroGlass;++i){
        if(i==lightCloudTrack){
            auto &g=out.glassOverlay[i];
            g.fillColor=Vec4::rgba(0.f,0.f,0.f,.06f);
            g.blurMix=.28f;
            g.refractionAmount=8.f;
            g.refractionHeight=6.f;
            g.dispersion=.35f;
            g.faceWhite=1.f;
            g.faceBlack=.02f;
            g.maxLuma=1.f;
            g.bleedAmount=-1.f;
            g.rimHighlightAmount=.34f;
            g.shadowAlpha=.07f;
            g.shadowBlur=5.f;
            g.shadowOffsetY=1.5f;
        }else{
            prism(out.glassOverlay[i],darkToolbar);
        }
    }
    for(size_t i=firstHeroGlass;i<out.glassOverlay.size();++i)prism(out.glassOverlay[i],true);
    old=l;
    renderer.renderPopup(s->layer,out);
}

// Small independent controls use the same Metal queue, shader library and
// font atlas as the main window. Only their local drawing bounds are allocated.
void msChoice(MSChrome *s,int id,const char *title){
    if(!s)return;
    auto &p=s->ensurePopup();
    if(id==1)p.picker.contextMenu.items.clear();
    p.picker.addItem(title,id);
}
const char *msMenuLabel(MSChrome *s,int id){
    if(s && s->popup && id>0)for(auto &item:s->popup->menu.items)if(item.id==id)return item.label.c_str();
    return nullptr;
}
int msMenuOpen(MSChrome *s){
    return s && s->popup && (s->popup->picker.isOpen() || s->popup->menu.isOpen());
}
int msWidgetMoving(MSChrome *s,int kind){
    if(!s)return 0;
    switch(kind){
    case 1:
    case 6:
    case 7: return 0;
    case 2: return s->toggle.needsAnimation();
    case 3: return s->slider.needsAnimation();
    case 4: return s->check.isAnimating();
    case 5: {
        auto moving=[](const Spring1D &sp){
            return std::abs(sp.value-sp.target)>.002f || std::abs(sp.velocity)>.02f;
        };
        return moving(s->searchHover) || moving(s->searchPress) || moving(s->searchScale);
    }
    default: return s->button.needsAnimation();
    }
}
float msControlEvent(MSChrome *s,int kind,int type,float x,float y,int key){
    static const InputEvent::Type types[]={InputEvent::MouseMove,InputEvent::MouseDown,
        InputEvent::MouseUp,InputEvent::Cancel,InputEvent::KeyDown,InputEvent::PointerLeave};
    if(!s||type<0||type>5)return -1;
    InputEvent event{types[type],x,y};
    event.keyCode=key;
    if(key==49)event.ch=' ';
    if(type==1)s->ctx.pointerDown=true;
    if(type==2||type==3)s->ctx.pointerDown=false;
    float result=-1;
    auto change=[&](float v){result=v;};
    switch(kind){
    case 2:
        s->toggle.onChange=change;
        s->toggle.input(event);
        s->toggle.onChange={};
        break;
    case 3:
        s->slider.onChange=change;
        s->slider.input(event);
        s->slider.onChange={};
        break;
    case 4:
        s->check.onChange=change;
        s->check.input(event);
        s->check.onChange={};
        break;
    case 5: {
        s->ctx.mouse={x,y};
        const bool over=(type!=5 && type!=3) && s->searchBox.contains({x,y});
        s->searchHovered=over;
        if(type==1)s->searchHeld=over;
        if(type==2 || type==3){
            if(s->searchHeld && type==2)s->searchScale.velocity+=1.6f;
            s->searchHeld=false;
        }
        if(type==5 && !s->ctx.pointerDown)s->searchHeld=false;
        break;
    }
    case 7:
        result=s->ensurePopup().menu.input(event);
        break;
    case 6: {
        auto &picker=s->ensurePopup().picker;
        if(type==4)picker.focus();
        picker.onCommit=change;
        picker.input(event,s->ctx);
        picker.onCommit={};
        break;
    }
    default:
        s->button.config.onClick=[&]{result=1;};
        s->button.input(event);
        s->button.config.onClick={};
    }
    return result;
}
void msWidget(MSChrome *s,MSWidget w,const char *title,CGImageRef backdrop){
    if(!s || w.w<2 || w.h<2)return;
    auto &ctx=s->ctx;
    auto &renderer=s->renderer;
    bool resize=ctx.vpW!=w.w || ctx.vpH!=w.h || s->widgetScale!=w.scale;
    ctx.vpW=w.w;ctx.vpH=w.h;
    ctx.windowActive=true;
    ctx.displayHeadroom=currentDisplayHeadroom();
    ctx.mouse={w.x,w.y};ctx.time+=w.dt;
    DrawList out;
    out.popupFrame={0,0,w.w,w.h};
    if(resize || s->widgetW==0 || ctx.darkMode!=bool(w.dark) || s->previous!=backdrop){
        ctx.darkMode=w.dark;
        s->widgetW=w.w;s->widgetScale=w.scale;
        if(s->previous!=backdrop){
            if(s->previous)CGImageRelease(s->previous);
            s->previous=backdrop?CGImageRetain(backdrop):nullptr;
            s->widgetBackdrop=image(backdrop);
        }
        renderer.resize(roundf(w.w*w.scale),roundf(w.h*w.scale),w.scale);
        if(!renderer.setPopupBackdrop(Vec4::hex(w.dark?0x1e1e20:0xffffff),s->widgetBackdrop,
                                      out.popupFrame,ImageScale::Fill))return;
    }
    auto tc=themeFor(ctx);
    tc.accentBlue={w.red,w.green,w.blue,1};
    s->style.theme.accentColor=tc.accentBlue;
    s->style.theme.trackOn=tc.accentBlue;
    float cx=w.w/2,cy=w.h/2;
    auto box=out.popupFrame.inset(1,1);
    if(w.aw>0 && w.kind!=8)box=lg::Rect{w.ax,w.ay,w.aw,w.ah};
    switch(w.kind){
    case 1: {
        if(w.primary){
            drawGlassPopoverFrame(ctx,out,box,{w.x,w.y},1);
            auto &panel=out.glassOverlay.back();
            panel.faceWhite=w.dark?.58f:1.f;
            panel.faceBlack=w.dark?0.f:.18f;
            panel.maxLuma=w.dark?.36f:.99f;
            panel.saturation=w.dark?1.28f:1.24f;
            panel.rimHighlightAmount=(w.dark?.68f:.78f)*ctx.optRim;
            panel.fillColor=w.dark?Vec4::rgba(.03f,.032f,.04f,.30f):Vec4::rgba(.98f,.985f,1.f,.69f);
            panel.shadowAlpha=0;
        }
        else {
            auto menu=makeGlassCmd(ctx,box,21,GlassVariant::Menu);
            menu.refractionHeight=11.f;
            menu.saturation=w.dark?1.28f:1.24f;
            menu.faceWhite=w.dark?.58f:1.f;
            menu.faceBlack=w.dark?0.f:.18f;
            menu.maxLuma=w.dark?.36f:.99f;
            menu.rimHighlightAmount=w.dark?.68f:.78f;
            menu.bleedAmount=.14f;
            menu.shadowBlur=24.f;
            menu.shadowAlpha=w.dark?.36f:.11f;
            menu.fillColor=w.dark?Vec4::rgba(.03f,.032f,.04f,.28f):Vec4::rgba(.985f,.985f,.995f,.36f);
            out.glassMain.push_back(menu);
        }
        break;
    }
    case 2: {
        auto &b=s->toggle;
        b.frame={cx-27,cy-12,54,24};
        b.continuous=false;
        b.setEnabled(w.enabled);
        if(!b.state().pressed && b.value()!=bool(w.progress))b.setValue(w.progress);
        b.animated=!w.reduceMotion;
        b.tick(w.dt);
        b.draw(ctx,out);
        break;
    }
    case 3: {
        auto &b=s->slider;
        b.frame=box;
        b.setEnabled(w.enabled);
        if(!b.state().pressed && b.value()!=w.progress)b.setValue(w.progress);
        b.animated=!w.reduceMotion;
        b.tick(w.dt);
        b.draw(ctx,out);
        break;
    }
    case 4: {
        auto &b=s->check;
        b.frame=box;
        b.label=title;
        b.setEnabled(w.enabled);
        b.config.animate=!w.reduceMotion;
        if(!b.state().pressed)b.setChecked(w.progress,s->initial);
        b.tick(w.dt);
        b.draw(ctx,out);
        break;
    }
    case 5: {
        s->searchBox=box;
        auto step=[&](Spring1D &spring,float target){
            spring.target=target;
            if(w.reduceMotion || s->initial)spring.snap(target);
            else spring.step(w.dt);
        };
        const bool hover=w.enabled && s->searchHovered;
        const bool held=w.enabled && s->searchHeld;
        step(s->searchHover,hover?1.f:0.f);
        step(s->searchPress,held?1.f:0.f);
        step(s->searchScale,held?1.022f:hover?1.008f:1.f);
        if(held)s->searchField.pressShine.update(box,ctx.mouse);
        else s->searchField.pressShine={};
        SearchBarConfig config{};
        config.placeholder=title?title:"";
        config.icon="sf:magnifyingglass";
        config.fontSize=13.f;
        config.showClearButton=false;
        config.focusRingWidth=0.f;
        config.glass.variant=GlassVariant::ControlPill;
        if(!w.dark){
            config.glass.fillColor=Vec4::rgba(1.f,1.f,1.f,.94f);
            config.glass.faceWhite=1.f;
            config.glass.faceBlack=0.f;
            config.glass.maxLuma=1.f;
            config.glass.bleedAmount=0.f;
            config.glass.rimHighlightAmount=.45f;
            config.glass.shadowAlpha=.06f;
            config.glass.shadowBlur=4.f;
            config.glass.shadowOffsetY=1.f;
        }else{
            config.glass.fillColor=Vec4::rgba(.18f,.185f,.21f,w.enabled?.88f:.45f);
            config.glass.faceWhite=.96f;
            config.glass.faceBlack=.04f;
            config.glass.maxLuma=.85f;
            config.glass.bleedAmount=0.f;
            config.glass.rimHighlightAmount=w.enabled?.30f:.14f;
            config.glass.shadowAlpha=w.enabled?.20f:.08f;
            config.glass.shadowBlur=4.f;
            config.glass.shadowOffsetY=1.f;
        }
        s->searchField.text.clear();
        drawGlassSearchBar(ctx,out,renderer,tc,box,s->searchField,
                           false,0.f,config.placeholder,false,&config,
                           s->searchHover.value,s->searchPress.value,s->searchScale.value);
        break;
    }
    case 7: {
        auto &menu=s->ensurePopup().menu;
        if(s->initial){
            menu.style.rowHeight=34;
            menu.style.separatorHeight=12;
            menu.style.fontSize=13;
            menu.glassStyle.cornerRadius=21;
            menu.glassStyle.shadowAlpha=0;
            menu.addItem(title,0).isSectionHeader=true;
            auto add=[&](const char *name,const char *symbol,int id){
                auto &item=menu.addItem(name,id);
                item.symbol=symbol;
                item.symbolSize=15;
                item.artwork=[s,id,symbol](const ElementContext &c,DrawList &list,lg::Rect r,float){
                    auto selected=s->popup ? s->popup->menu.highlightedItem() : nullptr;
                    auto colors=themeFor(c);
                    auto color=selected && selected->id==id?Vec4::hex(0xffffff):
                        id==6?colors.destructiveRed:colors.accentBlue;
                    putTextCmd(c,list,symbol,r.center().x,r.center().y,15,FontWeight::Medium,color,1,2);
                };
                item.enabled=id>2 || w.enabled;
                item.textColor=id==6?tc.destructiveRed:tc.textPrimary;
            };
            add("Display achievements","sf:trophy",1);
            add("OnlineFix","sf:network",2);
            add("Fix the game","sf:cross.case",3);
            menu.addSeparator();
            add("Copy AppID","sf:doc.on.doc",4);
            add("View in Store","sf:bag",5);
            add("Remove","sf:trash",6);
            menu.open({0,0},menu.items,w.w,w.h,false,w.w);
        }
        menu.glassStyle.fillColor=w.dark?Vec4::rgba(.03f,.032f,.04f,.28f):Vec4::rgba(.98f,.985f,1.f,.55f);
        menu.glassStyle.blurMix=w.dark?1.0f:.94f;
        menu.glassStyle.saturation=w.dark?1.28f:1.23f;
        menu.glassStyle.faceWhite=w.dark?.58f:1.f;
        menu.glassStyle.faceBlack=w.dark?0.f:.18f;
        menu.glassStyle.maxLuma=w.dark?.36f:.99f;
        menu.glassStyle.rimHighlightAmount=w.dark?.68f:.78f;
        menu.draw(ctx,out,&renderer);
        break;
    }
    case 6: {
        auto &b=s->ensurePopup().picker;
        b.setEnabled(w.enabled);
        b.frame=box;
        b.menuWidth=214;
        if(!b.isOpen())b.setValue(int(w.progress));
        // Use the same painters as LiquidGlassCPP demo_labs. The stateful
        // PopUpButton owns placement, checked item, capture and keyboard input.
        auto demo=ctx;
        demo.custom=nullptr;
        auto selected=b.selectedItem();
        PushButtonConfig config;
        config.cornerRadius=-1;
        config.fontWeight=FontWeight::Regular;
        auto pickerTheme=tc;
        if(w.dark){
            config.idleColor=Vec4::rgba(.24f,.24f,.27f,.92f);
            config.pressedColor=Vec4::rgba(.32f,.32f,.36f,.96f);
            config.borderColor=Vec4::rgba(1.f,1.f,1.f,.14f);
            config.borderWidth=.5f;
        }else{
            config.idleColor=Vec4::rgba(1.f,1.f,1.f,1.f);
            config.pressedColor=Vec4::rgba(.90f,.90f,.93f,1.f);
            pickerTheme.textPrimary=Vec4::hex(0x111113);
            pickerTheme.textSecondary=Vec4::hex(0x3a3a3c);
        }
        ControlState pickerState;
        pickerState.enabled=w.enabled;
        if(!w.primary)drawPopUpButton(demo,out,pickerTheme,box,selected?selected->label:b.placeholder,b.isOpen(),{},&config,pickerState);
        if(b.isOpen()){
            std::vector<std::string> labels;
            for(auto &item:b.contextMenu.items)labels.push_back(item.label);
            auto active=b.contextMenu.highlightedItem();
            drawGlassMenu(demo,out,tc,b.contextMenu.bounds(),labels,{},b.value()-1,active?active->id-1:-1);
        }
        break;
    }
    default: {
        auto &b=s->button;
        b.frame=box;
        b.setEnabled(w.enabled);
        bool iconBtn=std::string_view(title).starts_with("sf:");
        b.config.fontWeight=FontWeight::Regular;
        b.config.fontSize=13;
        b.config.label=iconBtn?"":title;
        b.config.icon=iconBtn?title:"";
        b.bordered=true;
        b.imagePosition=GlassButton::ImagePosition::Leading;
        b.config.padX=12;
        b.config.glass=GlassStyleOverride{};
        b.config.glass.variant=w.primary?GlassVariant::Tinted:GlassVariant::ControlPill;
        if(w.primary)b.config.glass.tintColor=Vec4{tc.accentBlue.x,tc.accentBlue.y,tc.accentBlue.z,w.enabled?.80f:.44f};
        b.emphasized=w.primary;
        b.nativeGlassCapsule=false;
        if(w.kind==8){
            b.frame={cx-26,cy-26,52,52};
            b.config.label.clear();
            b.config.glass.variant=GlassVariant::Clear;
            b.hitTest=[area=lg::Rect{w.ax,w.ay,w.aw,w.ah}](lg::Rect,Vec2 p){return area.contains(p);};
        }
        if(w.kind==9){
            b.config.padX=4;
            b.bordered=false;
            b.config.icon="sf:chevron.right";
            b.imagePosition=GlassButton::ImagePosition::Trailing;
            b.config.labelColor=tc.accentBlue;
        }else b.config.labelColor=w.primary?Vec4::hex(0xffffff):w.destructive?tc.destructiveRed:tc.textPrimary;
        b.tick(w.dt,w.reduceMotion);
        auto btnCtx=ctx;
        if(w.kind!=8 && w.kind!=9)btnCtx.materialStyle=lg::MaterialStyle::Vibrant;
        b.draw(btnCtx,out);
        if(w.kind==8){
            macsteam::drawPosterAction(ctx,out,*title);
            for(auto &g:out.glassMain)prism(g,w.dark,w.primary);
        }
    }}
    s->initial=false;
    renderer.renderPopup(s->layer,out);
}
