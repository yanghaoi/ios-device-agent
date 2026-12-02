#import <Foundation/Foundation.h>
#import <CoreGraphics/CoreGraphics.h>
#import <ImageIO/ImageIO.h>
#import <dlfcn.h>
#import <mach/mach.h>
#import <sys/stat.h>

typedef unsigned int mach_port_name_t;
typedef void *IOSurfaceRef;

typedef struct {
    uint32_t width;
    uint32_t height;
    uint32_t bytesPerRow;
    uint32_t pixelFormat;
    uint8_t *base;
} SurfaceInfo;

static void *resolve(const char *name) {
    void *p = dlsym(RTLD_DEFAULT, name);
    if (p) return p;
    const char *libs[] = {
        "/System/Library/Frameworks/QuartzCore.framework/QuartzCore",
        "/System/Library/Frameworks/IOSurface.framework/IOSurface",
        "/System/Library/PrivateFrameworks/IOSurface.framework/IOSurface",
    };
    for (size_t i = 0; i < sizeof(libs) / sizeof(libs[0]); i++) {
        void *h = dlopen(libs[i], RTLD_LAZY);
        if (!h) continue;
        p = dlsym(h, name);
        if (p) return p;
    }
    return NULL;
}

static CFStringRef cfstr_key(const char *symName) {
    void *sym = resolve(symName);
    if (!sym) return NULL;
    return *(CFStringRef *)sym;
}

static IOSurfaceRef create_surface(uint32_t w, uint32_t h) {
    uint32_t bpe = 4;
    uint32_t bpr = w * bpe;

    CFStringRef kGlobal = cfstr_key("kIOSurfaceIsGlobal");
    CFStringRef kWidth = cfstr_key("kIOSurfaceWidth");
    CFStringRef kHeight = cfstr_key("kIOSurfaceHeight");
    CFStringRef kBPE = cfstr_key("kIOSurfaceBytesPerElement");
    CFStringRef kBPR = cfstr_key("kIOSurfaceBytesPerRow");
    CFStringRef kFmt = cfstr_key("kIOSurfacePixelFormat");
    CFStringRef kSize = cfstr_key("kIOSurfaceAllocSize");

    if (!kWidth || !kHeight) {
        printf("property keys missing\n");
        return NULL;
    }

    CFMutableDictionaryRef dict = CFDictionaryCreateMutable(
        kCFAllocatorDefault, 0, &kCFTypeDictionaryKeyCallBacks,
        &kCFTypeDictionaryValueCallBacks);
    if (kGlobal) CFDictionarySetValue(dict, kGlobal, kCFBooleanTrue);
    CFNumberRef nBPE = CFNumberCreate(NULL, kCFNumberSInt32Type, &bpe);
    CFDictionarySetValue(dict, kBPE, nBPE);
    CFNumberRef nBPR = CFNumberCreate(NULL, kCFNumberSInt32Type, &bpr);
    CFDictionarySetValue(dict, kBPR, nBPR);
    CFNumberRef nW = CFNumberCreate(NULL, kCFNumberSInt32Type, &w);
    CFDictionarySetValue(dict, kWidth, nW);
    CFNumberRef nH = CFNumberCreate(NULL, kCFNumberSInt32Type, &h);
    CFDictionarySetValue(dict, kHeight, nH);
    uint32_t fmt = 0x42475241;
    CFNumberRef nFmt = CFNumberCreate(NULL, kCFNumberSInt32Type, &fmt);
    CFDictionarySetValue(dict, kFmt, nFmt);
    uint32_t allocSize = bpr * h;
    CFNumberRef nSize = CFNumberCreate(NULL, kCFNumberSInt32Type, &allocSize);
    if (kSize) CFDictionarySetValue(dict, kSize, nSize);

    IOSurfaceRef (*iosCreate)(CFDictionaryRef) =
        (IOSurfaceRef (*)(CFDictionaryRef))resolve("IOSurfaceCreate");
    IOSurfaceRef surface = iosCreate ? iosCreate(dict) : NULL;

    CFRelease(nBPE); CFRelease(nBPR); CFRelease(nW); CFRelease(nH);
    CFRelease(nFmt); CFRelease(nSize);
    CFRelease(dict);

    return surface;
}

static BOOL write_png(const uint8_t *argb, uint32_t w, uint32_t h, uint32_t bpr,
                      const char *path) {
    const size_t dstBPR = (size_t)w * 4;
    uint8_t *bgra = malloc(dstBPR * h);
    if (!bgra) return NO;

    for (uint32_t y = 0; y < h; y++) {
        const uint8_t *src = argb + (size_t)y * bpr;
        uint8_t *dst = bgra + (size_t)y * dstBPR;
        for (uint32_t x = 0; x < w; x++) {
            uint8_t a = src[x * 4 + 0];
            uint8_t r = src[x * 4 + 1];
            uint8_t g = src[x * 4 + 2];
            uint8_t b = src[x * 4 + 3];
            dst[x * 4 + 0] = b;
            dst[x * 4 + 1] = g;
            dst[x * 4 + 2] = r;
            dst[x * 4 + 3] = a;
        }
    }

    CGColorSpaceRef cs = CGColorSpaceCreateDeviceRGB();
    CGContextRef ctx = CGBitmapContextCreate(
        bgra, w, h, 8, dstBPR, cs,
        kCGImageAlphaPremultipliedFirst | kCGBitmapByteOrder32Little);
    free(bgra);
    if (!ctx) { CGColorSpaceRelease(cs); return NO; }

    CGImageRef img = CGBitmapContextCreateImage(ctx);
    BOOL ok = NO;
    if (img) {
        CFURLRef url = CFURLCreateFromFileSystemRepresentation(
            NULL, (const UInt8 *)path, strlen(path), false);
        if (url) {
            CGImageDestinationRef dst = CGImageDestinationCreateWithURL(
                url, CFSTR("public.png"), 1, NULL);
            if (dst) {
                CGImageDestinationAddImage(dst, img, NULL);
                ok = CGImageDestinationFinalize(dst);
                CFRelease(dst);
            }
            CFRelease(url);
        }
        CGImageRelease(img);
    }
    CGContextRelease(ctx);
    CGColorSpaceRelease(cs);

    if (!ok) {
        size_t len = dstBPR * h;
        FILE *f = fopen(path, "wb");
        if (f) {
            fwrite(bgra, 1, len, f);
            fclose(f);
        }
    }
    return ok;
}

int main(int argc, char *argv[]) {
    @autoreleasepool {
        uint32_t w = 750, h = 1334;
        const char *outPath = "/var/mobile/yhagent_shot.png";
        if (argc > 1) outPath = argv[1];
        if (argc > 3) { w = (uint32_t)atoi(argv[2]); h = (uint32_t)atoi(argv[3]); }

        printf("capture %ux%u -> %s\n", w, h, outPath);

        IOSurfaceRef surface = create_surface(w, h);
        printf("%-28s %s\n", "IOSurfaceCreate", surface ? "OK" : "FAILED");
        if (!surface) return 1;

        uint32_t (*getW)(IOSurfaceRef) = (uint32_t (*)(IOSurfaceRef))resolve("IOSurfaceGetWidth");
        uint32_t (*getH)(IOSurfaceRef) = (uint32_t (*)(IOSurfaceRef))resolve("IOSurfaceGetHeight");
        uint32_t (*getBPR)(IOSurfaceRef) = (uint32_t (*)(IOSurfaceRef))resolve("IOSurfaceGetBytesPerRow");
        size_t (*getAlloc)(IOSurfaceRef) = (size_t (*)(IOSurfaceRef))resolve("IOSurfaceGetAllocSize");
        void *(*getBase)(IOSurfaceRef) = (void *(*)(IOSurfaceRef))resolve("IOSurfaceGetBaseAddress");
        int (*lock)(IOSurfaceRef, uint32_t, void *) = (int (*)(IOSurfaceRef, uint32_t, void *))resolve("IOSurfaceLock");
        int (*unlock)(IOSurfaceRef, uint32_t, void *) = (int (*)(IOSurfaceRef, uint32_t, void *))resolve("IOSurfaceUnlock");

        uint32_t gw = getW(surface), gh = getH(surface);
        uint32_t bpr = getBPR(surface);
        size_t alloc = getAlloc(surface);
        printf("%-28s %u x %u, bpr=%u, alloc=%zu\n", "surface", gw, gh, bpr, alloc);

        mach_port_name_t (*getPort)(mach_port_name_t) =
            (mach_port_name_t (*)(mach_port_name_t))resolve("CARenderServerGetServerPort");
        void (*renderDisplay)(mach_port_name_t, CFStringRef, IOSurfaceRef, int, int) =
            (void (*)(mach_port_name_t, CFStringRef, IOSurfaceRef, int, int))
            resolve("CARenderServerRenderDisplay");

        if (!getPort || !renderDisplay) {
            printf("render symbols missing\n");
            CFRelease(surface);
            return 1;
        }

        mach_port_name_t port = getPort(0);
        printf("%-28s %u (0x%x)\n", "server port", port, port);

        renderDisplay(port, CFSTR("LCD"), surface, 0, 0);
        printf("%-28s done\n", "renderDisplay");

        lock(surface, 0, NULL);
        uint8_t *base = (uint8_t *)getBase(surface);
        BOOL ok = NO;
        if (base) {
            size_t nonZero = 0;
            size_t sample = alloc < (size_t)bpr * 32 ? alloc : (size_t)bpr * 32;
            for (size_t i = 0; i < sample; i++) if (base[i]) nonZero++;
            printf("%-28s %s (non-zero %zu / %zu in first rows)\n",
                   "pixels", nonZero ? "HAS DATA" : "ALL ZERO", nonZero, sample);
            ok = write_png(base, gw, gh, bpr, outPath);
        }
        unlock(surface, 0, NULL);

        printf("%-28s %s\n", "write png", ok ? "OK" : "FAILED");
        CFRelease(surface);

        struct stat st;
        if (stat(outPath, &st) == 0) {
            printf("%-28s %lld bytes\n", "file size", (long long)st.st_size);
        }
        return ok ? 0 : 1;
    }
}