// Included by elements.hpp
#pragma once
#include <type_traits>
namespace lg {

struct FieldAccessory {
    float width = 0;
    ControlPainter draw;
    std::function<void()> onClick;
};

enum class SearchPolicy { Immediate, Deferred, OnSubmit };

template<class Config> struct FieldActions {};
template<> struct FieldActions<SearchBarConfig> {
    SearchPolicy searchPolicy = SearchPolicy::Immediate;
    float searchDelay = .25f;
    std::function<void(std::string)> onSearch;
    size_t maximumRecents = 0; // Storage is opt-in, in memory, and limited to submitted values
    std::vector<std::string> recentSearches;

    void tick(float elapsedSeconds) {
        if (!pending_) return;
        if (searchPolicy != SearchPolicy::Deferred) { pending_.reset(); return; }
        remaining_ -= std::max(0.f, elapsedSeconds);
        if (remaining_ <= 0) {
            auto value = std::move(*pending_);
            pending_.reset();
            if (auto action = onSearch) action(std::move(value));
        }
    }

  protected:
    std::optional<std::string> pending_;
    float remaining_ = 0;
    void searchChanged(const std::string& text, bool submitted) {
        pending_.reset();
        if (submitted) {
            if (maximumRecents && !text.empty()) {
                std::erase(recentSearches, text);
                recentSearches.insert(recentSearches.begin(), text);
            }
            if (recentSearches.size() > maximumRecents) recentSearches.resize(maximumRecents);
        } else {
            if (searchPolicy == SearchPolicy::OnSubmit) return;
            if (searchPolicy == SearchPolicy::Deferred && searchDelay > 0) {
                pending_ = text;
                remaining_ = searchDelay;
                return;
            }
        }
        if (auto action = onSearch) action(text);
    }
};

// Input uses the last drawn text metrics and clear-button bounds. Route focus loss,
// cancellation and captured releases even when the pointer leaves the field.
template <class Config, bool secure = false> class BasicTextField : public FieldActions<Config> {
    static constexpr bool search = std::is_same_v<Config, SearchBarConfig>;
    enum class Part { Outside, Text, Leading, Trailing, Clear };
    Part capture_ = Part::Outside;
    ControlState state_{};
    Rect clear_{};
    void enforceSecureEntry() { if constexpr (secure) editor.enableSecureEntry(); }
    void changed(bool complete) {
        notify(onChange);
        if constexpr (search) { if (!isSecureEntry()) this->searchChanged(editor.text, false); }
        if (complete && isAutomaticTextCompletionEnabled) requestCompletion();
    }
    size_t completionStart() const {
        size_t p = editor.selMin();
        if (!editor.hasSelection())
            while (p && TextEditState::isWordByte((unsigned char)editor.text[editor.prevChar(p)]))
                p = editor.prevChar(p);
        return p;
    }
    void selectionChanged(size_t anchor, size_t caret) {
        if (editor.selAnchor == anchor && editor.caret == caret) return;
        if (auto action = onSelectionChange) action(editor.selMin(), editor.selMax() - editor.selMin());
    }

    Rect slot(bool left) const {
        auto r = bounds();
        float w = clampf(left ? leading.width : trailing.width, 0, r.w * .5f);
        return {left ? r.x : r.right() - w, r.y, w, r.h};
    }
    Part hit(Vec2 point) const {
        auto r = bounds();
        if (r.w <= 0 || r.h <= 0 || !r.contains(point)) return Part::Outside;
        if (leading.onClick && leading.width > 0 && slot(true).contains(point)) return Part::Leading;
        if (trailing.onClick && trailing.width > 0 && slot(false).contains(point)) return Part::Trailing;
        if (clearButtonBounds().w > 0 && clear_.contains(point)) return Part::Clear;
        return Part::Text;
    }
    void cancelPress() {
        capture_ = Part::Outside;
        state_.pressed = false;
        editor.handleMouseUp();
    }
    void notify(const std::function<void(std::string)>& handler) {
        auto callback = handler;
        if (callback) callback(editor.text);
    }

  public:
    Config config{};
    TextEditState editor;
    Rect frame{};
    std::string placeholder, leadingIcon; // SearchField uses config.placeholder and config.icon
    FieldAccessory leading, trailing;
    bool overlay = search;
    ControlPainter drawOverlay;
    std::function<void(std::string)> onChange, onSubmit;
    std::function<void()> onCancel;
    std::function<void(Config&, ControlState)> resolveStyle;
    std::function<bool(const std::string&)> shouldBeginEditing, shouldEndEditing, validateSubmit;
    std::function<void(std::string)> onBeginEditing, onEndEditing;
    std::function<void(size_t, size_t)> onSelectionChange; // UTF-8 byte offset and length
    bool isAutomaticTextCompletionEnabled = false;
    bool clearsOnDismiss = false; // Optional local secret discard, silent like setValue().

    BasicTextField() { enforceSecureEntry(); }
    bool isSecureEntry() const { return secure || editor.isSecureEntry(); }
    void enableSecureEntry() {
        editor.enableSecureEntry();
        if constexpr (search) this->pending_.reset();
    }
    void tick(float elapsedSeconds) requires search {
        if (isSecureEntry()) this->pending_.reset();
        else FieldActions<Config>::tick(elapsedSeconds);
    }
    void dismiss() {
        enforceSecureEntry();
        if (isSecureEntry() && clearsOnDismiss) editor.clearSecureValue();
        blur();
    }
    void clearSecret() { enforceSecureEntry(); editor.clearSecureValue(); }
    std::function<void(std::string)> onRequestCompletion; // Selected text or word prefix

    bool requestCompletion() {
        if (isSecureEntry() || !state_.focused || !editor.canEdit() || !onRequestCompletion) return false;
        editor.clampOffsets();
        auto first = completionStart();
        auto action = onRequestCompletion;
        action(editor.text.substr(first, editor.selMax() - first));
        return true;
    }
    bool insertCompletion(const std::string& replacement, float seconds = 0) {
        if (isSecureEntry() || !state_.focused || !editor.canEdit() || replacement.empty()) return false;
        editor.clampOffsets();
        auto anchor = editor.selAnchor, caret = editor.caret;
        if (!editor.replaceRange(completionStart(), editor.selMax(), replacement, seconds)) return false;
        selectionChanged(anchor, caret);
        changed(false);
        return true;
    }
    bool submit() {
        enforceSecureEntry();
        if (!state_.enabled || !editor.canEdit() || bounds().w <= 0 ||
            (validateSubmit && !validateSubmit(editor.text))) return false;
        if constexpr (search) { if (!isSecureEntry()) this->searchChanged(editor.text, true); }
        notify(onSubmit);
        return true;
    }

    Rect bounds() const {
        Rect r = frame;
        if constexpr (search) {
            if (!config.visible) return {};
            if (r.w <= 0) r.w = state_.focused ? config.focusedWidth : config.width;
        }
        if (r.h <= 0) r.h = config.height;
        return r;
    }
    Rect clearButtonBounds() const {
        return state_.enabled && editor.canEdit() && !editor.empty() ? clear_ : Rect{};
    }
    const std::string& value() const { return editor.text; }
    // External model replacements start a fresh undo history. Echoes of
    // interactive changes must preserve caret, undo and deferred searches.
    void setValue(const std::string& text) {
        enforceSecureEntry();
        if (text == editor.text) return;
        if constexpr (search) this->pending_.reset();
        editor.setText(text);
        editor.clearHistory();
    }
    ControlState state() const { return state_; }
    void focus() {
        enforceSecureEntry();
        if (state_.focused || !state_.enabled || !editor.isSelectable || bounds().w <= 0) return;
        if (shouldBeginEditing && !shouldBeginEditing(editor.text)) return;
        state_.focused = true;
        notify(onBeginEditing);
    }
    // A voluntary focus transfer can be vetoed. Window loss, disabling,
    // cancellation and explicit blur() must always unwind capture.
    bool endEditing() {
        if (state_.focused && shouldEndEditing && !shouldEndEditing(editor.text)) return false;
        blur();
        return true;
    }
    void blur() {
        bool wasFocused = state_.focused;
        cancelPress();
        state_.hovered = state_.focused = false;
        editor.breakUndoCoalescing();
        if constexpr (search) this->pending_.reset();
        if (wasFocused) notify(onEndEditing);
    }
    void setEnabled(bool enabled) {
        state_.enabled = enabled;
        if (!enabled) blur();
    }

    bool input(const InputEvent& e, float seconds = 0) {
        enforceSecureEntry();
        if (!editor.isSelectable && state_.focused) blur();
        if (!state_.enabled || e.type == InputEvent::FocusLost || bounds().w <= 0) {
            blur();
            return false;
        }
        if (capture_ != Part::Outside && (e.type == InputEvent::MouseMove || e.type == InputEvent::PointerLeave))
            editor.pressShine.update(bounds(), {e.x, e.y});
        switch (e.type) {
        case InputEvent::Cancel:
            cancelPress();
            return false;
        case InputEvent::PointerLeave:
            state_.hovered = state_.pressed = false;
            return capture_ != Part::Outside;
        case InputEvent::MouseDown:
            cancelPress();
            capture_ = hit({e.x, e.y});
            if (capture_ == Part::Outside) return !endEditing();
            if (capture_ == Part::Text) {
                focus();
                if (!state_.focused || !editor.isSelectable) { cancelPress(); return false; }
                auto anchor = editor.selAnchor, caret = editor.caret;
                editor.handleMouseDown(e.x, e.clickCount, e.shift, seconds);
                selectionChanged(anchor, caret);
            }
            editor.pressShine.update(bounds(), {e.x, e.y});
            state_.hovered = state_.pressed = true;
            return true;
        case InputEvent::MouseMove: {
            Part current = hit({e.x, e.y});
            state_.hovered = current != Part::Outside;
            state_.pressed = state_.hovered && current == capture_;
            if (capture_ == Part::Text) {
                auto anchor = editor.selAnchor, caret = editor.caret;
                editor.handleMouseDrag(e.x, seconds);
                selectionChanged(anchor, caret);
            }
            return capture_ != Part::Outside;
        }
        case InputEvent::MouseUp: {
            if (capture_ == Part::Outside) return false;
            auto part = capture_;
            cancelPress();
            auto current = hit({e.x, e.y});
            state_.hovered = current != Part::Outside;
            if (current != part) return true;
            if (part == Part::Clear) {
                focus();
                if (!state_.focused) return true;
                auto anchor = editor.selAnchor, caret = editor.caret;
                editor.clear(seconds);
                if (editor.empty()) {
                    clear_ = {};
                    selectionChanged(anchor, caret);
                    changed(false);
                }
            } else if (part == Part::Leading || part == Part::Trailing) {
                auto action = part == Part::Leading ? leading.onClick : trailing.onClick;
                if (action) action();
            }
            return true;
        }
        case InputEvent::KeyDown: {
            if (!state_.focused) return false;
            auto previous = editor.text;
            auto anchor = editor.selAnchor, caret = editor.caret;
            auto result = editor.handleKey(e, seconds);
            selectionChanged(anchor, caret);
            if (result == TextEditAction::Cancelled) {
                dismiss();
                auto action = onCancel;
                if (action) action();
            } else if (result == TextEditAction::Submitted)
                submit();
            else if (previous != editor.text)
                changed(!e.cmd && !e.ctrl && (!e.text.empty() || e.ch >= ' '));
            return result != TextEditAction::None;
        }
        default:
            return false;
        }
    }

    void draw(const ElementContext& ctx, DrawList& out, Renderer& renderer) {
        enforceSecureEntry();
        if (!editor.isSelectable && state_.focused) blur();
        auto r = bounds();
        clear_ = {};
        if (r.w <= 0 || r.h <= 0) {
            blur();
            return;
        }
        auto cfg = config;
        cfg.leadingInset += slot(true).w;
        cfg.trailingInset += slot(false).w;
        auto tc = themeFor(ctx);
        if (!state_.enabled) cfg.textColor = cfg.placeholderColor = tc.textDisabled;
        if (resolveStyle) resolveStyle(cfg, state_);
        if (!state_.enabled || !editor.canEdit()) cfg.showClearButton = false;
        bool focused = state_.focused && ctx.windowActive;
        float hover = state_.enabled && state_.hovered;
        float press = state_.enabled && capture_ != Part::Outside;
        if constexpr (search)
            clear_ = drawGlassSearchBar(ctx, out, renderer, tc, r, editor, focused, focused, cfg.placeholder,
                                        overlay, &cfg, hover, press);
        else
            clear_ = drawTextField(ctx, out, renderer, tc, r, editor, placeholder, focused, {}, -1, -1, hover,
                                   press, -1, overlay, leadingIcon, &cfg);
        auto accessory = [&](const FieldAccessory& part, bool left) {
            auto box = slot(left);
            if (!part.draw || box.w <= 0) return;
            auto state = state_;
            state.hovered = state.enabled && box.contains(ctx.mouse);
            state.pressed = state.hovered && capture_ == (left ? Part::Leading : Part::Trailing);
            part.draw(ctx, out, box, state);
        };
        accessory(leading, true);
        accessory(trailing, false);
        if (drawOverlay) drawOverlay(ctx, out, r, state_);
    }
};

using TextField = BasicTextField<TextFieldConfig>;
using SecureTextField = BasicTextField<TextFieldConfig, true>;
using SearchField = BasicTextField<SearchBarConfig>;

} // namespace lg
