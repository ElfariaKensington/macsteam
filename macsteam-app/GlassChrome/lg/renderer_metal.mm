#import <Metal/Metal.h>
#import <QuartzCore/CAMetalLayer.h>
#import <Cocoa/Cocoa.h>
#import <CoreText/CoreText.h>
#import <ImageIO/ImageIO.h>
#import <UniformTypeIdentifiers/UniformTypeIdentifiers.h>

#include "renderer.hpp"
#include "image_renderer.inl"
#include "frame_history.hpp"
#include "sf_icons.hpp"
#include <unordered_map>
#include <algorithm>
#include <cstdio>
#include <cstdlib>
#include <cstring>

namespace lg {

Image loadImage(std::span<const uint8_t> encoded) {
    if (encoded.empty() || encoded.size() > 128u*1024*1024) return {};
    @autoreleasepool {
        NSData* data = [NSData dataWithBytesNoCopy:const_cast<uint8_t*>(encoded.data())
                                            length:encoded.size() freeWhenDone:NO];
        CGImageSourceRef src = CGImageSourceCreateWithData((__bridge CFDataRef)data,nullptr);
        if (!src) return {};
        NSDictionary* props = CFBridgingRelease(CGImageSourceCopyPropertiesAtIndex(src,0,nullptr));
        size_t w = [props[(__bridge NSString*)kCGImagePropertyPixelWidth] unsignedIntegerValue];
        size_t h = [props[(__bridge NSString*)kCGImagePropertyPixelHeight] unsignedIntegerValue];
        CGImageRef bitmap = detail::validImageSize(w,h) ? CGImageSourceCreateImageAtIndex(src,0,nullptr) : nullptr;
        CFRelease(src);
        if (!bitmap) return {};
        Image image;
        image.data_ = std::make_shared<detail::ImageData>();
        auto& dst = *image.data_;
        dst.width = int(w);
        dst.height = int(h);
        dst.pixels.resize(w*h*4);
        auto cs = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
        auto context = CGBitmapContextCreate(dst.pixels.data(),w,h,8,w*4,cs,
                    CGBitmapInfo(kCGImageAlphaPremultipliedLast) | kCGBitmapByteOrder32Big);
        CGColorSpaceRelease(cs);
        if (!context) { CGImageRelease(bitmap); return {}; }
        CGContextDrawImage(context,CGRectMake(0,0,w,h),bitmap);
        CGContextRelease(context);
        CGImageRelease(bitmap);
        dst.revision = detail::nextImageRevision();
        return image;
    }
}

struct TextRunKey {
    std::string text;
    int size10; // sizePt * 10
    uint8_t weight;
    uint8_t toolbarCoverage;
    bool operator==(const TextRunKey& o) const {
        return size10 == o.size10 && weight == o.weight && toolbarCoverage == o.toolbarCoverage && text == o.text;
    }
};

struct TextRunKeyHash {
    size_t operator()(const TextRunKey& k) const {
        size_t h = std::hash<std::string>{}(k.text);
        h ^= (size_t)k.size10 * 2654435761u + 0x9e3779b9 + (h << 6) + (h >> 2);
        h ^= (size_t)k.toolbarCoverage << 16;
        h ^= (size_t)k.weight * 1315423911u;
        return h;
    }
};

struct CachedTextRun {
    float u0, v0, u1, v1;
    float wPt, hPt;
    float baselineOffsetPt;
    // Only mixed-color lines need an additional texture. Monochrome
    // labels and symbols continue to share the single-channel atlas.
    id<MTLTexture> colorLine = nil;
};

struct BlurParamsGPU {
    float texelW, texelH;
    float offset;
    float pad0;
};

struct TextUniformsGPU {
    float viewportW;
    float viewportH;
};

struct SharedTextAtlas {
    static constexpr int kInitialAtlasSize = 2048;
    static constexpr int kMaxAtlasSize = 4096;
    int atlasSize = kInitialAtlasSize;
    id<MTLTexture> texture = nil;
    int penX = 2;
    int penY = 2;
    int rowH = 0;
    std::unordered_map<TextRunKey, CachedTextRun, TextRunKeyHash> cache;

    void allocateTexture(id<MTLDevice> device, bool grow = false) {
        if (grow && atlasSize < kMaxAtlasSize) atlasSize = std::min(kMaxAtlasSize, atlasSize * 2);
        MTLTextureDescriptor* ad = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatR8Unorm
                                                                                      width:atlasSize
                                                                                     height:atlasSize
                                                                                  mipmapped:NO];
        ad.usage = MTLTextureUsageShaderRead;
        ad.storageMode = MTLStorageModeShared;
        texture = [device newTextureWithDescriptor:ad];
        penX = 2;
        penY = 2;
        rowH = 0;
        cache.clear();
    }
};

struct ImageTexture { id<MTLTexture> value = nil; };

struct SharedMetalState {
    id<MTLDevice> device = nil;
    id<MTLCommandQueue> queue = nil;
    id<MTLRenderPipelineState> pipeBackdrop = nil;
    id<MTLRenderPipelineState> pipeKawaseDown = nil;
    id<MTLRenderPipelineState> pipeKawaseUp = nil;
    id<MTLRenderPipelineState> pipePopupSource = nil;
    id<MTLRenderPipelineState> pipeGlass = nil;
    id<MTLRenderPipelineState> pipeImage = nil;
    id<MTLRenderPipelineState> pipeUIRect = nil;
    id<MTLRenderPipelineState> pipeBlit = nil;
    id<MTLRenderPipelineState> pipeColorText = nil;
    id<MTLRenderPipelineState> pipeText = nil;
    id<MTLTexture> solidDarkWidgetTex = nil;
    id<MTLTexture> solidLightWidgetTex = nil;
    std::unordered_map<int, std::unique_ptr<SharedTextAtlas>> textAtlases;
    std::unordered_map<uint64_t, NSFont*> fontCache;
    detail::ImageCache<ImageTexture> imageCache;
    bool initialized = false;

    SharedTextAtlas& atlasForScale(float scale) {
        int key = std::max(50, (int)std::round(scale * 100.0f));
        auto& ptr = textAtlases[key];
        if (!ptr) {
            ptr = std::make_unique<SharedTextAtlas>();
            ptr->allocateTexture(device);
        }
        return *ptr;
    }

    NSFont* fontFor(int size10, uint8_t weight, NSFontWeight nsWeight) {
        uint64_t key = (uint64_t(uint32_t(size10)) << 8) | uint64_t(weight);
        auto it = fontCache.find(key);
        if (it != fontCache.end()) return it->second;
        NSFont* f = [NSFont systemFontOfSize:float(size10) * 0.1f weight:nsWeight];
        if (f) fontCache.emplace(key, f);
        return f;
    }
};

static SharedMetalState& sharedMetalState();

struct MetalRenderer::Impl {
    detail::FrameHistory history, popupHistory;
    std::vector<detail::BlurRegion> parentBlurs;
    detail::GlassInputCache inputCache;
    id<MTLDevice> device = nil;
    id<MTLCommandQueue> queue = nil;
    CAMetalLayer* layer = nil;

    id<MTLRenderPipelineState> pipeBackdrop = nil;
    id<MTLRenderPipelineState> pipeKawaseDown = nil;
    id<MTLRenderPipelineState> pipeKawaseUp = nil;
    id<MTLRenderPipelineState> pipeGlass = nil;
    id<MTLRenderPipelineState> pipeUIRect = nil;
    id<MTLRenderPipelineState> pipeText = nil;
    id<MTLRenderPipelineState> pipeColorText = nil;
    id<MTLRenderPipelineState> pipePopupSource = nil;
    id<MTLRenderPipelineState> pipeBlit = nil;

    // Allocate only the passes a window uses. Retain the targets until resize.
    id<MTLTexture> sceneTex = nil;
    id<MTLTexture> midSceneTex = nil;
    id<MTLTexture> chromeSceneTex = nil;
    using BlurTargets = std::array<id<MTLTexture>, detail::BlurPlan::TargetCount>;
    BlurTargets sceneBlur{}, popupBlur{};
    id<MTLTexture> popupSource = nil;
    bool hasParentSnapshot = false;
    bool solidBackdrop = false;
    uint64_t sceneGen = 0;

    struct PendingBackdrop {
        bool dirty = false;
        bool dark = false;
        id<MTLTexture> tex = nil;
        int w = 0, h = 0;
        float vpW = 0, vpH = 0, backdropPtH = 0;
    } pendingBackdrop;
    std::array<id<MTLTexture>, 3> backdropRing{};
    int backdropRingIdx = 0;

    bool hasCachedLayer1 = false;
    uint64_t cachedLayer1SceneGen = 0;
    detail::BlurRegion cachedPopupBlur{};
    std::vector<GlassCmdGPU> cachedLayer0Intersecting;

    // Shared CoreText atlas pointer (keyed by backing scale in SharedMetalState)
    SharedTextAtlas* atlas = nullptr;

    int pixelW = 0;
    int pixelH = 0;
    float scale = 2.0f;

    std::string pendingCapturePath;
    HDRFrameCompletion pendingHDRCompletion;

    id<MTLTexture> makeTexture(int w, int h, MTLPixelFormat fmt = MTLPixelFormatRGBA16Float) {
        w = std::max(1, w);
        h = std::max(1, h);
        MTLTextureDescriptor* desc = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:fmt
                                                                                        width:w
                                                                                       height:h
                                                                                    mipmapped:NO];
        desc.usage = MTLTextureUsageRenderTarget | MTLTextureUsageShaderRead;
        desc.storageMode = MTLStorageModePrivate;
        return [device newTextureWithDescriptor:desc];
    }

    bool ensureTarget(id<MTLTexture> __strong& texture) {
        if (!texture) texture = makeTexture(pixelW, pixelH);
        return texture != nil;
    }

    void resetTargets(int pw, int ph) {
        pixelW = pw;
        pixelH = ph;
        sceneTex = midSceneTex = chromeSceneTex = nil;
        sceneBlur = {};
        popupSource = nil;
        popupBlur = {};
        backdropRing = {};
        pendingBackdrop = {};
        solidBackdrop = false;
        hasParentSnapshot = false;
        parentBlurs.clear();
        hasCachedLayer1 = false;
    }

    const CachedTextRun& getOrRasterizeText(const std::string& text, float sizePt, FontWeight weight, uint8_t toolbarCoverage = 0) {
        auto& shared = sharedMetalState();
        if (!atlas) atlas = &shared.atlasForScale(scale);
        int size10 = (int)std::round(sizePt * 10.0f);
        TextRunKey key{text, size10, (uint8_t)weight, toolbarCoverage};
        auto it = atlas->cache.find(key);
        if (it != atlas->cache.end()) return it->second;

        NSFontWeight nsWeight = NSFontWeightRegular;
        switch (weight) {
            case FontWeight::Regular:  nsWeight = NSFontWeightRegular;  break;
            case FontWeight::Medium:   nsWeight = NSFontWeightMedium;   break;
            case FontWeight::Semibold: nsWeight = NSFontWeightSemibold; break;
            case FontWeight::Bold:     nsWeight = NSFontWeightBold;     break;
        }

        // Use the same analytic masks as GL and D3D for library artwork.
        if (text.rfind("sf:", 0) == 0 || text.rfind("lg:", 0) == 0) {
            std::vector<uint8_t> alpha;
            int wPx = 0, hPx = 0;
            if (text.rfind("lg:", 0) == 0) {
                sficons::rasterizeSymbol(text.substr(3), sizePt, scale, alpha, wPx, hPx);
            } else {
                NSString* symName = [NSString stringWithUTF8String:text.c_str() + 3];
                NSImageSymbolConfiguration* cfg = [NSImageSymbolConfiguration configurationWithPointSize:sizePt weight:nsWeight];
                NSImage* img = [[NSImage imageWithSystemSymbolName:symName accessibilityDescription:nil] imageWithSymbolConfiguration:cfg];
                if (img) {
                    NSSize sz = img.size;
                    float padPt = 2.0f;
                    wPx = std::max(2, (int)std::ceil((sz.width + padPt * 2.0) * scale));
                    hPx = std::max(2, (int)std::ceil((sz.height + padPt * 2.0) * scale));
                    std::vector<uint8_t> rgba((size_t)wPx * hPx * 4, 0);
                    CGColorSpaceRef cs = CGColorSpaceCreateDeviceRGB();
                    CGContextRef ctx = CGBitmapContextCreate(rgba.data(), wPx, hPx, 8, wPx * 4, cs,
                                                             (uint32_t)kCGImageAlphaPremultipliedLast | (uint32_t)kCGBitmapByteOrder32Big);
                    CGContextScaleCTM(ctx, scale, scale);
                    NSGraphicsContext* prev = [NSGraphicsContext currentContext];
                    [NSGraphicsContext setCurrentContext:[NSGraphicsContext graphicsContextWithCGContext:ctx flipped:NO]];
                    [img drawInRect:NSMakeRect(padPt, padPt, sz.width, sz.height) fromRect:NSZeroRect operation:NSCompositingOperationSourceOver fraction:1.0];
                    [NSGraphicsContext setCurrentContext:prev];
                    CGContextRelease(ctx);
                    CGColorSpaceRelease(cs);

                    alpha.resize((size_t)wPx * hPx);
                    for (size_t i = 0; i < alpha.size(); ++i) alpha[i] = rgba[i * 4 + 3];
                } else {
                    sficons::rasterizeSymbol(text.substr(3), sizePt, scale, alpha, wPx, hPx);
                }
            }
            if (atlas->penX + wPx + 2 >= atlas->atlasSize) { atlas->penX = 2; atlas->penY += atlas->rowH + 2; atlas->rowH = 0; }
            if (atlas->penY + hPx + 2 >= atlas->atlasSize) { atlas->allocateTexture(device, true); }
            const float invAtlas = 1.0f / (float)atlas->atlasSize;

            [atlas->texture replaceRegion:MTLRegionMake2D(atlas->penX, atlas->penY, wPx, hPx) mipmapLevel:0 withBytes:alpha.data() bytesPerRow:wPx];

            CachedTextRun run{};
            run.u0 = (float)atlas->penX * invAtlas;
            run.v0 = (float)atlas->penY * invAtlas;
            run.u1 = (float)(atlas->penX + wPx) * invAtlas;
            run.v1 = (float)(atlas->penY + hPx) * invAtlas;
            run.wPt = wPx / scale;
            run.hPt = hPx / scale;
            run.baselineOffsetPt = run.hPt * 0.5f;
            atlas->penX += wPx + 2;
            atlas->rowH = std::max(atlas->rowH, hPx);
            auto [insIt, _] = atlas->cache.emplace(std::move(key), run);
            return insIt->second;
        }

        NSFont* font = shared.fontFor(size10, (uint8_t)weight, nsWeight);
        NSString* str = [NSString stringWithUTF8String:text.c_str()];
        if (!str) str = @"";
        NSDictionary* attrs = @{
            NSFontAttributeName: font,
            NSForegroundColorAttributeName: [NSColor whiteColor]
        };
        // Strengthen the ink without changing glyph advances or truncation.
        if (toolbarCoverage && scale >= 1.5f && weight == FontWeight::Regular) {
            attrs = @{ NSFontAttributeName: font, NSForegroundColorAttributeName: [NSColor whiteColor],
                       NSStrokeWidthAttributeName: @(toolbarCoverage == 2 ? -1.30 : -0.94) };
        }
        NSAttributedString* astr = [[NSAttributedString alloc] initWithString:str attributes:attrs];
        CTLineRef line = CTLineCreateWithAttributedString((__bridge CFAttributedStringRef)astr);
        CGFloat ascent = 0, descent = 0, leading = 0;
        double widthPt = CTLineGetTypographicBounds(line, &ascent, &descent, &leading);

        float padPt = 2.0f;
        int wPx = std::max(2, (int)std::ceil((widthPt + padPt * 2.0) * scale));
        int hPx = std::max(2, (int)std::ceil((ascent + descent + padPt * 2.0) * scale));
        wPx = std::min(wPx, SharedTextAtlas::kMaxAtlasSize - 4);
        hPx = std::min(hPx, SharedTextAtlas::kMaxAtlasSize - 4);
        if (wPx + 4 >= atlas->atlasSize || hPx + 4 >= atlas->atlasSize) {
            atlas->allocateTexture(device, true);
        }

        if (atlas->penX + wPx + 2 >= atlas->atlasSize) {
            atlas->penX = 2;
            atlas->penY += atlas->rowH + 2;
            atlas->rowH = 0;
        }
        if (atlas->penY + hPx + 2 >= atlas->atlasSize) {
            // Allocate a fresh atlas texture so in-flight GPU work never reads overwritten glyphs.
            atlas->allocateTexture(device, true);
        }

        CFArrayRef runs = CTLineGetGlyphRuns(line);
        bool hasColor = false;
        for (CFIndex i = 0; i < CFArrayGetCount(runs); ++i) {
            auto glyphs = (CTRunRef)CFArrayGetValueAtIndex(runs, i);
            auto fontRef = (CTFontRef)CFDictionaryGetValue(CTRunGetAttributes(glyphs), kCTFontAttributeName);
            if (fontRef && (CTFontGetSymbolicTraits(fontRef) & kCTFontTraitColorGlyphs)) {
                hasColor = true;
                break;
            }
        }
        if (hasColor) {
            // Preserve emoji in tab titles. Ordinary white glyphs in the same
            // line are tinted by color_text_frag at draw time.
            std::vector<uint8_t> rgba((size_t)wPx * hPx * 4);
            auto cs = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
            auto ctx = CGBitmapContextCreate(rgba.data(), wPx, hPx, 8, wPx*4, cs,
                (uint32_t)kCGImageAlphaPremultipliedLast | (uint32_t)kCGBitmapByteOrder32Big);
            CGContextSetShouldSmoothFonts(ctx, !toolbarCoverage || scale < 1.5f);
            CGContextScaleCTM(ctx, scale, scale);
            CGContextSetTextPosition(ctx, padPt, descent + padPt);
            CTLineDraw(line, ctx);
            CGContextRelease(ctx);
            CGColorSpaceRelease(cs);
            CFRelease(line);
            auto desc = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatRGBA8Unorm
                width:wPx height:hPx mipmapped:NO];
            desc.storageMode = MTLStorageModeShared;
            CachedTextRun run{};
            run.colorLine = [device newTextureWithDescriptor:desc];
            [run.colorLine replaceRegion:MTLRegionMake2D(0,0,wPx,hPx) mipmapLevel:0
                               withBytes:rgba.data() bytesPerRow:wPx*4];
            run.u1 = run.v1 = 1;
            run.wPt = wPx / scale;
            run.hPt = hPx / scale;
            // Charge these lines against the same pixel budget as mask runs.
            atlas->penX += wPx + 2;
            atlas->rowH = std::max(atlas->rowH, hPx);
            return atlas->cache.emplace(std::move(key), run).first->second;
        }
        std::vector<uint8_t> pixels((size_t)wPx * hPx, 0);
        CGColorSpaceRef gray = CGColorSpaceCreateDeviceGray();
        CGContextRef ctx = CGBitmapContextCreate(pixels.data(), wPx, hPx, 8, wPx, gray, kCGImageAlphaNone);
        CGContextSetAllowsAntialiasing(ctx, true);
        CGContextSetShouldAntialias(ctx, true);
        // Use grayscale coverage for Retina masks. Subpixel smoothing on a gray
        // bitmap overweights small regular labels after the second compositing pass.
        CGContextSetAllowsFontSmoothing(ctx, !toolbarCoverage || scale < 1.5f);
        CGContextSetShouldSmoothFonts(ctx, !toolbarCoverage || scale < 1.5f);
        CGContextScaleCTM(ctx, scale, scale);
        CGContextSetTextPosition(ctx, padPt, descent + padPt);
        CTLineDraw(line, ctx);
        CGContextRelease(ctx);
        CGColorSpaceRelease(gray);
        CFRelease(line);

        MTLRegion region = MTLRegionMake2D(atlas->penX, atlas->penY, wPx, hPx);
        [atlas->texture replaceRegion:region mipmapLevel:0 withBytes:pixels.data() bytesPerRow:wPx];

        const float invAtlas = 1.0f / (float)atlas->atlasSize;
        CachedTextRun run{};
        run.u0 = (float)atlas->penX * invAtlas;
        run.v0 = (float)atlas->penY * invAtlas;
        run.u1 = (float)(atlas->penX + wPx) * invAtlas;
        run.v1 = (float)(atlas->penY + hPx) * invAtlas;
        run.wPt = wPx / scale;
        run.hPt = hPx / scale;
        run.baselineOffsetPt = (float)(ascent + padPt);

        atlas->penX += wPx + 2;
        atlas->rowH = std::max(atlas->rowH, hPx);

        auto [insIt, _] = atlas->cache.emplace(std::move(key), run);
        return insIt->second;
    }

    bool runBlurPyramid(id<MTLCommandBuffer> cb, id<MTLTexture> source, BlurTargets& blur,
                        detail::BlurRegion region = {}, bool popover = false, bool preserveExisting = false) {
        const int w = int(source.width), h = int(source.height);
        const detail::BlurPlan plan(w, h, scale, region, popover, true);
        auto rp = [MTLRenderPassDescriptor renderPassDescriptor];
        auto color = rp.colorAttachments[0];
        color.loadAction = preserveExisting ? MTLLoadActionLoad : MTLLoadActionDontCare;
        color.storeAction = MTLStoreActionStore;
        for (const auto& p : plan.steps()) {
            if (!blur[p.dst]) {
                const int div = detail::BlurPlan::divisor(p.dst);
                blur[p.dst] = makeTexture(w / div, h / div);
                if (!blur[p.dst]) return false;
            }
            auto src = p.src == detail::BlurPlan::Source ? source : blur[p.src];
            color.texture = blur[p.dst];
            auto enc = [cb renderCommandEncoderWithDescriptor:rp];
            [enc setRenderPipelineState:p.up ? pipeKawaseUp : pipeKawaseDown];
            [enc setFragmentTexture:src atIndex:0];
            BlurParamsGPU bp{1.f / src.width, 1.f / src.height, p.offset, 0.f};
            [enc setFragmentBytes:&bp length:sizeof(bp) atIndex:0];
            p.drawRegions([&](int x0, int y0, int x1, int y1) {
                [enc setScissorRect:MTLScissorRect{NSUInteger(x0), NSUInteger(y0),
                                                   NSUInteger(x1 - x0), NSUInteger(y1 - y0)}];
                [enc drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:3];
            });
            [enc endEncoding];
        }
        return true;
    }

    void encodeTexts(id<MTLRenderCommandEncoder> enc,
                     std::span<const DrawList::TextCall> calls,
                     int tier, float vpW, float vpH) {
        if (calls.empty()) return;
        id<MTLTexture> bound = nil;
        TextUniformsGPU tu{vpW, vpH};
        const MTLScissorRect full{0, 0, NSUInteger(pixelW), NSUInteger(pixelH)};
        MTLScissorRect active = full;
        // Keep inline vertex data below Metal's 4 KiB limit. Preserve draw
        // order and flush before a clip, color line or atlas page change.
        constexpr size_t capacity = 4096 / (6 * sizeof(TextVertexGPU)) * 6;
        TextVertexGPU vertices[capacity];
        size_t count = 0;
        auto flush = [&] {
            if (!count) return;
            [enc setVertexBytes:vertices length:count * sizeof(TextVertexGPU) atIndex:0];
            [enc drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:count];
            count = 0;
        };
        for (const auto& tc : calls) {
            if (tc.tier != tier || tc.text.empty()) continue;
            const CachedTextRun& run = getOrRasterizeText(tc.text, tc.sizePt, tc.weight, tc.toolbarCoverage ? (tc.tier == 2 ? 2 : 1) : 0);
            float ds = tc.drawScale > 0.01f ? tc.drawScale : 1.0f;
            float wPt = run.wPt * ds;
            float hPt = run.hPt * ds;
            float x0 = tc.x;
            if (tc.align == 1) x0 -= wPt * 0.5f;
            else if (tc.align == 2) x0 -= wPt;
            float y0 = tc.y - hPt * 0.5f;
            if (tc.snapToPixels && std::fabs(ds - 1.0f) < 0.001f) {
                x0 = std::round(x0 * scale) / scale;
                y0 = std::round(y0 * scale) / scale;
            }
            float x1 = x0 + wPt;
            float y1 = y0 + hPt;
            if (x1 < 0.0f || x0 > vpW || y1 < 0.0f || y0 > vpH) continue;

            MTLScissorRect sc = full;
            if (tc.clipRect.z > 0.0f && tc.clipRect.w > 0.0f) {
                if (x1 < tc.clipRect.x || x0 > tc.clipRect.x + tc.clipRect.z ||
                    y1 < tc.clipRect.y || y0 > tc.clipRect.y + tc.clipRect.w) continue;
                sc.x = (NSUInteger)std::max(0.0f, tc.clipRect.x * scale);
                sc.y = (NSUInteger)std::max(0.0f, tc.clipRect.y * scale);
                if (sc.x >= full.width || sc.y >= full.height) continue;
                sc.width  = (NSUInteger)std::min((float)pixelW - sc.x, tc.clipRect.z * scale);
                sc.height = (NSUInteger)std::min((float)pixelH - sc.y, tc.clipRect.w * scale);
                if (sc.width == 0 || sc.height == 0) continue;
            }

            id<MTLTexture> source = run.colorLine ?: atlas->texture;
            const bool clipChanged = sc.x != active.x || sc.y != active.y ||
                                     sc.width != active.width || sc.height != active.height;
            if (count == capacity || clipChanged || bound != source) flush();
            if (clipChanged) {
                [enc setScissorRect:sc];
                active = sc;
            }
            if (bound != source) {
                [enc setRenderPipelineState:run.colorLine ? pipeColorText : pipeText];
                [enc setVertexBytes:&tu length:sizeof(tu) atIndex:1];
                [enc setFragmentTexture:source atIndex:0];
                bound = source;
            }
            TextVertexGPU q[6] = {
                {x0, y0, run.u0, run.v0, tc.color.x, tc.color.y, tc.color.z, tc.color.w},
                {x1, y0, run.u1, run.v0, tc.color.x, tc.color.y, tc.color.z, tc.color.w},
                {x0, y1, run.u0, run.v1, tc.color.x, tc.color.y, tc.color.z, tc.color.w},
                {x1, y0, run.u1, run.v0, tc.color.x, tc.color.y, tc.color.z, tc.color.w},
                {x1, y1, run.u1, run.v1, tc.color.x, tc.color.y, tc.color.z, tc.color.w},
                {x0, y1, run.u0, run.v1, tc.color.x, tc.color.y, tc.color.z, tc.color.w},
            };
            std::memcpy(vertices + count, q, sizeof(q));
            count += 6;
        }
        flush();
        if (active.width != full.width || active.height != full.height) [enc setScissorRect:full];
    }

    bool setScissorBounds(id<MTLRenderCommandEncoder> enc, float x0, float y0, float x1, float y1, Vec4 clip) {
        if (clip.z > 0.0f && clip.w > 0.0f) {
            x0 = std::max(x0, clip.x);
            y0 = std::max(y0, clip.y);
            x1 = std::min(x1, clip.x + clip.z);
            y1 = std::min(y1, clip.y + clip.w);
        }
        int px0 = std::max(0, (int)std::floor(x0 * scale));
        int py0 = std::max(0, (int)std::floor(y0 * scale));
        int px1 = std::min(pixelW, (int)std::ceil(x1 * scale));
        int py1 = std::min(pixelH, (int)std::ceil(y1 * scale));
        if (px1 <= px0 || py1 <= py0) return false;
        MTLScissorRect sc{(NSUInteger)px0, (NSUInteger)py0, (NSUInteger)(px1 - px0), (NSUInteger)(py1 - py0)};
        [enc setScissorRect:sc];
        return true;
    }

    id<MTLRenderPipelineState> pipeImage = nil;

    void drawImage(id<MTLRenderCommandEncoder> enc, const Image& image, const detail::ImageUniforms& u) {
        auto r = u.frame;
        if (!setScissorBounds(enc,r.x,r.y,r.x+r.z,r.y+r.w,u.clipRect)) return;
        if (auto surf = image.nativeSurface()) {
            surf->waitReady();
            if (void* mt = surf->metalTexture()) {
                id<MTLTexture> nativeTex = (__bridge id<MTLTexture>)mt;
                [enc setRenderPipelineState:pipeImage];
                [enc setFragmentTexture:nativeTex atIndex:0];
                [enc setFragmentBytes:&u length:sizeof(u) atIndex:0];
                [enc drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:3];
                [enc setScissorRect:MTLScissorRect{0,0,(NSUInteger)pixelW,(NSUInteger)pixelH}];
                return;
            }
        }
        auto texture = sharedMetalState().imageCache.get(image,[&](ImageTexture& tex, const detail::ImageData& data) {
            // A previous command buffer may still be sampling the old revision.
            auto desc = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatRGBA8Unorm
                           width:data.width height:data.height mipmapped:NO];
            desc.usage = MTLTextureUsageShaderRead;
            tex.value = [device newTextureWithDescriptor:desc];
            if (!tex.value) return false;
            [tex.value replaceRegion:MTLRegionMake2D(0,0,data.width,data.height) mipmapLevel:0
                           withBytes:data.pixels.data() bytesPerRow:data.width*4];
            return true;
        });
        if (texture) {
            [enc setRenderPipelineState:pipeImage];
            [enc setFragmentTexture:texture->value atIndex:0];
            [enc setFragmentBytes:&u length:sizeof(u) atIndex:0];
            [enc drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:3];
        }
        [enc setScissorRect:MTLScissorRect{0,0,(NSUInteger)pixelW,(NSUInteger)pixelH}];
    }

    void drawLayer(id<MTLRenderCommandEncoder> enc, std::span<const UIRectCmdGPU> rects,
                   std::span<const ImageCall> images, ImageLayer layer, Rect viewport, size_t rectOffset = 0) {
        detail::drawLayer(rects,images,layer,viewport,
            [&](auto batch) { drawUIRectsCulled(enc, batch); },
            [&](const Image& image, const detail::ImageUniforms& u) { drawImage(enc, image,u); }, rectOffset);
    }

    void drawUIRectsCulled(id<MTLRenderCommandEncoder> enc, std::span<const UIRectCmdGPU> rects) {
        if (rects.empty()) return;
        [enc setRenderPipelineState:pipeUIRect];
        for (const auto& r : rects) {
            float pad = std::max(r.shadowBlur * 2.2f + std::fabs(r.shadowOffsetY) + r.borderWidth + 6.0f, 6.0f);
            if (!setScissorBounds(enc, r.x - pad, r.y - pad, r.x + r.w + pad, r.y + r.h + pad, r.clipRect)) continue;
            [enc setFragmentBytes:&r length:sizeof(r) atIndex:0];
            [enc drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:3];
        }
        MTLScissorRect full{0, 0, (NSUInteger)pixelW, (NSUInteger)pixelH};
        [enc setScissorRect:full];
    }

    void drawGlassCulled(id<MTLRenderCommandEncoder> enc, const std::vector<GlassCmdGPU>& cmds,
                         id<MTLTexture> sharp, id<MTLTexture> blurMed, id<MTLTexture> blurHeavy,
                         Vec4 sourceRect = {}) {
        if (cmds.empty()) return;
        [enc setRenderPipelineState:pipeGlass];
        [enc setFragmentBytes:&sourceRect length:sizeof(sourceRect) atIndex:1];
        [enc setFragmentTexture:sharp atIndex:0];
        [enc setFragmentTexture:blurMed atIndex:1];
        [enc setFragmentTexture:blurHeavy atIndex:2];
        for (const auto& g : cmds) {
            const auto b = detail::rasterBounds(g);
            if (!setScissorBounds(enc, b.x0, b.y0, b.x1, b.y1, g.clipRect)) continue;
            [enc setFragmentBytes:&g length:sizeof(g) atIndex:0];
            [enc drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:3];
        }
        MTLScissorRect full{0, 0, (NSUInteger)pixelW, (NSUInteger)pixelH};
        [enc setScissorRect:full];
    }

    static float halfToFloat(uint16_t h) {
        uint32_t sign = (uint32_t)(h & 0x8000u) << 16;
        uint32_t exp  = (h >> 10) & 0x1Fu;
        uint32_t mant = h & 0x03FFu;
        uint32_t bits = 0;
        if (exp == 0) {
            if (mant == 0) {
                bits = sign;
            } else {
                exp = 127 - 14;
                while ((mant & 0x0400u) == 0) { mant <<= 1; --exp; }
                mant &= 0x03FFu;
                bits = sign | (exp << 23) | (mant << 13);
            }
        } else if (exp == 31) {
            bits = sign | 0x7F800000u | (mant << 13);
        } else {
            bits = sign | ((exp + (127 - 15)) << 23) | (mant << 13);
        }
        float out = 0.0f;
        std::memcpy(&out, &bits, sizeof(out));
        return out;
    }

    HDRFrameStats captureTexture(id<MTLTexture> tex, const std::string& path) {
        int w = (int)tex.width;
        int h = (int)tex.height;
        std::vector<uint8_t> rgba((size_t)w * h * 4);
        HDRFrameStats stats{w,h,0,0,true};
        if (tex.pixelFormat == MTLPixelFormatRGBA16Float) {
            std::vector<uint16_t> fp16((size_t)w * h * 4);
            [tex getBytes:fp16.data() bytesPerRow:(NSUInteger)w * 8 fromRegion:MTLRegionMake2D(0, 0, w, h) mipmapLevel:0];
            for (size_t i = 0; i < (size_t)w * h * 4; i += 4) {
                float r = halfToFloat(fp16[i + 0]);
                float g = halfToFloat(fp16[i + 1]);
                float b = halfToFloat(fp16[i + 2]);
                const float peak = std::max(r, std::max(g, b));
                stats.maxRGB = std::max(stats.maxRGB, peak);
                if (peak > 1.0f) ++stats.pixelsAboveSDR;
                rgba[i + 0] = (uint8_t)std::clamp(r * 255.0f + 0.5f, 0.0f, 255.0f);
                rgba[i + 1] = (uint8_t)std::clamp(g * 255.0f + 0.5f, 0.0f, 255.0f);
                rgba[i + 2] = (uint8_t)std::clamp(b * 255.0f + 0.5f, 0.0f, 255.0f);
                rgba[i + 3] = 255;
            }
            if (std::getenv("LG_LOG_HDR")) {
                fprintf(stderr, "[LG_HDR] %s maxRGB=%.3f\n", path.c_str(), stats.maxRGB);
            }
        } else {
            [tex getBytes:rgba.data() bytesPerRow:(NSUInteger)w * 4 fromRegion:MTLRegionMake2D(0, 0, w, h) mipmapLevel:0];
            // Convert BGRA -> RGBA
            for (size_t i = 0; i < rgba.size(); i += 4) {
                std::swap(rgba[i], rgba[i + 2]);
                stats.maxRGB = std::max(stats.maxRGB, float(std::max({rgba[i],rgba[i+1],rgba[i+2]}))/255.f);
                rgba[i + 3] = 255;
            }
        }
        if (path.empty()) return stats;
        CGColorSpaceRef cs = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
        CGContextRef ctx = CGBitmapContextCreate(rgba.data(), w, h, 8, w * 4, cs,
                                                 (uint32_t)kCGImageAlphaPremultipliedLast | (uint32_t)kCGBitmapByteOrder32Big);
        CGImageRef cg = CGBitmapContextCreateImage(ctx);
        NSURL* url = [NSURL fileURLWithPath:[NSString stringWithUTF8String:path.c_str()]];
        CGImageDestinationRef dst = CGImageDestinationCreateWithURL((__bridge CFURLRef)url,
                                                                    (__bridge CFStringRef)UTTypePNG.identifier, 1, NULL);
        if (dst) {
            CGImageDestinationAddImage(dst, cg, NULL);
            CGImageDestinationFinalize(dst);
            CFRelease(dst);
        }
        CGImageRelease(cg);
        CGContextRelease(ctx);
        CGColorSpaceRelease(cs);
        return stats;
    }
};

MetalRenderer::MetalRenderer() : impl_(new Impl()) {}
MetalRenderer::~MetalRenderer() { delete impl_; }

static SharedMetalState& sharedMetalState() {
    static SharedMetalState s;
    if (s.initialized) return s;
    s.device = MTLCreateSystemDefaultDevice();
    if (!s.device) return s;
    s.queue = [s.device newCommandQueue];

    // Compile the pinned shader with the renderer rather than searching the host bundle.
    static const char shaderSource[] =
#include "shaders.inc"
    ;
    NSString *src = [NSString stringWithUTF8String:shaderSource];
    NSError* err = nil;
    id<MTLLibrary> lib = [s.device newLibraryWithSource:src options:nil error:&err];
    if (!lib) {
        fprintf(stderr, "Metal shader compile error: %s\n", [[err localizedDescription] UTF8String]);
        return s;
    }

    auto makePipe = [&](NSString* vfn, NSString* ffn, bool alphaBlend, MTLVertexDescriptor* vdesc = nil) -> id<MTLRenderPipelineState> {
        MTLRenderPipelineDescriptor* d = [[MTLRenderPipelineDescriptor alloc] init];
        d.vertexFunction = [lib newFunctionWithName:vfn];
        d.fragmentFunction = [lib newFunctionWithName:ffn];
        d.colorAttachments[0].pixelFormat = MTLPixelFormatRGBA16Float;
        if (vdesc) d.vertexDescriptor = vdesc;
        if (alphaBlend) {
            d.colorAttachments[0].blendingEnabled = YES;
            d.colorAttachments[0].rgbBlendOperation = MTLBlendOperationAdd;
            d.colorAttachments[0].alphaBlendOperation = MTLBlendOperationAdd;
            d.colorAttachments[0].sourceRGBBlendFactor = MTLBlendFactorSourceAlpha;
            d.colorAttachments[0].destinationRGBBlendFactor = MTLBlendFactorOneMinusSourceAlpha;
            d.colorAttachments[0].sourceAlphaBlendFactor = MTLBlendFactorOne;
            d.colorAttachments[0].destinationAlphaBlendFactor = MTLBlendFactorOneMinusSourceAlpha;
        }
        NSError* pe = nil;
        id<MTLRenderPipelineState> p = [s.device newRenderPipelineStateWithDescriptor:d error:&pe];
        if (!p) fprintf(stderr, "Pipeline error (%s): %s\n", [ffn UTF8String], [[pe localizedDescription] UTF8String]);
        return p;
    };

    s.pipeBackdrop    = makePipe(@"fullscreen_vert", @"backdrop_frag", false);
    s.pipeKawaseDown  = makePipe(@"fullscreen_vert", @"kawase_down_frag", false);
    s.pipeKawaseUp    = makePipe(@"fullscreen_vert", @"kawase_up_frag", false);
    s.pipePopupSource = makePipe(@"fullscreen_vert", @"popup_source_frag", false);
    s.pipeGlass       = makePipe(@"fullscreen_vert", @"glass_frag", true);
    s.pipeImage       = makePipe(@"fullscreen_vert", @"image_frag", true);
    s.pipeUIRect      = makePipe(@"fullscreen_vert", @"ui_rect_frag", true);

    NSString* blitSrc =
        @"#include <metal_stdlib>\nusing namespace metal;\n"
         "struct Out { float4 pos [[position]]; float2 uv; };\n"
         "vertex Out bvert(uint id [[vertex_id]]) { float2 p[3]={float2(-1,-1),float2(3,-1),float2(-1,3)}; Out o; o.pos=float4(p[id],0,1); o.uv=float2(p[id].x*0.5+0.5,0.5-p[id].y*0.5); return o; }\n"
         "fragment float4 bfrag(Out in [[stage_in]], texture2d<float> t [[texture(0)]]) { constexpr sampler s(filter::nearest); return t.sample(s, in.uv); }\n";
    id<MTLLibrary> blitLib = [s.device newLibraryWithSource:blitSrc options:nil error:nil];
    {
        MTLRenderPipelineDescriptor* d = [[MTLRenderPipelineDescriptor alloc] init];
        d.vertexFunction = [blitLib newFunctionWithName:@"bvert"];
        d.fragmentFunction = [blitLib newFunctionWithName:@"bfrag"];
        d.colorAttachments[0].pixelFormat = MTLPixelFormatRGBA16Float;
        s.pipeBlit = [s.device newRenderPipelineStateWithDescriptor:d error:nil];
    }

    MTLVertexDescriptor* tvd = [[MTLVertexDescriptor alloc] init];
    tvd.attributes[0].format = MTLVertexFormatFloat2;
    tvd.attributes[0].offset = 0;
    tvd.attributes[0].bufferIndex = 0;
    tvd.attributes[1].format = MTLVertexFormatFloat2;
    tvd.attributes[1].offset = 8;
    tvd.attributes[1].bufferIndex = 0;
    tvd.attributes[2].format = MTLVertexFormatFloat4;
    tvd.attributes[2].offset = 16;
    tvd.attributes[2].bufferIndex = 0;
    tvd.layouts[0].stride = sizeof(TextVertexGPU);
    s.pipeColorText = makePipe(@"text_vert", @"color_text_frag", true, tvd);
    s.pipeText = makePipe(@"text_vert", @"text_frag", true, tvd);

    auto makeSolid = [&](uint32_t hex) -> id<MTLTexture> {
        MTLTextureDescriptor* td = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatRGBA16Float
                                                                                      width:4
                                                                                     height:4
                                                                                  mipmapped:NO];
        td.usage = MTLTextureUsageShaderRead;
        td.storageMode = MTLStorageModeShared;
        id<MTLTexture> tex = [s.device newTextureWithDescriptor:td];
        if (tex) {
            _Float16 r = (_Float16)(((hex >> 16) & 0xFFu) / 255.0f);
            _Float16 g = (_Float16)(((hex >> 8) & 0xFFu) / 255.0f);
            _Float16 b = (_Float16)((hex & 0xFFu) / 255.0f);
            _Float16 px[4 * 4 * 4];
            for (int i = 0; i < 16; ++i) {
                px[i * 4 + 0] = r;
                px[i * 4 + 1] = g;
                px[i * 4 + 2] = b;
                px[i * 4 + 3] = (_Float16)1.0f;
            }
            [tex replaceRegion:MTLRegionMake2D(0, 0, 4, 4) mipmapLevel:0 withBytes:px bytesPerRow:4 * 8];
        }
        return tex;
    };
    s.solidDarkWidgetTex = makeSolid(0x1e1e20u);
    s.solidLightWidgetTex = makeSolid(0xffffffu);

    s.initialized = s.pipeBackdrop && s.pipePopupSource && s.pipeGlass && s.pipeImage &&
                    s.pipeUIRect && s.pipeText && s.pipeColorText;
    return s;
}

bool MetalRenderer::init(void* caMetalLayer, float scaleFactor) {
    auto& shared = sharedMetalState();
    if (!shared.initialized || !shared.device) return false;
    impl_->device = shared.device;
    impl_->queue = shared.queue;
    impl_->layer = (__bridge CAMetalLayer*)caMetalLayer;
    impl_->layer.device = impl_->device;
    impl_->layer.pixelFormat = MTLPixelFormatRGBA16Float;
    impl_->layer.wantsExtendedDynamicRangeContent = YES;
    if (CGColorSpaceRef extCS = CGColorSpaceCreateWithName(kCGColorSpaceExtendedSRGB)) {
        impl_->layer.colorspace = extCS;
        CGColorSpaceRelease(extCS);
    }
    impl_->layer.maximumDrawableCount = 2;
    impl_->layer.displaySyncEnabled = YES;
    impl_->layer.framebufferOnly = YES;
    impl_->scale = scaleFactor > 0.0f ? scaleFactor : 2.0f;
    impl_->atlas = &shared.atlasForScale(impl_->scale);

    impl_->pipeBackdrop    = shared.pipeBackdrop;
    impl_->pipeKawaseDown  = shared.pipeKawaseDown;
    impl_->pipeKawaseUp    = shared.pipeKawaseUp;
    impl_->pipePopupSource = shared.pipePopupSource;
    impl_->pipeGlass       = shared.pipeGlass;
    impl_->pipeImage       = shared.pipeImage;
    impl_->pipeUIRect      = shared.pipeUIRect;
    impl_->pipeBlit        = shared.pipeBlit;
    impl_->pipeColorText   = shared.pipeColorText;
    impl_->pipeText        = shared.pipeText;

    return impl_->pipeBackdrop && impl_->pipePopupSource && impl_->pipeGlass && impl_->pipeImage && impl_->pipeUIRect && impl_->pipeText && impl_->pipeColorText;
}

void MetalRenderer::resize(int pixelW, int pixelH, float scaleFactor) {
    if (!impl_->device) return;
    invalidateFrame();
    float nextScale = scaleFactor > 0.0f ? scaleFactor : 2.0f;
    if (nextScale != impl_->scale || !impl_->atlas) {
        impl_->scale = nextScale;
        impl_->atlas = &sharedMetalState().atlasForScale(impl_->scale);
    }
    pixelW = std::max(2, pixelW);
    pixelH = std::max(2, pixelH);
    const CGSize size = CGSizeMake(pixelW, pixelH);
    if (!CGSizeEqualToSize(impl_->layer.drawableSize, size))
        impl_->layer.drawableSize = size;
    if (impl_->pixelW != pixelW || impl_->pixelH != pixelH)
        impl_->resetTargets(pixelW, pixelH);
}

float MetalRenderer::measureTextWidth(const std::string& text, float sizePt, FontWeight weight) {
    if (text.empty()) return 0.0f;
    if (!impl_->device) return float(text.size()) * sizePt * 0.55f;
    const CachedTextRun& r = impl_->getOrRasterizeText(text, sizePt, weight);
    return std::max(0.0f, r.wPt - 4.0f);
}

bool MetalRenderer::measureNextFrameHDR(HDRFrameCompletion completion) {
    if (!completion || impl_->pendingHDRCompletion) return false;
    impl_->pendingHDRCompletion = std::move(completion);
    return true;
}

bool MetalRenderer::captureNextFrameToPNG(const std::string& path) {
    impl_->pendingCapturePath = path;
    return true;
}

void MetalRenderer::setSolidBackdrop(bool darkMode) {
    if (!impl_->device) return;
    auto& shared = sharedMetalState();
    id<MTLTexture> target = darkMode ? shared.solidDarkWidgetTex : shared.solidLightWidgetTex;
    if (!target) return;
    if (impl_->solidBackdrop && impl_->sceneTex == target && impl_->hasParentSnapshot) return;
    impl_->sceneTex = target;
    impl_->midSceneTex = impl_->chromeSceneTex = nil;
    impl_->sceneBlur = {};
    impl_->pendingBackdrop = {};
    impl_->solidBackdrop = true;
    impl_->hasParentSnapshot = true;
    impl_->parentBlurs.clear();
    impl_->hasCachedLayer1 = false;
    impl_->popupHistory.invalidate();
    ++impl_->sceneGen;
}

void MetalRenderer::setBackdropPixels(const void* rgbaPixels, int width, int height, size_t bytesPerRow,
                                      float viewportW, float viewportH, float backdropPtH, bool darkMode) {
    if (!impl_->device || impl_->pixelW < 2 || impl_->pixelH < 2) return;
    if (impl_->solidBackdrop) {
        impl_->sceneTex = nil;
        impl_->solidBackdrop = false;
    }
    if (!impl_->ensureTarget(impl_->sceneTex)) return;
    id<MTLTexture> uploaded = nil;
    if (rgbaPixels && width > 0 && height > 0 && backdropPtH > 0.f) {
        impl_->backdropRingIdx = (impl_->backdropRingIdx + 1) % int(impl_->backdropRing.size());
        auto& slot = impl_->backdropRing[impl_->backdropRingIdx];
        const int curW = slot ? int(slot.width) : 0;
        const int curH = slot ? int(slot.height) : 0;
        if (!slot || curW != width || curH < height || (curH > 256 && height <= 160)) {
            const int allocH = height <= 160 ? std::max(height, 128) : std::max(height, 576);
            auto desc = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatRGBA8Unorm
                                                                           width:width
                                                                          height:allocH
                                                                       mipmapped:NO];
            desc.usage = MTLTextureUsageShaderRead;
            desc.storageMode = MTLStorageModeShared;
            slot = [impl_->device newTextureWithDescriptor:desc];
        }
        if (slot) {
            [slot replaceRegion:MTLRegionMake2D(0, 0, width, height)
                    mipmapLevel:0
                      withBytes:rgbaPixels
                    bytesPerRow:bytesPerRow];
            uploaded = slot;
        }
    }
    impl_->pendingBackdrop = {true, darkMode, uploaded, width, height, viewportW, viewportH, backdropPtH};
    impl_->hasParentSnapshot = true;
    impl_->parentBlurs.clear();
    impl_->hasCachedLayer1 = false;
    impl_->popupHistory.invalidate();
    ++impl_->sceneGen;
}

// Draw a child panel without a backdrop blit, retaining transparency outside
// the silhouette. The window and child share the command queue and glyph atlas.
void MetalRenderer::renderPopup(void* handle, const DrawList& popup) {
    const Rect b = popup.popupFrame;
    if (!handle || b.w <= 0 || b.h <= 0 || !impl_->hasParentSnapshot || !impl_->sceneTex) return;
    CAMetalLayer* layer = (__bridge CAMetalLayer*)handle;
    if (!layer.device) {
        layer.device = impl_->device;
        layer.pixelFormat = impl_->layer.pixelFormat;
        layer.colorspace = impl_->layer.colorspace;
        layer.opaque = NO;
        layer.maximumDrawableCount = 2;
    }
    int pw = (int)std::round(b.w * impl_->scale), ph = (int)std::round(b.h * impl_->scale);
    if (pw <= 0 || ph <= 0) return;
    if (layer.drawableSize.width != pw || layer.drawableSize.height != ph)
        layer.drawableSize = CGSizeMake(pw, ph);
    const bool fullFrame=b.x==0 && b.y==0 && pw==impl_->pixelW && ph==impl_->pixelH;
    if(fullFrame && !impl_->pendingBackdrop.dirty && impl_->popupHistory.matches(popup))return;

    auto groups = detail::overlayGroups(popup);
    bool mightSnapshot = hasPendingCapture() || !popup.glassTopLens.empty();
    if (!mightSnapshot) {
        bool hadPriorRender = !popup.backdropRects.empty() ||
            std::any_of(popup.images.begin(), popup.images.end(), [](const auto& i) { return i.style.layer == ImageLayer::Backdrop; }) ||
            std::any_of(popup.texts.begin(), popup.texts.end(), [](const auto& t) { return t.tier == 0; });
        auto checkGlass = [&](std::span<const GlassCmdGPU> cmds) {
            if (cmds.empty()) return;
            const size_t layers = detail::splitIntoDepthLayers(cmds).size();
            if (hadPriorRender || layers > 1) mightSnapshot = true;
            hadPriorRender = true;
        };
        checkGlass(popup.glassMain);
        if (!popup.uiMainRects.empty() ||
            std::any_of(popup.images.begin(), popup.images.end(), [](const auto& i) { return i.style.layer == ImageLayer::Main; }) ||
            std::any_of(popup.texts.begin(), popup.texts.end(), [](const auto& t) { return t.tier == 1; })) {
            hadPriorRender = true;
        }
        checkGlass(popup.glassChrome);
        for (const auto& g : groups) {
            checkGlass(g.glass);
            if (!g.rects.empty() || !g.images.empty() || !g.texts.empty()) hadPriorRender = true;
        }
    }
    if (mightSnapshot && layer.framebufferOnly) layer.framebufferOnly = NO;

    impl_->popupHistory.invalidate();
    id<CAMetalDrawable> target = [layer nextDrawable];
    if (!target) return;
    auto cb = [impl_->queue commandBuffer];
    if (!cb) return;

    if (impl_->pendingBackdrop.dirty && !impl_->solidBackdrop && impl_->sceneTex) {
        const auto& pb = impl_->pendingBackdrop;
        auto srp = [MTLRenderPassDescriptor renderPassDescriptor];
        srp.colorAttachments[0].texture = impl_->sceneTex;
        srp.colorAttachments[0].loadAction = MTLLoadActionClear;
        const double bg = pb.dark ? (double(0x1e) / 255.0) : 1.0;
        srp.colorAttachments[0].clearColor = MTLClearColorMake(bg, bg, bg, 1.0);
        srp.colorAttachments[0].storeAction = MTLStoreActionStore;
        auto senc = [cb renderCommandEncoderWithDescriptor:srp];
        if (pb.tex && pb.backdropPtH > 0.f && pb.w > 0 && pb.h > 0) {
            if (impl_->setScissorBounds(senc, 0.f, 0.f, pb.vpW, pb.backdropPtH, {})) {
                const float iw = float(pb.tex.width), ih = float(pb.tex.height);
                const float sw = float(pb.w), sh = float(pb.h);
                const float dx = 0.5f * std::min(sw, 1.f), dy = 0.5f * std::min(sh, 1.f);
                detail::ImageUniforms u{
                    {0.f, 0.f, pb.vpW, pb.backdropPtH},
                    {0.f, 0.f, sw / iw, sh / ih},
                    {1.f, 1.f, 1.f, 1.f},
                    {pb.vpW, pb.vpH, 0.f, 0.f},
                    {dx / iw, dy / ih, (sw - dx) / iw, (sh - dy) / ih},
                    {0.f, 0.f, 0.f, 0.f}
                };
                [senc setRenderPipelineState:impl_->pipeImage];
                [senc setFragmentTexture:pb.tex atIndex:0];
                [senc setFragmentBytes:&u length:sizeof(u) atIndex:0];
                [senc drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:3];
            }
        }
        [senc endEncoding];
        impl_->pendingBackdrop.dirty = false;
    }

    auto rp = [MTLRenderPassDescriptor renderPassDescriptor];
    rp.colorAttachments[0].texture = target.texture;
    rp.colorAttachments[0].loadAction = MTLLoadActionClear;
    rp.colorAttachments[0].clearColor = MTLClearColorMake(0,0,0,0);
    rp.colorAttachments[0].storeAction = MTLStoreActionStore;
    id<MTLRenderCommandEncoder> enc = nil;
    auto beginPass = [&]() {
        if (!enc) enc = [cb renderCommandEncoderWithDescriptor:rp];
    };
    // Leave the main drawable dimensions intact after scissoring this pass.
    int oldW = impl_->pixelW, oldH = impl_->pixelH;
    impl_->pixelW = pw;
    impl_->pixelH = ph;
    auto clip = [&](Vec4& r) {
        if (r.z > 0) { r.x -= b.x; r.y -= b.y; }
    };
    auto labels = popup.texts;
    for (auto& t : labels) { t.x -= b.x; t.y -= b.y; clip(t.clipRect); }
    const Vec4 parentRect{b.x, b.y, oldW / impl_->scale, oldH / impl_->scale};
    bool failed = false;
    bool uiEncoded = false;
    int glassPassCount = 0;
    std::vector<GlassCmdGPU> layer0Commands;

    auto padRegion = [&](detail::BlurRegion r, float padPt) {
        if (r.empty()) return r;
        const float dx = (padPt * impl_->scale) / std::max(1, oldW);
        const float dy = (padPt * impl_->scale) / std::max(1, oldH);
        r.left = std::max(0.f, r.left - dx);
        r.top = std::max(0.f, r.top - dy);
        r.right = std::min(1.f, r.right + dx);
        r.bottom = std::min(1.f, r.bottom + dy);
        return r;
    };
    auto regionCovered = [&](const detail::BlurRegion& r) {
        if (r.empty()) return true;
        for (const auto& c : impl_->parentBlurs) {
            if (c.covers(r) && (!r.deep || c.deep)) return true;
        }
        return false;
    };
    auto commandsCovered = [&](std::span<const GlassCmdGPU> cmds) {
        for (const auto& g : cmds) {
            auto gr = fullFrame
                ? detail::BlurRegion::forLayer(std::span(&g, 1), pw, ph, impl_->scale)
                : detail::BlurRegion::forPopup(std::span(&g, 1), b, parentRect.z, parentRect.w);
            if (!regionCovered(gr)) return false;
        }
        return true;
    };

    auto snapshot = [&](detail::BlurRegion region) {
        impl_->hasCachedLayer1 = false;
        [enc endEncoding];
        enc = nil;
        rp.colorAttachments[0].loadAction = MTLLoadActionLoad;
        // Keep the actual drawable transparent outside the panel. Only the
        // sampling texture includes the parent, even beyond its window edge.
        if (!impl_->popupSource || impl_->popupSource.width != target.texture.width ||
            impl_->popupSource.height != target.texture.height) {
            impl_->popupSource = impl_->makeTexture(pw, ph);
            impl_->popupBlur = {};
            if (!impl_->popupSource) return false;
        }
        auto pass = [MTLRenderPassDescriptor renderPassDescriptor];
        pass.colorAttachments[0].texture = impl_->popupSource;
        pass.colorAttachments[0].loadAction = MTLLoadActionDontCare;
        pass.colorAttachments[0].storeAction = MTLStoreActionStore;
        auto copy = [cb renderCommandEncoderWithDescriptor:pass];
        if (!region.empty()) {
            NSUInteger sx0 = (NSUInteger)std::clamp<int>((int)std::floor(region.left * pw) - 2, 0, pw - 1);
            NSUInteger sy0 = (NSUInteger)std::clamp<int>((int)std::floor(region.top * ph) - 2, 0, ph - 1);
            NSUInteger sx1 = (NSUInteger)std::clamp<int>((int)std::ceil(region.right * pw) + 2, (int)sx0 + 1, pw);
            NSUInteger sy1 = (NSUInteger)std::clamp<int>((int)std::ceil(region.bottom * ph) + 2, (int)sy0 + 1, ph);
            [copy setScissorRect:{sx0, sy0, sx1 - sx0, sy1 - sy0}];
        }
        Vec4 crop{b.x / parentRect.z, b.y / parentRect.w, b.w / parentRect.z, b.h / parentRect.w};
        [copy setRenderPipelineState:impl_->pipePopupSource];
        [copy setFragmentTexture:impl_->sceneTex atIndex:0];
        [copy setFragmentTexture:target.texture atIndex:1];
        [copy setFragmentBytes:&crop length:sizeof(crop) atIndex:0];
        [copy drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:3];
        [copy endEncoding];
        return region.empty() || impl_->runBlurPyramid(cb, impl_->popupSource, impl_->popupBlur,region);
    };
    auto glass = [&](std::span<const GlassCmdGPU> commands) {
        for (auto& batch : detail::splitIntoDepthLayers(commands)) {
            for (auto& g : batch) {
                g.viewportW = b.w; g.viewportH = b.h;
                g.pointerX -= b.x; g.pointerY -= b.y;
                clip(g.clipRect);
                for (unsigned j=0; j<g.shapeCount && j<kMaxShapesPerGroup; ++j) {
                    g.shapes[j].cx -= b.x; g.shapes[j].cy -= b.y;
                }
            }
            const bool local = enc != nil;
            if (failed) return;
            if (!local && impl_->solidBackdrop) {
                beginPass();
                impl_->drawGlassCulled(enc, batch, impl_->sceneTex, impl_->sceneTex, impl_->sceneTex, parentRect);
                if (glassPassCount == 0) layer0Commands = batch;
                ++glassPassCount;
                continue;
            }
            // Avoid blurring the empty center of the window when a tall deep-blur
            // sidebar shares Layer 0 with a wide shallow-blur toolbar strip.
            if (!local && fullFrame && batch.size() > 1) {
                std::vector<GlassCmdGPU> deepCmds, shallowCmds;
                for (const auto& g : batch) {
                    if (g.blurMix >= 0.5f || g.menuSurface || (g.shapeCount == 2 && g.shapes[1].radius < -0.5f))
                        deepCmds.push_back(g);
                    else
                        shallowCmds.push_back(g);
                }
                if (!deepCmds.empty() && !shallowCmds.empty()) {
                    auto rDeep = detail::BlurRegion::forLayer(deepCmds, pw, ph, impl_->scale);
                    auto rShallow = detail::BlurRegion::forLayer(shallowCmds, pw, ph, impl_->scale);
                    auto runSub = [&](const std::vector<GlassCmdGPU>& sub, const detail::BlurRegion& reg) {
                        const bool needBlur = !reg.empty() && !commandsCovered(sub);
                        if (needBlur) {
                            if (enc) {
                                [enc endEncoding];
                                enc = nil;
                                rp.colorAttachments[0].loadAction = MTLLoadActionLoad;
                            }
                            auto padded = padRegion(reg, 4.f);
                            const bool preserve = !impl_->parentBlurs.empty();
                            if (!impl_->runBlurPyramid(cb, impl_->sceneTex, impl_->sceneBlur, padded, false, preserve)) {
                                failed = true;
                                return;
                            }
                            impl_->parentBlurs.push_back(padded);
                        }
                        beginPass();
                        const auto medium = reg.empty() ? impl_->sceneTex : impl_->sceneBlur[detail::BlurPlan::HalfB];
                        const auto heavy = reg.deep && !reg.empty() ? impl_->sceneBlur[detail::BlurPlan::QuarterB] : medium;
                        impl_->drawGlassCulled(enc, sub, impl_->sceneTex, medium, heavy, parentRect);
                    };
                    runSub(deepCmds, rDeep);
                    if (failed) return;
                    runSub(shallowCmds, rShallow);
                    if (glassPassCount == 0) layer0Commands = batch;
                    ++glassPassCount;
                    continue;
                }
            }
            // Only the first layer without local content samples the parent
            // directly. Later layers blur the smaller, composited popup.
            // Keep the full-resolution textures and the library's exact
            // kernel footprint. Blur only texels that this layer can read.
            auto region=(local || fullFrame)
                ? detail::BlurRegion::forLayer(batch,pw,ph,impl_->scale)
                : detail::BlurRegion::forPopup(batch,b,parentRect.z,parentRect.w);
            if(local){
                bool reusedLayer1 = false;
                if (fullFrame && !uiEncoded && glassPassCount == 1 && !region.empty() &&
                    impl_->popupSource && impl_->popupSource.width == NSUInteger(pw) &&
                    impl_->popupSource.height == NSUInteger(ph)) {
                    detail::BlurRegion snapReg = padRegion(region, 8.f);
                    const float rx0 = snapReg.left * b.w, ry0 = snapReg.top * b.h;
                    const float rx1 = snapReg.right * b.w, ry1 = snapReg.bottom * b.h;
                    std::vector<GlassCmdGPU> intersecting0;
                    for (const auto& g0 : layer0Commands) {
                        const auto gb = detail::rasterBounds(g0);
                        if (gb.x1 > rx0 && gb.x0 < rx1 && gb.y1 > ry0 && gb.y0 < ry1) {
                            intersecting0.push_back(g0);
                            if (gb.x1 - gb.x0 <= 260.f) {
                                snapReg.left = std::min(snapReg.left, std::max(0.f, gb.x0 / b.w));
                                snapReg.top = std::min(snapReg.top, std::max(0.f, gb.y0 / b.h));
                                snapReg.right = std::max(snapReg.right, std::min(1.f, gb.x1 / b.w));
                                snapReg.bottom = std::max(snapReg.bottom, std::min(1.f, gb.y1 / b.h));
                            }
                        }
                    }
                    if (impl_->hasCachedLayer1 &&
                        impl_->cachedLayer1SceneGen == impl_->sceneGen &&
                        impl_->cachedPopupBlur.covers(region) &&
                        (!region.deep || impl_->cachedPopupBlur.deep) &&
                        intersecting0.size() == impl_->cachedLayer0Intersecting.size() &&
                        (intersecting0.empty() ||
                         std::memcmp(intersecting0.data(), impl_->cachedLayer0Intersecting.data(),
                                     intersecting0.size() * sizeof(GlassCmdGPU)) == 0)) {
                        reusedLayer1 = true;
                    } else {
                        if (!snapshot(snapReg)) { failed = true; return; }
                        impl_->hasCachedLayer1 = true;
                        impl_->cachedLayer1SceneGen = impl_->sceneGen;
                        impl_->cachedPopupBlur = snapReg;
                        impl_->cachedLayer0Intersecting = std::move(intersecting0);
                        reusedLayer1 = true;
                    }
                }
                if (!reusedLayer1) {
                    if(!snapshot(region)){failed=true;return;}
                }
            }else if(!region.empty()){
                if(!commandsCovered(batch)){
                    auto padded = padRegion(region, 4.f);
                    const bool preserve = !impl_->parentBlurs.empty();
                    if(!impl_->runBlurPyramid(cb,impl_->sceneTex,impl_->sceneBlur,padded,false,preserve)){
                        failed=true;return;
                    }
                    impl_->parentBlurs.push_back(padded);
                }
            }
            beginPass();
            const auto& blur = local ? impl_->popupBlur : impl_->sceneBlur;
            const auto medium=region.empty()?(local?impl_->popupSource:impl_->sceneTex):blur[detail::BlurPlan::HalfB];
            const auto heavy=region.deep && !region.empty()?blur[detail::BlurPlan::QuarterB]:medium;
            impl_->drawGlassCulled(enc, batch, local ? impl_->popupSource : impl_->sceneTex,
                                   medium, heavy, local ? Vec4{} : parentRect);
            if (glassPassCount == 0 && !local) layer0Commands = batch;
            ++glassPassCount;
        }
    };
    auto ui = [&](std::span<const UIRectCmdGPU> commands, std::span<const ImageCall> images,
                  std::span<const DrawList::TextCall> texts, ImageLayer level, int tier, size_t rectOffset = 0) {
        if (commands.empty() &&
            std::none_of(images.begin(), images.end(), [&](const auto& i) { return i.style.layer == level; }) &&
            std::none_of(texts.begin(), texts.end(), [&](const auto& t) { return t.tier == tier; })) return;
        uiEncoded = true;
        std::vector<UIRectCmdGPU> rects(commands.begin(), commands.end());
        for (auto& r : rects) {
            r.viewportW = b.w; r.viewportH = b.h;
            r.x -= b.x; r.y -= b.y; clip(r.clipRect);
        }
        beginPass();
        impl_->drawLayer(enc, rects, images, level, b, rectOffset);
        impl_->encodeTexts(enc, texts, tier, b.w, b.h);
    };
    ui(popup.backdropRects, popup.images, labels, ImageLayer::Backdrop, 0);
    glass(popup.glassMain);
    ui(popup.uiMainRects, popup.images, labels, ImageLayer::Main, 1);
    glass(popup.glassChrome);
    for (const auto& group : groups) {
        glass(group.glass);
        auto texts = std::span(labels).subspan(group.textOffset, group.texts.size());
        ui(group.rects, group.images, texts, ImageLayer::Overlay, 2, group.rectOffset);
    }
    glass(popup.glassTopLens);
    beginPass(); // Clear an empty popup.
    impl_->pixelW = oldW;
    impl_->pixelH = oldH;
    [enc endEncoding];
    if (failed) return;
    [cb presentDrawable:target];
    [cb commit];
    if(fullFrame)impl_->popupHistory.remember(popup);
}

void MetalRenderer::invalidateFrame() {
    impl_->history.invalidate();
    impl_->popupHistory.invalidate();
    impl_->parentBlurs.clear();
    impl_->hasCachedLayer1 = false;
}

bool MetalRenderer::hasPendingCapture() const {
    return !impl_->pendingCapturePath.empty() || bool(impl_->pendingHDRCompletion);
}

bool MetalRenderer::canPauseDisplayLink() const {
    // A failed drawable acquisition must retry even when the app is idle.
    return impl_->history.valid() && !hasPendingCapture();
}

bool MetalRenderer::renderIfChanged(const DrawList& list) {
    // Overflow panels use intermediate targets left by this exact frame.
    const bool reusable = !hasPendingCapture() && !(list.popupTarget && list.popupTarget->popupFrame.w > 0)
                          && !impl_->layer.presentsWithTransaction;
    if (reusable && impl_->history.matches(list)) return false;
    impl_->inputCache.ready = reusable && impl_->history.matchesInput(list, impl_->inputCache.source);
    if (!renderImmediate(list, false, {})) return false;
    if (reusable) impl_->history.remember(list);
    return true;
}

void MetalRenderer::render(const DrawList& list) {
    renderImmediate(list, false, {});
}

bool MetalRenderer::renderImmediate(const DrawList& list,
                                    bool waitForCompletion,
                                    std::function<void(bool completed)> onCompleted) {
    impl_->hasParentSnapshot = false;
    const bool reuseInput = std::exchange(impl_->inputCache.ready, false);
    invalidateFrame();
    sharedMetalState().imageCache.prune();
    @autoreleasepool {
        if (impl_->pixelW < 2 || impl_->pixelH < 2) return false;
        // An embedded overlay only needs the parent texture for refraction.
        // Presenting that texture would cover the host application's views.
        const bool offscreen = list.popupTarget && list.popupTarget->popupFrame.w > 0;
        id<CAMetalDrawable> drawable = offscreen ? nil : [impl_->layer nextDrawable];
        if (!offscreen && !drawable) return false;

        float vpW = list.backdrop.viewportW;
        float vpH = list.backdrop.viewportH;

        id<MTLCommandBuffer> cb = [impl_->queue commandBuffer];
        if (!cb) return false;

        const bool hasPopup = list.popupTarget && list.popupTarget->popupFrame.w > 0;
        if (hasPopup && !impl_->ensureTarget(impl_->sceneTex)) return false;
        id<MTLTexture> output = hasPopup ? impl_->sceneTex : drawable.texture;
        id<MTLTexture> current = nil;
        id<MTLRenderCommandEncoder> enc = nil;
        auto begin = [&](id<MTLTexture> target, MTLLoadAction load = MTLLoadActionDontCare) {
            auto rp = [MTLRenderPassDescriptor renderPassDescriptor];
            rp.colorAttachments[0].texture = target;
            rp.colorAttachments[0].loadAction = load;
            rp.colorAttachments[0].storeAction = MTLStoreActionStore;
            return [cb renderCommandEncoderWithDescriptor:rp];
        };
        auto copyScene = [&](id<MTLTexture> source, id<MTLTexture> target) {
            enc = begin(target);
            [enc setRenderPipelineState:impl_->pipeBlit];
            [enc setFragmentTexture:source atIndex:0];
            [enc drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:3];
        };
        auto ui = [&](std::span<const UIRectCmdGPU> rects, std::span<const ImageCall> images,
                      std::span<const DrawList::TextCall> texts, ImageLayer level, int tier, size_t offset) {
            if (!enc) return;
            impl_->drawLayer(enc, rects, images, level, {0,0,vpW,vpH}, offset);
            impl_->encodeTexts(enc, texts, tier, vpW, vpH);
        };
        bool failed = false;
        auto backdrop = [&](bool last, detail::GlassInput input) {
            if (!last && !impl_->ensureTarget(impl_->midSceneTex)) { failed = true; return false; }
            current = last ? output : impl_->midSceneTex;
            if (impl_->inputCache.begin(input, reuseInput)) return true;
            enc = begin(current);
            [enc setRenderPipelineState:impl_->pipeBackdrop];
            [enc setFragmentBytes:&list.backdrop length:sizeof(list.backdrop) atIndex:0];
            [enc drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:3];
            ui(list.backdropRects, list.images, list.texts, ImageLayer::Backdrop, 0, 0);
            return false;
        };
        auto glass = [&](const std::vector<GlassCmdGPU>& layer, const detail::ToolbarFrost* frost,
                         bool popover, bool last) {
            if (failed) return;
            [enc endEncoding];
            enc = nil;
            const auto region = detail::BlurRegion::forLayer(layer, impl_->pixelW, impl_->pixelH, impl_->scale);
            if (impl_->inputCache.needsBlur(region, popover) &&
                !impl_->runBlurPyramid(cb, current, impl_->sceneBlur, region, popover)) {
                failed = true;
                return;
            }
            auto& other = current == impl_->midSceneTex ? impl_->chromeSceneTex : impl_->midSceneTex;
            if (!last && !impl_->ensureTarget(other)) { failed = true; return; }
            auto target = last ? output : other;
            // An overflow panel needs sceneTex as the final parent snapshot.
            auto& scratch = last && hasPopup ? other : impl_->sceneTex;
            if (frost && !frost->horizontal.empty() && impl_->inputCache.needsHorizontal(frost->horizontal)) {
                if (!impl_->ensureTarget(scratch)) { failed = true; return; }
                auto blur = begin(scratch, MTLLoadActionClear);
                impl_->drawGlassCulled(blur, frost->horizontal, current, current, current);
                [blur endEncoding];
            }
            copyScene(current, target);
            auto medium = region.empty() ? current : impl_->sceneBlur[detail::BlurPlan::HalfB];
            auto heavy = region.deep && !region.empty() ? impl_->sceneBlur[detail::BlurPlan::QuarterB] : medium;
            impl_->drawGlassCulled(enc, layer, current, medium, heavy);
            if (frost) impl_->drawGlassCulled(enc, frost->vertical, current, scratch, current);
            current = target;
        };
        detail::compositeScene(list, backdrop, glass, ui);
        if (failed) return false;
        [enc endEncoding];

        if (hasPopup) {
            impl_->hasParentSnapshot = true;
            [cb commit];
            return true;
        }
        if (onCompleted && !waitForCompletion) {
            auto cbFn = std::make_shared<std::function<void(bool)>>(std::move(onCompleted));
            [cb addCompletedHandler:^(id<MTLCommandBuffer> completedBuf) {
                bool ok = (completedBuf.status == MTLCommandBufferStatusCompleted);
                if (*cbFn) (*cbFn)(ok);
            }];
        }
        const bool needsCapture = !impl_->pendingCapturePath.empty() || bool(impl_->pendingHDRCompletion);
        if (needsCapture) {
            // Read the FP16 scene before giving the drawable to the compositor.
            // Presentation can change the values used for SDR/HDR measurements.
            [cb commit];
        } else if (impl_->layer.presentsWithTransaction) {
            // Present within the transaction that also changed the window
            // geometry. Presenting via the command buffer is asynchronous.
            [cb commit];
            [cb waitUntilScheduled];
            [drawable present];
        } else {
            [cb presentDrawable:drawable];
            [cb commit];
        }

        if (waitForCompletion || needsCapture) {
            [cb waitUntilCompleted];
            bool ok = (cb.status == MTLCommandBufferStatusCompleted);
            if (needsCapture) {
                auto path = std::exchange(impl_->pendingCapturePath, {});
                auto stats = ok ? impl_->captureTexture(drawable.texture, path) : HDRFrameStats{};
                if (ok) [drawable present];
                auto complete = std::exchange(impl_->pendingHDRCompletion, {});
                if (complete) complete(stats);
            }
            if (waitForCompletion && onCompleted) onCompleted(ok);
            return ok;
        }
        return true;
    }
}

} // namespace lg
