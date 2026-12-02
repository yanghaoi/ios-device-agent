#import <Foundation/Foundation.h>
#import <CoreGraphics/CoreGraphics.h>
#import <ImageIO/ImageIO.h>
#import <dlfcn.h>
#import <mach/mach.h>
#import <sys/stat.h>

static void step(const char *fmt, ...) {
    va_list ap;
    va_start(ap, fmt);
    vfprintf(stdout, fmt, ap);
    va_end(ap);
    fprintf(stdout, "\n");
    fflush(stdout);
}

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
    if (!sym) {
        step("  key %s MISSING", symName);
        return NULL;
    }
    return *(CFStringRef *)sym;
}

static IOSurfaceRef create_surface(uint32_t w, uint32_t h) {
    uint32_t bpe = 4;
    uint32_t bpr = w * bpe;

    step("[1] resolving property keys");
    CFStringRef kGlobal = cfstr_key("kIOSurfaceIsGlobal");
    CFStringRef kWidth = cfstr_key("kIOSurfaceWidth");
    CFStringRef kHeight = cfstr_key("kIOSurfaceHeight");
    CFStringRef kBPE = cfstr_key("kIOSurfaceBytesPerElement");
    CFStringRef kBPR = cfstr_key("kIOSurfaceBytesPerRow");
    CFStringRef kFmt = cfstr_key("kIOSurfacePixelFormat");
    CFStringRef kSize = cfstr_key("kIOSurfaceAllocSize");

    if (!kWidth || !kHeight || !kBPE || !kBPR || !kFmt) {
        step("  required key missing, abort");
        return NULL;
    }

    step("[2] building dict");
    CFMutableDictionaryRef dict = CFDictionaryCreateMutable(
        kCFAllocatorDefault, 0, &kCFTypeDictionaryKeyCallBacks,
        &kCFTypeDictionaryValueCallBacks);
    if (!dict) { step("  dict alloc failed"); return NULL; }

    CFNumberRef nBPE = CFNumberCreate(NULL, kCFNumberSInt32Type, &bpe);
    CFNumberRef nBPR = CFNumberCreate(NULL, kCFNumberSInt32Type, &bpr);
    CFNumberRef nW = CFNumberCreate(NULL, kCFNumberSInt32Type, &w);
    CFNumberRef nH = CFNumberCreate(NULL, kCFNumberSInt32Type, &h);
    uint32_t fmt = 0x42475241;
    CFNumberRef nFmt = CFNumberCreate(NULL, kCFNumberSInt32Type, &fmt);
    uint32_t allocSize = bpr * h;
    CFNumberRef nSize = CFNumberCreate(NULL, kCFNumberSInt32Type, &allocSize);

    CFDictionarySetValue(dict, kBPE, nBPE);
    CFDictionarySetValue(dict, kBPR, nBPR);
    CFDictionarySetValue(dict, kWidth, nW);
    CFDictionarySetValue(dict, kHeight, nH);
    CFDictionarySetValue(dict, kFmt, nFmt);
    if (kSize) CFDictionarySetValue(dict, kSize, nSize);
    if (kGlobal) CFDictionarySetValue(dict, kGlobal, kCFBooleanTrue);

    step("[3] calling IOSurfaceCreate");
    IOSurfaceRef (*iosCreate)(CFDictionaryRef) =
        (IOSurfaceRef (*)(CFDictionaryRef))resolve("IOSurfaceCreate");
    step("  IOSurfaceCreate=%p", iosCreate);
    IOSurfaceRef surface = iosCreate ? iosCreate(dict) : NULL;
    step("  surface=%p", surface);

    CFRelease(nBPE); CFRelease(nBPR); CFRelease(nW); CFRelease(nH);
    CFRelease(nFmt); CFRelease(nSize);
    CFRelease(dict);

    return surface;
}

int main(int argc, char *argv[]) {
    @autoreleasepool {
        setbuf(stdout, NULL);
        step("yhagent capture");

        uint32_t w = 750, h = 1334;
        const char *outPath = "/var/mobile/yhagent_shot.png";
        if (argc > 1) outPath = argv[1];
        if (argc > 3) { w = (uint32_t)atoi(argv[2]); h = (uint32_t)atoi(argv[3]); }
        step("target %ux%u -> %s", w, h, outPath);

        IOSurfaceRef surface = create_surface(w, h);
        if (!surface) { step("surface creation failed"); return 2; }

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
        step("[4] surface %u x %u, bpr=%u, alloc=%zu", gw, gh, bpr, alloc);

        mach_port_name_t (*getPort)(mach_port_name_t) =
            (mach_port_name_t (*)(mach_port_name_t))resolve("CARenderServerGetServerPort");
        void (*renderDisplay)(mach_port_name_t, CFStringRef, IOSurfaceRef, int, int) =
            (void (*)(mach_port_name_t, CFStringRef, IOSurfaceRef, int, int))
            resolve("CARenderServerRenderDisplay");
        step("[5] getPort=%p renderDisplay=%p", getPort, renderDisplay);
        if (!getPort || !renderDisplay) { CFRelease(surface); return 3; }

        mach_port_name_t port = getPort(0);
        step("[6] server port=%u (0x%x)", port, port);

        step("[7] rendering");
        renderDisplay(port, CFSTR("LCD"), surface, 0, 0);
        step("[8] render returned");

        step("[9] locking surface");
        lock(surface, 0, NULL);
        uint8_t *base = (uint8_t *)getBase(surface);
        step("[10] base=%p", base);

        int nonZero = 0;
        if (base) {
            size_t sample = alloc < (size_t)bpr * 32 ? alloc : (size_t)bpr * 32;
            for (size_t i = 0; i < sample; i++) if (base[i]) nonZero++;
            step("[11] non-zero %d / %zu in first rows", nonZero, sample);
        }
        unlock(surface, 0, NULL);

        step("[12] writing png");
        BOOL ok = NO;
        if (base && nonZero > 0) {
            const size_t dstBPR = (size_t)gw * 4;
            uint8_t *bgra = malloc(dstBPR * gh);
            if (bgra) {
                for (uint32_t y = 0; y < gh; y++) {
                    const uint8_t *src = base + (size_t)y * bpr;
                    uint8_t *dst = bgra + (size_t)y * dstBPR;
                    for (uint32_t x = 0; x < gw; x++) {
                        dst[x*4+0] = src[x*4+3];
                        dst[x*4+1] = src[x*4+2];
                        dst[x*4+2] = src[x*4+1];
                        dst[x*4+3] = src[x*4+0];
                    }
                }
                CGColorSpaceRef cs = CGColorSpaceCreateDeviceRGB();
                CGContextRef ctx = CGBitmapContextCreate(
                    bgra, gw, gh, 8, dstBPR, cs,
                    kCGImageAlphaPremultipliedFirst | kCGBitmapByteOrder32Little);
                step("  ctx=%p", ctx);
                if (ctx) {
                    CGImageRef img = CGBitmapContextCreateImage(ctx);
                    step("  img=%p", img);
                    if (img) {
                        CFURLRef url = CFURLCreateFromFileSystemRepresentation(
                            NULL, (const UInt8 *)outPath, (CFIndex)strlen(outPath), false);
                        CGImageDestinationRef d = CGImageDestinationCreateWithURL(
                            url, CFSTR("public.png"), 1, NULL);
                        step("  dest=%p", d);
                        if (d) {
                            CGImageDestinationAddImage(d, img, NULL);
                            ok = CGImageDestinationFinalize(d);
                            CFRelease(d);
                        }
                        CFRelease(url);
                        CGImageRelease(img);
                    }
                    CGContextRelease(ctx);
                }
                CGColorSpaceRelease(cs);
                free(bgra);
            }
        }

        step("[13] write %s", ok ? "OK" : "FAILED");
        CFRelease(surface);

        struct stat st;
        if (stat(outPath, &st) == 0) step("[14] file %lld bytes", (long long)st.st_size);
        return ok ? 0 : 4;
    }
}