// Included by elements.hpp
#pragma once
#include <array>
#include <compare>
#include <cstdio>
#include <ctime>

namespace lg {

struct DateTimeValue {
    int year = 2026;
    int month = 1;  // 1..12
    int day = 1;    // 1..31
    int hour = 9;   // 0..23
    int minute = 0; // 0..59
    int second = 0; // 0..59

    static constexpr bool isLeapYear(int y) {
        return (y % 4 == 0 && y % 100 != 0) || (y % 400 == 0);
    }
    static constexpr int daysInMonth(int y, int m) {
        constexpr int kDays[12] = {31, 28, 31, 30, 31, 30, 31, 31, 30, 31, 30, 31};
        if (m < 1 || m > 12) return 31;
        if (m == 2 && isLeapYear(y)) return 29;
        return kDays[m - 1];
    }
    constexpr DateTimeValue normalized() const {
        DateTimeValue d = *this;
        d.year = std::clamp(d.year, 1, 9999);
        d.month = std::clamp(d.month, 1, 12);
        d.day = std::clamp(d.day, 1, daysInMonth(d.year, d.month));
        d.hour = std::clamp(d.hour, 0, 23);
        d.minute = std::clamp(d.minute, 0, 59);
        d.second = std::clamp(d.second, 0, 59);
        return d;
    }
    constexpr auto operator<=>(const DateTimeValue&) const = default;
};

enum class DatePickerElements {
    YearMonthDay,
    HourMinute,
    HourMinuteSecond,
    YearMonthDayHourMinute,
};

enum class DateOrder { MDY, DMY, YMD };

struct DatePickerFormat {
    DateOrder dateOrder = DateOrder::MDY;
    std::string dateSeparator = "/";
    std::string timeSeparator = ":";
    bool use24Hour = false;
    std::string amLabel = "AM";
    std::string pmLabel = "PM";

    static DatePickerFormat systemDefault() {
        DatePickerFormat fmt;
        std::tm sample{};
        sample.tm_year = 126; // 2026
        sample.tm_mon = 10;   // Nov (11)
        sample.tm_mday = 25;
        sample.tm_hour = 15;
        sample.tm_min = 4;
        char dateBuf[64]{};
        if (std::strftime(dateBuf, sizeof(dateBuf), "%x", &sample) > 0) {
            std::string s(dateBuf);
            auto pY = s.find("26");
            auto pM = s.find("11");
            auto pD = s.find("25");
            if (pY != std::string::npos && pM != std::string::npos && pD != std::string::npos) {
                if (pY < pM && pM < pD) fmt.dateOrder = DateOrder::YMD;
                else if (pD < pM && pM < pY) fmt.dateOrder = DateOrder::DMY;
                else fmt.dateOrder = DateOrder::MDY;
            }
            if (s.find('.') != std::string::npos) fmt.dateSeparator = ".";
            else if (s.find('-') != std::string::npos) fmt.dateSeparator = "-";
            else fmt.dateSeparator = "/";
        }
        char timeBuf[64]{};
        if (std::strftime(timeBuf, sizeof(timeBuf), "%X", &sample) > 0) {
            std::string t(timeBuf);
            fmt.use24Hour = (t.find("15") != std::string::npos);
        }
        return fmt;
    }
};

struct DatePickerConfig {
    bool drawsBackground = true;
    bool bordered = true;
    bool showFocusRing = true;
    float cornerRadius = 8.0f;
    float fontSize = 13.5f;
    FontWeight fontWeight = FontWeight::Regular;
    float horizontalPadding = 7.0f;
    float segmentPaddingX = 3.0f;
    float height = 28.0f;
    std::optional<Vec4> textColor;
    std::optional<Vec4> separatorColor;
    std::optional<Vec4> highlightColor;
    std::optional<Vec4> highlightTextColor;
    std::optional<Vec4> backgroundColor;
    std::optional<Vec4> borderColor;
    std::optional<Vec4> focusRingColor;
    GlassStyleOverride glass;
};

class DatePicker {
public:
    enum class SegmentKind { Year, Month, Day, Hour, Minute, Second, Meridiem };

    DatePickerConfig config{};
    DatePickerElements elements = DatePickerElements::YearMonthDay;
    DatePickerFormat format = DatePickerFormat::systemDefault();
    Rect frame{};
    bool overlay = false; // Draw into uiOverlayRects + tier 2 when hosted inside a sheet or popover
    std::optional<DateTimeValue> minDate;
    std::optional<DateTimeValue> maxDate;
    std::function<void(const DateTimeValue&)> onChange;

private:
    struct LayoutSegment {
        SegmentKind kind;
        std::string text;
        std::string trailingSep;
        float trailingSepW = 0.0f;
        Rect rect{};
    };

    DateTimeValue value_{};
    ControlState state_{};
    int activeSegment_ = 0;
    std::string digitBuffer_;
    std::vector<LayoutSegment> layoutCache_;

    bool hasDate() const {
        return elements == DatePickerElements::YearMonthDay ||
               elements == DatePickerElements::YearMonthDayHourMinute;
    }
    bool hasTime() const {
        return elements != DatePickerElements::YearMonthDay;
    }
    bool hasSeconds() const {
        return elements == DatePickerElements::HourMinuteSecond;
    }

    std::vector<SegmentKind> activeKinds() const {
        std::vector<SegmentKind> kinds;
        if (hasDate()) {
            switch (format.dateOrder) {
                case DateOrder::MDY:
                    kinds.push_back(SegmentKind::Month);
                    kinds.push_back(SegmentKind::Day);
                    kinds.push_back(SegmentKind::Year);
                    break;
                case DateOrder::DMY:
                    kinds.push_back(SegmentKind::Day);
                    kinds.push_back(SegmentKind::Month);
                    kinds.push_back(SegmentKind::Year);
                    break;
                case DateOrder::YMD:
                    kinds.push_back(SegmentKind::Year);
                    kinds.push_back(SegmentKind::Month);
                    kinds.push_back(SegmentKind::Day);
                    break;
            }
        }
        if (hasTime()) {
            kinds.push_back(SegmentKind::Hour);
            kinds.push_back(SegmentKind::Minute);
            if (hasSeconds()) kinds.push_back(SegmentKind::Second);
            if (!format.use24Hour) kinds.push_back(SegmentKind::Meridiem);
        }
        return kinds;
    }

    std::string formatSegment(SegmentKind kind, const DateTimeValue& v) const {
        char buf[16]{};
        switch (kind) {
            case SegmentKind::Year:   std::snprintf(buf, sizeof(buf), "%04d", v.year); return buf;
            case SegmentKind::Month:  std::snprintf(buf, sizeof(buf), "%02d", v.month); return buf;
            case SegmentKind::Day:    std::snprintf(buf, sizeof(buf), "%02d", v.day); return buf;
            case SegmentKind::Hour: {
                int h = format.use24Hour ? v.hour : ((v.hour % 12 == 0) ? 12 : (v.hour % 12));
                std::snprintf(buf, sizeof(buf), "%02d", h);
                return buf;
            }
            case SegmentKind::Minute: std::snprintf(buf, sizeof(buf), "%02d", v.minute); return buf;
            case SegmentKind::Second: std::snprintf(buf, sizeof(buf), "%02d", v.second); return buf;
            case SegmentKind::Meridiem: return v.hour >= 12 ? format.pmLabel : format.amLabel;
        }
        return "";
    }

    std::string separatorAfter(const std::vector<SegmentKind>& kinds, size_t idx) const {
        if (idx + 1 >= kinds.size()) return "";
        auto cur = kinds[idx];
        auto nxt = kinds[idx + 1];
        bool curDate = (cur == SegmentKind::Year || cur == SegmentKind::Month || cur == SegmentKind::Day);
        bool nxtDate = (nxt == SegmentKind::Year || nxt == SegmentKind::Month || nxt == SegmentKind::Day);
        if (curDate && nxtDate) return format.dateSeparator;
        if (curDate && !nxtDate) return "  ";
        if (nxt == SegmentKind::Meridiem) return " ";
        return format.timeSeparator;
    }

    DateTimeValue clampToRange(DateTimeValue v) const {
        v = v.normalized();
        if (minDate) {
            DateTimeValue lo = minDate->normalized();
            if (v < lo) v = lo;
        }
        if (maxDate) {
            DateTimeValue hi = maxDate->normalized();
            if (v > hi) v = hi;
        }
        return v;
    }

    void commitValue(DateTimeValue next) {
        next = clampToRange(next);
        if (next == value_) return;
        value_ = next;
        auto cb = onChange;
        if (cb) cb(value_);
    }

    void stepSegment(SegmentKind kind, int delta) {
        DateTimeValue v = value_;
        switch (kind) {
            case SegmentKind::Year:
                v.year = std::clamp(v.year + delta, 1, 9999);
                break;
            case SegmentKind::Month:
                v.month += delta;
                while (v.month < 1) { v.month += 12; v.year = std::max(1, v.year - 1); }
                while (v.month > 12) { v.month -= 12; v.year = std::min(9999, v.year + 1); }
                break;
            case SegmentKind::Day: {
                int maxD = DateTimeValue::daysInMonth(v.year, v.month);
                v.day += delta;
                if (v.day < 1) v.day = maxD;
                else if (v.day > maxD) v.day = 1;
                break;
            }
            case SegmentKind::Hour:
                v.hour = (v.hour + delta % 24 + 24) % 24;
                break;
            case SegmentKind::Minute:
                v.minute = (v.minute + delta % 60 + 60) % 60;
                break;
            case SegmentKind::Second:
                v.second = (v.second + delta % 60 + 60) % 60;
                break;
            case SegmentKind::Meridiem:
                v.hour = (v.hour + 12) % 24;
                break;
        }
        commitValue(v);
    }

    void applyDigit(SegmentKind kind, char digit) {
        if (kind == SegmentKind::Meridiem) return;
        int maxDigits = (kind == SegmentKind::Year) ? 4 : 2;
        if ((int)digitBuffer_.size() >= maxDigits) digitBuffer_.clear();
        digitBuffer_.push_back(digit);
        int parsed = 0;
        for (char c : digitBuffer_) parsed = parsed * 10 + (c - '0');

        DateTimeValue v = value_;
        bool advance = false;
        switch (kind) {
            case SegmentKind::Year:
                if (digitBuffer_.size() == 4) {
                    v.year = std::clamp(parsed, 1, 9999);
                    digitBuffer_.clear();
                    advance = true;
                } else {
                    v.year = std::clamp(parsed, 1, 9999);
                }
                break;
            case SegmentKind::Month:
                if (parsed >= 1 && parsed <= 12) {
                    v.month = parsed;
                    if (digitBuffer_.size() == 2 || parsed >= 2) { digitBuffer_.clear(); advance = true; }
                } else if (parsed > 12) {
                    digitBuffer_.assign(1, digit);
                    v.month = std::clamp(digit - '0', 1, 12);
                    if (v.month >= 2) { digitBuffer_.clear(); advance = true; }
                }
                break;
            case SegmentKind::Day: {
                int maxD = DateTimeValue::daysInMonth(v.year, v.month);
                if (parsed >= 1 && parsed <= maxD) {
                    v.day = parsed;
                    if (digitBuffer_.size() == 2 || parsed * 10 > maxD) { digitBuffer_.clear(); advance = true; }
                } else if (parsed > maxD) {
                    digitBuffer_.assign(1, digit);
                    v.day = std::clamp(digit - '0', 1, maxD);
                }
                break;
            }
            case SegmentKind::Hour:
                if (format.use24Hour) {
                    if (parsed <= 23) {
                        v.hour = parsed;
                        if (digitBuffer_.size() == 2 || parsed >= 3) { digitBuffer_.clear(); advance = true; }
                    } else {
                        digitBuffer_.assign(1, digit);
                        v.hour = digit - '0';
                    }
                } else {
                    bool isPm = v.hour >= 12;
                    if (parsed >= 1 && parsed <= 12) {
                        int h24 = (parsed == 12) ? (isPm ? 12 : 0) : (isPm ? parsed + 12 : parsed);
                        v.hour = h24;
                        if (digitBuffer_.size() == 2 || parsed >= 2) { digitBuffer_.clear(); advance = true; }
                    } else if (parsed > 12) {
                        digitBuffer_.assign(1, digit);
                        int single = std::clamp(digit - '0', 1, 12);
                        v.hour = (single == 12) ? (isPm ? 12 : 0) : (isPm ? single + 12 : single);
                    }
                }
                break;
            case SegmentKind::Minute:
                if (parsed <= 59) {
                    v.minute = parsed;
                    if (digitBuffer_.size() == 2 || parsed >= 6) { digitBuffer_.clear(); advance = true; }
                } else {
                    digitBuffer_.assign(1, digit);
                    v.minute = digit - '0';
                }
                break;
            case SegmentKind::Second:
                if (parsed <= 59) {
                    v.second = parsed;
                    if (digitBuffer_.size() == 2 || parsed >= 6) { digitBuffer_.clear(); advance = true; }
                } else {
                    digitBuffer_.assign(1, digit);
                    v.second = digit - '0';
                }
                break;
            case SegmentKind::Meridiem:
                break;
        }
        commitValue(v);
        auto kinds = activeKinds();
        if (advance && activeSegment_ + 1 < (int)kinds.size()) {
            ++activeSegment_;
        }
    }

    void rebuildLayout(const Rect& bounds, Renderer& r) {
        layoutCache_.clear();
        auto kinds = activeKinds();
        float x = bounds.x + config.horizontalPadding;
        float h = std::max(16.0f, bounds.h - 4.0f);
        float y = bounds.y + (bounds.h - h) * 0.5f;
        for (size_t i = 0; i < kinds.size(); ++i) {
            std::string txt = formatSegment(kinds[i], value_);
            std::string sep = separatorAfter(kinds, i);
            float tw = r.measureTextWidth(txt, config.fontSize, config.fontWeight);
            float sw = tw + config.segmentPaddingX * 2.0f;
            float sepW = sep.empty() ? 0.0f : (r.measureTextWidth(sep, config.fontSize, config.fontWeight) + 4.0f);
            LayoutSegment seg{kinds[i], txt, sep, sepW, Rect{x, y, sw, h}};
            layoutCache_.push_back(seg);
            x += sw + sepW;
        }
    }

public:
    DatePicker() = default;
    explicit DatePicker(DatePickerElements elems, DateTimeValue initial = {})
        : elements(elems), value_(initial.normalized()) {}

    const DateTimeValue& value() const { return value_; }
    void setValue(DateTimeValue v) {
        value_ = clampToRange(v);
        digitBuffer_.clear();
    }
    void setRange(std::optional<DateTimeValue> minV, std::optional<DateTimeValue> maxV) {
        minDate = minV;
        maxDate = maxV;
        value_ = clampToRange(value_);
    }

    bool enabled() const { return state_.enabled; }
    void setEnabled(bool on) {
        state_.enabled = on;
        if (!on) { state_.focused = false; state_.hovered = false; state_.pressed = false; }
    }
    bool focused() const { return state_.focused; }
    void setFocused(bool on) {
        if (!state_.enabled) on = false;
        state_.focused = on;
        digitBuffer_.clear();
        auto kinds = activeKinds();
        if (activeSegment_ < 0 || activeSegment_ >= (int)kinds.size()) activeSegment_ = 0;
    }
    int activeSegmentIndex() const { return activeSegment_; }
    SegmentKind activeSegmentKind() const {
        auto kinds = activeKinds();
        if (kinds.empty()) return SegmentKind::Year;
        int idx = std::clamp(activeSegment_, 0, (int)kinds.size() - 1);
        return kinds[(size_t)idx];
    }
    void selectSegment(int idx) {
        auto kinds = activeKinds();
        if (kinds.empty()) { activeSegment_ = 0; return; }
        activeSegment_ = std::clamp(idx, 0, (int)kinds.size() - 1);
        digitBuffer_.clear();
    }

    std::string formattedText() const {
        auto kinds = activeKinds();
        std::string out;
        for (size_t i = 0; i < kinds.size(); ++i) {
            out += formatSegment(kinds[i], value_);
            out += separatorAfter(kinds, i);
        }
        return out;
    }

    Vec2 measureIntrinsicSize(Renderer& r) const {
        auto kinds = activeKinds();
        float totalW = config.horizontalPadding * 2.0f;
        for (size_t i = 0; i < kinds.size(); ++i) {
            std::string txt = formatSegment(kinds[i], value_);
            std::string sep = separatorAfter(kinds, i);
            totalW += r.measureTextWidth(txt, config.fontSize, config.fontWeight) + config.segmentPaddingX * 2.0f;
            if (!sep.empty()) {
                totalW += r.measureTextWidth(sep, config.fontSize, config.fontWeight) + 4.0f;
            }
        }
        return {std::ceil(totalW), config.height};
    }

    bool input(const InputEvent& ev) {
        if (!state_.enabled) return false;
        auto kinds = activeKinds();
        if (kinds.empty()) return false;
        activeSegment_ = std::clamp(activeSegment_, 0, (int)kinds.size() - 1);

        if (ev.type == InputEvent::FocusLost || ev.type == InputEvent::Cancel) {
            state_.focused = false;
            state_.pressed = false;
            digitBuffer_.clear();
            return false;
        }
        if (ev.type == InputEvent::PointerLeave) {
            state_.hovered = false;
            return false;
        }
        if (ev.type == InputEvent::MouseMove) {
            state_.hovered = frame.contains({ev.x, ev.y});
            return false;
        }
        if (ev.type == InputEvent::ContextMenu) {
            return frame.contains({ev.x, ev.y});
        }
        if (ev.type == InputEvent::MouseDown) {
            if (!frame.contains({ev.x, ev.y})) {
                bool wasFocused = state_.focused;
                state_.focused = false;
                digitBuffer_.clear();
                return wasFocused ? false : false;
            }
            state_.focused = true;
            state_.pressed = true;
            digitBuffer_.clear();
            for (size_t i = 0; i < layoutCache_.size(); ++i) {
                if (layoutCache_[i].rect.contains({ev.x, ev.y})) {
                    activeSegment_ = (int)i;
                    return true;
                }
            }
            // Pick nearest segment horizontally when clicking padding/separator
            float bestDist = 1e9f;
            for (size_t i = 0; i < layoutCache_.size(); ++i) {
                float cx = layoutCache_[i].rect.x + layoutCache_[i].rect.w * 0.5f;
                float d = std::fabs(ev.x - cx);
                if (d < bestDist) { bestDist = d; activeSegment_ = (int)i; }
            }
            return true;
        }
        if (ev.type == InputEvent::MouseUp) {
            state_.pressed = false;
            return false;
        }
        if (ev.type == InputEvent::Scroll && state_.focused && frame.contains({ev.x, ev.y})) {
            if (std::fabs(ev.dy) >= 0.5f) {
                digitBuffer_.clear();
                stepSegment(kinds[(size_t)activeSegment_], ev.dy > 0 ? 1 : -1);
                return true;
            }
        }
        if (ev.type == InputEvent::KeyDown && state_.focused) {
            auto curKind = kinds[(size_t)activeSegment_];
            if (ev.keyCode == KeyCode::LeftArrow) {
                digitBuffer_.clear();
                activeSegment_ = (activeSegment_ > 0) ? (activeSegment_ - 1) : ((int)kinds.size() - 1);
                return true;
            }
            if (ev.keyCode == KeyCode::RightArrow) {
                digitBuffer_.clear();
                activeSegment_ = (activeSegment_ + 1 < (int)kinds.size()) ? (activeSegment_ + 1) : 0;
                return true;
            }
            if (ev.keyCode == KeyCode::Tab) {
                digitBuffer_.clear();
                if (ev.shift) {
                    if (activeSegment_ > 0) { --activeSegment_; return true; }
                    return false;
                } else {
                    if (activeSegment_ + 1 < (int)kinds.size()) { ++activeSegment_; return true; }
                    return false;
                }
            }
            if (ev.keyCode == KeyCode::UpArrow) {
                digitBuffer_.clear();
                stepSegment(curKind, 1);
                return true;
            }
            if (ev.keyCode == KeyCode::DownArrow) {
                digitBuffer_.clear();
                stepSegment(curKind, -1);
                return true;
            }
            if (ev.keyCode == KeyCode::Escape || ev.keyCode == KeyCode::Return || ev.keyCode == KeyCode::KeypadEnter) {
                digitBuffer_.clear();
                state_.focused = false;
                return true;
            }
            char c = !ev.text.empty() ? ev.text[0] : ev.ch;
            if (c >= '0' && c <= '9') {
                applyDigit(curKind, c);
                return true;
            }
            if (curKind == SegmentKind::Meridiem && (c == 'a' || c == 'A' || c == 'p' || c == 'P')) {
                DateTimeValue v = value_;
                if ((c == 'a' || c == 'A') && v.hour >= 12) v.hour -= 12;
                if ((c == 'p' || c == 'P') && v.hour < 12)  v.hour += 12;
                commitValue(v);
                return true;
            }
            if (c == '/' || c == '-' || c == '.' || c == ':' || c == ' ') {
                digitBuffer_.clear();
                if (activeSegment_ + 1 < (int)kinds.size()) ++activeSegment_;
                return true;
            }
        }
        return false;
    }

    void draw(const ElementContext& ctx, DrawList& dl, Renderer& r, Rect bounds = {},
              std::optional<bool> overlayOverride = std::nullopt) {
        if (bounds.w > 0 && bounds.h > 0) frame = bounds;
        if (frame.w <= 0 || frame.h <= 0) return;
        rebuildLayout(frame, r);

        bool useOverlay = overlayOverride.value_or(overlay);
        auto& rects = useOverlay ? dl.uiOverlayRects : dl.uiMainRects;
        int tier = useOverlay ? 2 : 1;

        float alpha = state_.enabled ? 1.0f : 0.45f;
        if (config.drawsBackground || config.bordered) {
            Vec4 bg = config.drawsBackground
                ? config.backgroundColor.value_or(
                    ctx.darkMode ? Vec4{1.f, 1.f, 1.f, 0.08f} : Vec4{0.f, 0.f, 0.f, 0.045f})
                : Vec4{0, 0, 0, 0};
            bg.w *= alpha;
            Vec4 border = config.bordered
                ? config.borderColor.value_or(
                    ctx.darkMode ? Vec4{1.f, 1.f, 1.f, 0.16f} : Vec4{0.f, 0.f, 0.f, 0.14f})
                : Vec4{0, 0, 0, 0};
            border.w *= alpha;
            rects.push_back(makeRectCmd(ctx, frame, config.cornerRadius, bg, border,
                                        config.bordered ? 1.0f : 0.0f));
        }

        if (ctx.showButtonFocusRings && config.showFocusRing && state_.focused && state_.enabled) {
            Rect ringRect{frame.x - 1.5f, frame.y - 1.5f, frame.w + 3.0f, frame.h + 3.0f};
            Vec4 ringCol = config.focusRingColor.value_or(Vec4{0.0f, 0.48f, 1.0f, 0.65f});
            rects.push_back(makeRectCmd(ctx, ringRect, config.cornerRadius + 1.5f,
                                        {0, 0, 0, 0}, ringCol, 2.0f));
        }

        Vec4 textCol = config.textColor.value_or(
            ctx.darkMode ? Vec4{1.f, 1.f, 1.f, 0.92f} : Vec4{0.10f, 0.10f, 0.12f, 0.92f});
        textCol.w *= alpha;
        Vec4 sepCol = config.separatorColor.value_or(
            ctx.darkMode ? Vec4{1.f, 1.f, 1.f, 0.55f} : Vec4{0.10f, 0.10f, 0.12f, 0.55f});
        sepCol.w *= alpha;
        Vec4 hlBg = config.highlightColor.value_or(Vec4{0.0f, 0.48f, 1.0f, 0.85f});
        Vec4 hlTxt = config.highlightTextColor.value_or(Vec4{1.f, 1.f, 1.f, 1.f});

        float textY = frame.center().y;
        Vec4 clip{frame.x, frame.y, frame.w, frame.h};
        for (size_t i = 0; i < layoutCache_.size(); ++i) {
            const auto& seg = layoutCache_[i];
            bool selected = state_.focused && state_.enabled && (int)i == activeSegment_;
            if (selected) {
                rects.push_back(makeRectCmd(ctx, seg.rect, 4.5f, hlBg, {}, 0.0f, {}, 0.0f, 0.0f, clip));
            }
            putTextCmd(ctx, dl, seg.text, seg.rect.x + config.segmentPaddingX, textY,
                       config.fontSize, config.fontWeight, selected ? hlTxt : textCol, 0, tier, clip);
            if (!seg.trailingSep.empty()) {
                putTextCmd(ctx, dl, seg.trailingSep, seg.rect.right() + seg.trailingSepW * 0.5f, textY,
                           config.fontSize, config.fontWeight, sepCol, 1, tier, clip);
            }
        }
    }
};

} // namespace lg
