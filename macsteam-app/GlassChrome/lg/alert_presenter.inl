// Included by elements.hpp after TextField and ModalSheet.
#pragma once
namespace lg {

enum class AlertSeverity { Informational, Warning, Critical };
enum class AlertActionRole { Normal, Default, Cancel, Destructive };
enum class AlertResultKind { Action, Cancelled };

struct AlertAction {
    int id = 0;
    std::string title;
    AlertActionRole role = AlertActionRole::Normal;
    bool enabled = true;
    GlassButton::KeyEquivalent keyEquivalent;
};
struct AlertPrompt {
    std::string initialText, placeholder;
    bool selectOnOpen = true;
    bool secure = false;
};
struct AlertSuppression {
    std::string title;
    bool checked = false;
};
struct AlertAccessory {
    float height = 0;
    ControlPainter draw;
    std::function<bool(const InputEvent&, Rect)> input;
};
struct AlertOptions {
    std::string headline, informativeText, icon;
    Image iconImage; // Optional supplied artwork; symbol/severity icon is the fallback.
    AlertSeverity severity = AlertSeverity::Informational;
    std::vector<AlertAction> actions;
    std::optional<int> defaultActionID;
    std::optional<int> cancelActionID;
    std::optional<AlertPrompt> prompt;
    std::optional<AlertSuppression> suppression;
    AlertAccessory accessory;
    bool dismissOnEscape = true;
    bool dismissOnOutsideClick = false;
};
struct AlertResult {
    AlertResultKind kind = AlertResultKind::Cancelled;
    std::optional<int> actionID;
    bool suppressionChecked = false;
    std::optional<std::string> promptText;
};
using AlertCompletion = std::function<void(AlertResult)>;
struct AlertAppearance {
    float width = 420, margin = 16, padding = 24, gap = 14;
    float headlineSize = 16, messageSize = 13, iconSize = 27, buttonHeight = 30;
    float dimOpacity = .28f;
    GlassStyleOverride surface;
    std::optional<Vec4> headlineColor, messageColor, iconColor, destructiveColor;
};

// A retained, in-window alert. Route its input before the host content, and
// draw it after the host content. It owns the transient input and result only;
// the recipient decides whether/how to remember suppression or perform actions.
class AlertPresenter {
    static constexpr int none = -1, promptTarget = -2, suppressionTarget = -3;
    AlertOptions options_;
    AlertCompletion completion_;
    std::shared_ptr<char> session_;
    TextField field_;
    bool suppressionChecked_ = false, promptCaptured_ = false, pendingFocus_ = false;
    int focused_ = none, pressed_ = none;
    Rect frame_{}, viewport_{}, promptRect_{}, suppressionRect_{}, accessoryRect_{};
    std::vector<Rect> buttons_;
    float scroll_ = 0, maxScroll_ = 0;
    bool closing_ = false;
    float openedAt_ = -1.f, closedAt_ = -1.f, closeStartP_ = 1.f, lastP_ = 0.f, lastTime_ = 0.f;
    AlertOptions closingOptions_;
    bool closingSuppression_ = false;

    static std::vector<std::string> wrap(Renderer& renderer, const std::string& value, float size, FontWeight weight, float width) {
        std::vector<std::string> lines;
        if (value.empty()) return lines;
        TextEditState text(value);
        size_t first = 0;
        while (first < value.size()) {
            size_t last = first, afterSpace = first;
            float used = 0;
            while (last < value.size() && value[last] != '\n') {
                size_t next = text.nextChar(last);
                float advance = renderer.measureTextWidth(value.substr(last,next-last),size,weight);
                if (last != first && used+advance > width) {
                    if (afterSpace > first) last = afterSpace;
                    break;
                }
                used += advance;
                if (value[last]==' ' || value[last]=='\t') afterSpace = next;
                last = next;
            }
            std::string line = value.substr(first,last-first);
            while (!line.empty() && (line.back()==' ' || line.back()=='\t' || line.back()=='\r')) line.pop_back();
            lines.push_back(std::move(line));
            if (last == value.size()) break;
            if (value[last]=='\n') ++last;
            else while (last < value.size() && (value[last]==' ' || value[last]=='\t')) ++last;
            first = last;
        }
        return lines;
    }
    bool enabled(int index) const {
        return index >= 0 && size_t(index) < options_.actions.size() && options_.actions[index].enabled;
    }
    int indexOf(std::optional<int> id) const {
        if (!id) return none;
        for (size_t i=0;i<options_.actions.size();++i) if (options_.actions[i].id == *id) return int(i);
        return none;
    }
    int defaultIndex() const {
        if (enabled(indexOf(options_.defaultActionID))) return indexOf(options_.defaultActionID);
        for (size_t i=0;i<options_.actions.size();++i)
            if (enabled(int(i)) && options_.actions[i].role == AlertActionRole::Default) return int(i);
        for (size_t i=0;i<options_.actions.size();++i)
            if (enabled(int(i)) && options_.actions[i].role == AlertActionRole::Normal) return int(i);
        return cancelIndex();
    }
    int cancelIndex() const {
        if (enabled(indexOf(options_.cancelActionID))) return indexOf(options_.cancelActionID);
        for (size_t i=0;i<options_.actions.size();++i)
            if (enabled(int(i)) && options_.actions[i].role == AlertActionRole::Cancel) return int(i);
        return none;
    }
    void finish(int index) {
        if (!completion_) return;
        AlertResult result;
        result.suppressionChecked = suppressionChecked_;
        if (options_.prompt) result.promptText = field_.value();
        if (enabled(index)) {
            result.actionID = options_.actions[index].id;
            if (index != cancelIndex() && options_.actions[index].role != AlertActionRole::Cancel) result.kind = AlertResultKind::Action;
        }
        auto completion = std::exchange(completion_,{});
        closing_ = lastP_ > 0.02f;
        closeStartP_ = std::max(0.05f, lastP_);
        closedAt_ = lastTime_;
        openedAt_ = -1.f;
        if (closing_) {
            closingOptions_ = options_;
            closingOptions_.accessory.draw = {};
            closingOptions_.accessory.input = {};
            closingSuppression_ = suppressionChecked_;
        }
        session_.reset();
        field_.blur(); field_.setValue({});
        field_.frame = {}; frame_ = {}; viewport_ = {};
        options_ = {};
        buttons_.clear(); promptRect_ = suppressionRect_ = accessoryRect_ = {};
        pressed_ = focused_ = none; promptCaptured_ = pendingFocus_ = false; scroll_ = maxScroll_ = 0;
        completion(std::move(result));
    }
    void reveal(Rect r) {
        if (r.w <= 0 || r.h <= 0) return;
        if (r.y < viewport_.y) scroll_ -= viewport_.y-r.y;
        else if (r.bottom() > viewport_.bottom()) scroll_ += r.bottom()-viewport_.bottom();
        scroll_ = clampf(scroll_,0,maxScroll_);
    }
    void focus(int target) {
        focused_ = target;
        if (target == promptTarget) {
            reveal(promptRect_);
            field_.focus();
        } else {
            field_.blur();
            if (target == suppressionTarget) reveal(suppressionRect_);
            else if (enabled(target) && size_t(target)<buttons_.size()) reveal(buttons_[target]);
        }
    }
    void cycle(bool reverse) {
        std::vector<int> targets;
        if (options_.prompt) targets.push_back(promptTarget);
        if (options_.suppression) targets.push_back(suppressionTarget);
        for (size_t i=0;i<options_.actions.size();++i) if (enabled(int(i))) targets.push_back(int(i));
        if (targets.empty()) return;
        auto it = std::find(targets.begin(),targets.end(),focused_);
        int i = it==targets.end() ? (reverse?0:-1) : int(it-targets.begin());
        int n = int(targets.size());
        focus(targets[(i+(reverse?-1:1)+n)%n]);
    }
    int hit(Vec2 point) const {
        if (viewport_.w<=0 || !viewport_.contains(point)) return none;
        if (options_.prompt && promptRect_.contains(point)) return promptTarget;
        if (options_.suppression && suppressionRect_.contains(point)) return suppressionTarget;
        for (size_t i=0;i<buttons_.size();++i) if (enabled(int(i)) && buttons_[i].contains(point)) return int(i);
        return none;
    }
    static bool intersects(Rect a, Rect b) {
        return a.w>0 && a.h>0 && a.right()>b.x && a.x<b.right() && a.bottom()>b.y && a.y<b.bottom();
    }
    static Vec4 intersectClip(Vec4 clip, Rect frame) {
        if (clip.z <= 0 || clip.w <= 0) return {frame.x,frame.y,frame.w,frame.h};
        float x=std::max(clip.x,frame.x),y=std::max(clip.y,frame.y);
        float right=std::min(clip.x+clip.z,frame.right()),bottom=std::min(clip.y+clip.w,frame.bottom());
        if (right<=x || bottom<=y) return {-10000,-10000,1,1};
        return {x,y,right-x,bottom-y};
    }
    // Custom accessories and the built-in text field draw into the current
    // overlay group. Limit their commands to the scrollable alert viewport,
    // while allowing floating menus/popups/tooltips to escape the clip rect.
    template<class Paint> static void paintClipped(DrawList& out, Rect viewport, Paint paint) {
        const uint8_t basePrio = out.currentOverlayPriority();
        const uint8_t minEscape = static_cast<uint8_t>(DrawList::OverlayLayer::Menu);
        auto escapes = [&](uint8_t prio) { return prio > basePrio && prio >= minEscape; };
        auto glass = out.glassOverlay.size(), rects = out.uiOverlayRects.size(), texts = out.texts.size(), images = out.images.size();
        paint();
        for (;glass<out.glassOverlay.size();++glass)
            if (!escapes(out.overlayPriorityAtGlass(glass)))
                out.glassOverlay[glass].clipRect=intersectClip(out.glassOverlay[glass].clipRect,viewport);
        for (;rects<out.uiOverlayRects.size();++rects)
            if (!escapes(out.overlayPriorityAtRect(rects)))
                out.uiOverlayRects[rects].clipRect=intersectClip(out.uiOverlayRects[rects].clipRect,viewport);
        for (;texts<out.texts.size();++texts)
            if (out.texts[texts].tier==2 && !escapes(out.overlayPriorityAtText(texts)))
                out.texts[texts].clipRect=intersectClip(out.texts[texts].clipRect,viewport);
        for (;images<out.images.size();++images)
            if (out.images[images].style.layer==ImageLayer::Overlay && !escapes(out.overlayPriorityAtImage(images)))
                out.images[images].style.clipRect=intersectClip(out.images[images].style.clipRect,viewport);
    }

public:
    AlertAppearance appearance;
    bool isOpen() const { return bool(completion_); }
    bool isRendered() const { return bool(completion_) || closing_; }
    Rect frame() const { return frame_; }
    bool suppressionChecked() const { return suppressionChecked_; }
    std::string promptText() const { return options_.prompt ? field_.value() : std::string{}; }
    Rect actionFrame(int id) const {
        int index = indexOf(id);
        return index>=0 && size_t(index)<buttons_.size() ? buttons_[index] : Rect{};
    }
    bool present(AlertOptions options, AlertCompletion completion) {
        if (isOpen() || !completion) return false;
        if (options.actions.empty()) options.actions.push_back({1,"OK",AlertActionRole::Default,true,{}});
        for (size_t i=0;i<options.actions.size();++i) {
            if (options.actions[i].title.empty()) return false;
            for (size_t j=0;j<i;++j) if (options.actions[i].id==options.actions[j].id) return false;
        }
        auto validID = [&](std::optional<int> id) {
            return !id || std::any_of(options.actions.begin(),options.actions.end(),[&](const auto& action){return action.id==*id;});
        };
        if (!validID(options.defaultActionID) || !validID(options.cancelActionID)) return false;
        options_ = std::move(options); completion_ = std::move(completion);
        closing_ = false; openedAt_ = -1.f; closingOptions_ = {};
        session_ = std::make_shared<char>();
        suppressionChecked_ = options_.suppression && options_.suppression->checked;
        field_.blur(); field_.editor = TextEditState{}; field_.frame = {};
        field_.overlay = true; field_.config.showClearButton = false;
        if (options_.prompt) {
            if (options_.prompt->secure) field_.enableSecureEntry();
            field_.setValue(options_.prompt->initialText);
            field_.placeholder = options_.prompt->placeholder;
            focused_ = promptTarget; pendingFocus_ = true;
        } else focused_ = defaultIndex();
        return true;
    }
    bool dismiss() {
        if (!isOpen()) return false;
        finish(cancelIndex());
        return true;
    }
    bool setActionEnabled(int id, bool enabledValue) {
        if (!isOpen()) return false;
        int index = indexOf(id);
        if (index == none) return false;
        options_.actions[index].enabled = enabledValue;
        if (!enabledValue && pressed_==index) pressed_=none;
        if (!enabledValue && focused_==index) cycle(false);
        return true;
    }
    bool input(const InputEvent& event, float seconds = 0) {
        if (!isOpen()) return false;
        using E = InputEvent;
        if (event.type==E::FocusLost || event.type==E::Cancel) {
            pressed_=none; promptCaptured_=false;
            if (options_.prompt) field_.input(event,seconds);
            if (auto handler=options_.accessory.input) handler(event,accessoryRect_);
            return false;
        }
        if (event.type==E::FocusGained) { if (focused_==promptTarget) field_.focus(); return false; }
        if (event.type==E::KeyDown) {
            if (event.keyCode==KeyCode::Escape && options_.dismissOnEscape) { dismiss(); return true; }
            if (event.keyCode==KeyCode::Tab && !event.cmd && !event.ctrl && !event.alt) { cycle(event.shift); return true; }
            for (size_t i=0;i<options_.actions.size();++i) if (enabled(int(i)) && options_.actions[i].keyEquivalent.matches(event)) { finish(int(i)); return true; }
            if (event.keyCode==KeyCode::Return || event.keyCode==KeyCode::KeypadEnter) {
                int action = defaultIndex();
                if (enabled(action)) finish(action);
                return true;
            }
            if (event.ch==' ' && focused_!=promptTarget && !event.ctrl && !event.cmd && !event.alt) {
                if (focused_==suppressionTarget) suppressionChecked_=!suppressionChecked_;
                else if (enabled(focused_)) finish(focused_);
                return true;
            }
            if (options_.prompt && focused_==promptTarget) field_.input(event,seconds);
            else if (auto handler=options_.accessory.input) handler(event,accessoryRect_);
            return true;
        }
        Vec2 point{event.x,event.y};
        if (event.type==E::Scroll && frame_.contains(point)) {
            if (options_.accessory.input && accessoryRect_.contains(point)) {
                auto handler=options_.accessory.input; std::weak_ptr<char> session=session_;
                if (handler(event,accessoryRect_) || session.expired()) return true;
            }
            scroll_=clampf(scroll_-event.dy,0,maxScroll_);
            return true;
        }
        if (event.type==E::ContextMenu || event.type==E::MiddleMouseDown) {
            if (options_.dismissOnOutsideClick && !frame_.contains(point) && frame_.w>0) dismiss();
            return true;
        }
        if (event.type==E::MouseDown) {
            if (options_.dismissOnOutsideClick && !frame_.contains(point) && frame_.w>0) { dismiss(); return true; }
            pressed_=hit(point); promptCaptured_=pressed_==promptTarget;
            if (pressed_!=none) focus(pressed_);
            if (promptCaptured_) field_.input(event,seconds);
            else if (options_.accessory.input && viewport_.contains(point) && accessoryRect_.contains(point)) { auto handler=options_.accessory.input; handler(event,accessoryRect_); }
            return true;
        }
        if (event.type==E::MouseMove || event.type==E::MouseUp) {
            if (promptCaptured_) field_.input(event,seconds);
            else if (options_.accessory.input && pressed_==none) {
                auto handler=options_.accessory.input; std::weak_ptr<char> session=session_;
                handler(event,accessoryRect_);
                if(session.expired())return true;
            }
            if (event.type==E::MouseUp) {
                int target=std::exchange(pressed_,none);promptCaptured_=false;
                if (target!=none && target==hit(point)) {
                    if (target==suppressionTarget) suppressionChecked_=!suppressionChecked_;
                    else if (enabled(target)) finish(target);
                }
            }
            return true;
        }
        return true;
    }

    void draw(const ElementContext& ctx, DrawList& out, Renderer& renderer) {
        lastTime_ = ctx.time;
        if (!isOpen() && !closing_) return;
        float p = 1.f;
        if (isOpen()) {
            if (openedAt_ < 0.f) openedAt_ = ctx.time;
            constexpr float openDuration = 0.22f;
            float u = clampf((ctx.time - openedAt_) / openDuration, 0.f, 1.f);
            float inv = 1.f - u;
            p = 1.f - inv * inv * inv;
            lastP_ = p;
        } else {
            constexpr float closeDuration = 0.20f;
            float u = clampf((ctx.time - closedAt_) / closeDuration, 0.f, 1.f);
            if (u >= 1.f) {
                closing_ = false;
                lastP_ = 0.f;
                closingOptions_ = {};
                return;
            }
            float inv = 1.f - u;
            float ease = 1.f - inv * inv * inv;
            p = closeStartP_ * (1.f - ease);
            lastP_ = p;
        }
        const bool live = isOpen();
        const AlertOptions& opts = live ? options_ : closingOptions_;
        const bool suppChecked = live ? suppressionChecked_ : closingSuppression_;
        float margin=std::max(0.f,appearance.margin), width=std::min(appearance.width,std::max(0.f,ctx.vpW-2*margin));
        float pad=clampf(appearance.padding,0,width*.25f), contentWidth=width-2*pad;
        if (contentWidth<=0 || ctx.vpH<=2*margin) { frame_ = {}; viewport_ = {}; return; }
        float gap=std::max(0.f,appearance.gap), iconSize=std::min(appearance.iconSize,contentWidth*.2f);
        float headingWidth=std::max(1.f,contentWidth-iconSize-gap);
        auto headline=wrap(renderer,opts.headline,appearance.headlineSize,FontWeight::Semibold,headingWidth);
        auto message=wrap(renderer,opts.informativeText,appearance.messageSize,FontWeight::Regular,contentWidth);
        auto suppression=opts.suppression?wrap(renderer,opts.suppression->title,appearance.messageSize,FontWeight::Regular,std::max(1.f,contentWidth-25)):std::vector<std::string>{};
        float headingLine=appearance.headlineSize+5, messageLine=appearance.messageSize+5;
        float headingHeight=std::max(iconSize,float(headline.size())*headingLine);
        float messageHeight=float(message.size())*messageLine;
        float suppressionHeight=opts.suppression?std::max(18.f,float(suppression.size())*messageLine):0;
        float accessoryHeight=opts.accessory.draw?std::max(0.f,opts.accessory.height):0;
        float buttonHeight=std::max(20.f,appearance.buttonHeight), total=0;
        std::vector<float> widths;
        for (const auto& action:opts.actions) {
            float w=std::min(contentWidth,std::max(76.f,renderer.measureTextWidth(action.title,13,FontWeight::Medium)+26));
            total+=w+ (widths.empty()?0:8);widths.push_back(w);
        }
        bool stacked=total>contentWidth;
        float actionsHeight=stacked?float(widths.size())*buttonHeight+float(widths.size()-1)*6:buttonHeight;
        float natural=headingHeight+(messageHeight?gap+messageHeight:0)+(opts.prompt?gap+30:0)+
            (accessoryHeight?gap+accessoryHeight:0)+(suppressionHeight?gap+suppressionHeight:0)+gap+actionsHeight;
        float height=std::min(natural+2*pad,ctx.vpH-2*margin);
        if (height<=2*pad) { frame_ = {}; viewport_ = {}; return; }
        const float targetY = std::round((ctx.vpH - height) * .5f);
        Rect drawFrame{std::round((ctx.vpW - width) * .5f), std::round(targetY - 18.f * (1.f - p)), width, height};
        if (live) { frame_ = drawFrame; viewport_ = frame_.inset(pad); }
        Rect drawViewport = drawFrame.inset(pad);
        maxScroll_=std::max(0.f,natural-drawViewport.h);scroll_=clampf(scroll_,0,maxScroll_);
        auto theme=themeFor(ctx);Vec4 clip{drawViewport.x,drawViewport.y,drawViewport.w,drawViewport.h};
        Rect ringBounds=drawViewport.inset(-std::min(3.f,pad));
        Vec4 controlClip{ringBounds.x,ringBounds.y,ringBounds.w,ringBounds.h};
        DrawList::ScopedOverlayGroup alertScope(out, DrawList::OverlayLayer::Alert);
        if (appearance.dimOpacity>0) {
            const float effDim = clampf(appearance.dimOpacity + (ctx.darkMode ? 0.14f : 0.f), 0.f, 1.f) * p;
            out.uiOverlayRects.push_back(makeRectCmd(ctx,{0,0,ctx.vpW,ctx.vpH},0,Vec4::hex(0,effDim)));
        }
        const size_t glassStart = out.glassOverlay.size();
        const size_t rectStart = out.uiOverlayRects.size();
        const size_t textStart = out.texts.size();
        const size_t imageStart = out.images.size();
        drawFloatingPanel(ctx,out,drawFrame,appearance.surface);
        float x=drawViewport.x,y=drawViewport.y-scroll_;
        std::string symbol=opts.icon.empty()?(opts.severity==AlertSeverity::Informational?"sf:info.circle":"sf:exclamationmark.triangle"):opts.icon;
        Vec4 iconColor=appearance.iconColor.value_or(opts.severity==AlertSeverity::Critical?Vec4::hex(0xe34f43):opts.severity==AlertSeverity::Warning?Vec4::hex(0xd38f17):theme.accentBlue);
        if (opts.iconImage) {
            ImageStyle style; style.layer=ImageLayer::Overlay; style.clipRect=clip;
            out.drawImage(opts.iconImage,{x,y,iconSize,iconSize},style);
        } else putTextCmd(ctx,out,symbol,x+iconSize*.5f,y+iconSize*.5f,iconSize,FontWeight::Regular,iconColor,1,2,clip);
        for(size_t i=0;i<headline.size();++i)
            putTextCmd(ctx,out,headline[i],x+iconSize+gap,y+(float(i)+.5f)*headingLine,appearance.headlineSize,FontWeight::Semibold,appearance.headlineColor.value_or(theme.textPrimary),0,2,clip);
        y+=headingHeight;
        if(messageHeight){ y+=gap;for(const auto& line:message){putTextCmd(ctx,out,line,x,y+messageLine*.5f,appearance.messageSize,FontWeight::Regular,appearance.messageColor.value_or(theme.textPrimary),0,2,clip);y+=messageLine;} }
        if (live) promptRect_=suppressionRect_=accessoryRect_={};
        if(opts.prompt){
            y+=gap; Rect pr{x,y,contentWidth,30};
            if (live) {
                promptRect_ = pr; field_.frame = promptRect_;
                if(pendingFocus_){field_.focus();if(opts.prompt->selectOnOpen)field_.editor.selectAll(ctx.time);pendingFocus_=false;}
                if(intersects(promptRect_,drawViewport))paintClipped(out,drawViewport,[&]{field_.draw(ctx,out,renderer);});
            }
            y+=30;
        }
        if(accessoryHeight && live){
            y+=gap;accessoryRect_={x,y,contentWidth,accessoryHeight};
            if(intersects(accessoryRect_,drawViewport)){
                auto draw=opts.accessory.draw; auto frame=accessoryRect_; std::weak_ptr<char> session=session_;
                paintClipped(out,drawViewport,[&]{draw(ctx,out,frame,{});});
                if(session.expired())return;
            }
            y+=accessoryHeight;
        }
        if(opts.suppression){
            y+=gap; Rect sr{x,y,contentWidth,suppressionHeight};
            if (live) suppressionRect_ = sr;
            ControlState state;
            state.focused=live && ctx.windowActive&&focused_==suppressionTarget;state.pressed=live && pressed_==suppressionTarget&&sr.contains(ctx.mouse);
            drawCheckbox(ctx,out,theme,x,y+(messageLine-16)*.5f,suppChecked,suppression.empty()?std::string{}:suppression.front(),controlClip,nullptr,state,false,true);
            for(size_t i=1;i<suppression.size();++i)putTextCmd(ctx,out,suppression[i],x+24,y+(float(i)+.5f)*messageLine,appearance.messageSize,FontWeight::Regular,theme.textPrimary,0,2,clip);
            y+=suppressionHeight;
        }
        y+=gap; if (live) buttons_.clear(); float right=drawViewport.right();
        for(size_t i=0;i<widths.size();++i){
            Rect r=stacked?Rect{x,y+float(i)*(buttonHeight+6),contentWidth,buttonHeight}:Rect{right-widths[i],y,widths[i],buttonHeight};
            if(!stacked)right=r.x-8; if (live) buttons_.push_back(r);
            if(!intersects(r,drawViewport))continue;
            const auto& action=opts.actions[i];ControlState state;
            state.enabled=action.enabled;state.hovered=live && ctx.windowActive&&r.contains(ctx.mouse);state.pressed=live && pressed_==int(i)&&state.hovered;state.focused=live && ctx.windowActive&&focused_==int(i);
            bool destructive=action.role==AlertActionRole::Destructive, primary=live ? (int(i)==defaultIndex()) : (action.role==AlertActionRole::Default);
            Vec4 bg=destructive?appearance.destructiveColor.value_or(Vec4::hex(0xd9483e)):primary?theme.accentBlue:theme.borderedIdle;
            if(state.pressed)bg=destructive?lerp4(bg,Vec4::hex(0),.14f):primary?theme.accentBlueClicked:theme.borderedClicked;
            else if(state.hovered)bg=lerp4(bg,Vec4::hex(ctx.darkMode?0xffffff:0),.04f);
            drawPushButton(ctx,out,r,action.title,bg,primary||destructive?Vec4::hex(0xffffff):theme.textPrimary,controlClip,true,7,nullptr,state);
        }
        if (p < 0.999f) {
            for (size_t i = glassStart; i < out.glassOverlay.size(); ++i) {
                auto& g = out.glassOverlay[i];
                g.transparency = clampf(1.f - (1.f - g.transparency) * p, 0.f, 1.f);
                g.shadowAlpha *= p;
            }
            for (size_t i = rectStart; i < out.uiOverlayRects.size(); ++i) {
                auto& r = out.uiOverlayRects[i];
                r.fillColor.w *= p;
                r.borderColor.w *= p;
                r.shadowColor.w *= p;
            }
            for (size_t i = textStart; i < out.texts.size(); ++i) out.texts[i].color.w *= p;
            for (size_t i = imageStart; i < out.images.size(); ++i) out.images[i].style.opacity *= p;
        }
    }
};

} // namespace lg
