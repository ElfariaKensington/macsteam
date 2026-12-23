#pragma once
#include "math_types.hpp"
#include <atomic>
#include <cstring>
#include <filesystem>
#include <fstream>
#include <memory>
#include <span>
#include <vector>

#define LG_HAS_IMAGE_REVISION 1

namespace lg {

enum class PixelFormat { RGBA8, BGRA8, PremultipliedRGBA8, PremultipliedBGRA8 };
enum class ImageScale { Fit, Fill, Stretch };
enum class ImageLayer { Backdrop, Main, Overlay };

struct ImageStyle {
    bool operator==(const ImageStyle&) const = default;
    ImageLayer layer = ImageLayer::Main;
    ImageScale scale = ImageScale::Fit;
    float opacity = 1;
    float radius = 0;
    Vec4 clipRect{}; // logical points, zero for no additional clip
    Vec4 tint{1,1,1,1};
    Rect source{}; // top-left pixel coordinates, zero for the whole image
};

struct NativeImageSurface {
    virtual ~NativeImageSurface() = default;
    virtual void* metalTexture() const { return nullptr; }
    virtual void* nativeHandle() const { return nullptr; }
    virtual bool readPixelsRGBA(std::vector<uint8_t>& outRgba) const { return false; }
    virtual bool readTopRowsRGBA(int maxRows, std::vector<uint8_t>& outRgba) const { return false; }
    virtual bool sampleMeaningful() const { return true; }
    virtual void waitReady() const {}
};

namespace detail {
inline bool validImageSize(size_t w, size_t h) {
    return w && h && w <= 16384 && h <= 16384 && w*h <= 64u*1024*1024;
}
// A replacement image of the same size must never match an earlier paint.
// A serial also lets frame caches release the underlying texture immediately.
inline uint64_t nextImageRevision() {
    static std::atomic<uint64_t> serial{0};
    return serial.fetch_add(1, std::memory_order_relaxed) + 1;
}
struct ImageData {
    int width, height;
    uint64_t revision = 0;
    mutable std::vector<uint8_t> pixels; // premultiplied, top row first
    bool bgraStorage = false;
    mutable std::vector<uint8_t> rgbaCache;
    std::shared_ptr<NativeImageSurface> surface;
    mutable bool pixelsDirty = false;
};
inline void bgraToRgba(std::span<const uint8_t> source, std::span<uint8_t> destination) {
    const size_t count = std::min(source.size(), destination.size()) / 4;
    for (size_t i = 0; i < count; ++i) {
        uint32_t value;
        std::memcpy(&value, source.data() + i * 4, 4);
        value = (value & 0xff00ff00u) | ((value & 0x00ff0000u) >> 16) | ((value & 0x000000ffu) << 16);
        std::memcpy(destination.data() + i * 4, &value, 4);
    }
}
template<class T> class ImageCache;
}

// Copies share pixels. Update on the rendering thread before building the frame.
class Image {
    std::shared_ptr<detail::ImageData> data_;
    template<class T> friend class detail::ImageCache;
    friend Image loadImage(std::span<const uint8_t>);
public:
    explicit operator bool() const { return bool(data_); }
    int width() const { return data_ ? data_->width : 0; }
    int height() const { return data_ ? data_->height : 0; }
    uint64_t revision() const { return data_ ? data_->revision : 0; }
    // Borrowed until the next update. Never reads a GPU surface or converts channels.
    std::span<const uint8_t> bgraPixels() const {
        return hasNativeBGRAStorage() ? std::span<const uint8_t>(data_->pixels) : std::span<const uint8_t>{};
    }
    bool hasNativeSurface() const { return data_ && data_->surface; }
    bool hasNativeBGRAStorage() const { return data_ && data_->bgraStorage; }
    std::shared_ptr<NativeImageSurface> nativeSurface() const { return data_ ? data_->surface : nullptr; }
    std::span<const uint8_t> pixels() const {
        if (!data_) return {};
        if (data_->surface && data_->pixelsDirty) {
            if (data_->surface->readPixelsRGBA(data_->pixels))
                data_->pixelsDirty = false;
        }
        if (data_->bgraStorage) {
            auto& rgba = data_->rgbaCache;
            if (rgba.empty() && !data_->pixels.empty()) {
                rgba.resize(data_->pixels.size());
                detail::bgraToRgba(data_->pixels, rgba);
            }
            return std::span<const uint8_t>(rgba);
        }
        return std::span<const uint8_t>(data_->pixels);
    }
    bool readTopRowsRGBA(int maxRows, std::vector<uint8_t>& outRgba) const {
        if (!data_ || maxRows <= 0) return false;
        const int rows = maxRows < data_->height ? maxRows : data_->height;
        if (data_->surface && data_->pixelsDirty)
            return data_->surface->readTopRowsRGBA(rows, outRgba);
        const size_t bytes = size_t(data_->width) * size_t(rows) * 4u;
        if (data_->pixels.size() < bytes) return false;
        if (data_->bgraStorage) {
            outRgba.resize(bytes);
            detail::bgraToRgba(std::span(data_->pixels).first(bytes), outRgba);
        } else {
            outRgba.assign(data_->pixels.begin(), data_->pixels.begin() + std::ptrdiff_t(bytes));
        }
        return true;
    }
    bool sampleMeaningful() const {
        if (!data_) return false;
        if (data_->surface && data_->pixelsDirty) return data_->surface->sampleMeaningful();
        return !data_->pixels.empty();
    }
    bool updateNativeSurface(int w, int h, std::shared_ptr<NativeImageSurface> surface) {
        if (!surface || !detail::validImageSize(w, h)) return false;
        if (!data_ || data_->width != w || data_->height != h) {
            data_ = std::make_shared<detail::ImageData>();
            data_->width = w;
            data_->height = h;
        }
        data_->surface = std::move(surface);
        data_->bgraStorage = false;
        data_->rgbaCache.clear();
        data_->pixelsDirty = true;
        data_->revision = detail::nextImageRevision();
        return true;
    }
    static Image fromNativeSurface(int w, int h, std::shared_ptr<NativeImageSurface> surface) {
        Image result;
        if (!result.updateNativeSurface(w, h, std::move(surface))) return {};
        return result;
    }

#if defined(_WIN32)
    // Exchange a complete, tightly packed CEF paint for the previous allocation.
    // Keep the image identity on same-size updates so D3D can reuse its texture.
    bool exchangeBGRA(int w, int h, std::vector<uint8_t>& bytes) {
        if (!detail::validImageSize(w, h) || bytes.size() != size_t(w) * h * 4) return false;
        if (!data_ || width() != w || height() != h) {
            data_ = std::make_shared<detail::ImageData>();
            data_->width = w;
            data_->height = h;
        }
        data_->pixels.swap(bytes);
        data_->surface.reset();
        data_->pixelsDirty = false;
        data_->bgraStorage = true;
        data_->rgbaCache.clear();
        data_->revision = detail::nextImageRevision();
        return true;
    }
#endif

    // A failed update preserves the previous pixels. Use fromPixels again on resize.
    bool update(std::span<const uint8_t> bytes, PixelFormat format = PixelFormat::RGBA8, size_t stride = 0) {
        if (!data_) return false;
        const size_t row = size_t(width())*4;
        if (!stride) stride = row;
        if (stride < row || bytes.size() < row || size_t(height()-1) > (bytes.size()-row)/stride) return false;
        const bool bgra = format == PixelFormat::BGRA8 || format == PixelFormat::PremultipliedBGRA8;
        const bool premultiplied = format == PixelFormat::PremultipliedRGBA8 || format == PixelFormat::PremultipliedBGRA8;
        auto& pixels = data_->pixels;
        data_->rgbaCache.clear();
#if defined(_WIN32)
        // D3D11 can sample BGRA directly. Preserve premultiplied CEF buffers
        // in their native channel order and convert only CPU pixel consumers.
        data_->bgraStorage = format == PixelFormat::PremultipliedBGRA8;
#else
        data_->bgraStorage = false;
#endif
        pixels.resize(row*height());
        for (int y=0; y<height(); ++y) {
            auto src = bytes.data()+y*stride;
            auto dst = pixels.data()+y*row;
            if (format == PixelFormat::PremultipliedRGBA8 || data_->bgraStorage) {
                std::memcpy(dst,src,row);
                continue;
            }
            if (format == PixelFormat::PremultipliedBGRA8) {
                const auto* s32 = reinterpret_cast<const uint32_t*>(src);
                auto* d32 = reinterpret_cast<uint32_t*>(dst);
                const size_t count = size_t(width());
                for (size_t i = 0; i < count; ++i) {
                    const uint32_t v = s32[i];
                    d32[i] = (v & 0xFF00FF00u) | ((v & 0x00FF0000u) >> 16) | ((v & 0x000000FFu) << 16);
                }
                continue;
            }
            for (size_t x=0; x<row; x+=4) {
                const auto* p = src+x;
                auto channel = [&](int i) { return premultiplied ? p[i] : uint8_t((p[i]*p[3]+127)/255); };
                dst[x] = channel(bgra ? 2 : 0);
                dst[x+1] = channel(1);
                dst[x+2] = channel(bgra ? 0 : 2);
                dst[x+3] = p[3];
            }
        }
        data_->surface.reset();
        data_->pixelsDirty = false;
        data_->revision = detail::nextImageRevision();
        return true;
    }

    static Image fromPixels(int w, int h, std::span<const uint8_t> bytes,
                            PixelFormat format = PixelFormat::RGBA8, size_t stride = 0) {
        if (!detail::validImageSize(w,h)) return {};
        Image result;
        result.data_ = std::make_shared<detail::ImageData>();
        result.data_->width=w;
        result.data_->height=h;
        if (!result.update(bytes,format,stride)) return {};
        return result;
    }
};

// PNG is supported on all backends. Input bytes may be released after return.
Image loadImage(std::span<const uint8_t> encoded);
inline Image loadImageFile(const std::filesystem::path& path) {
    std::ifstream stream(path, std::ios::binary | std::ios::ate);
    const std::streamoff size = stream.tellg();
    if (size <= 0 || size > 128*1024*1024) return {};
    std::vector<uint8_t> encoded(static_cast<size_t>(size));
    if (!stream.seekg(0).read(reinterpret_cast<char*>(encoded.data()),size)) return {};
    return loadImage(encoded);
}

struct ImageCall {
    Image image;
    Rect frame;
    ImageStyle style;
    size_t afterRects;
    float inactive = 0;
    bool dark = false;
};
} // namespace lg
