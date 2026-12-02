#import <Foundation/Foundation.h>
#import <CoreGraphics/CoreGraphics.h>
#import <ImageIO/ImageIO.h>
#import <dlfcn.h>
#import <mach/mach.h>
#import <sys/stat.h>

static void step(const char *fmt, ...) {
    va_list ap; va_start(ap, fmt);
    vfprintf(stdout, fmt, ap); va_end(ap);
    fprintf(stdout, "\n"); fflush(stdout);
}

static void *resolve(const char *name) {
    void *p = dlsym(RTLD_DEFAULT, name);
    if (p) return p;
    const char *libs[] = {
        "/System/Library/Frameworks/QuartzCore.framework/QuartzCore",
        "/System/Library/Frameworks/IOSurface.framework/IOSurface",
    };
    for (size_t i = 0; i < sizeof(libs)/sizeof(libs[0]); i++) {
        void *h = dlopen(libs[i], RTLD_LAZY);
        if (!h) continue;
        p = dlsym(h, name);
        if (p) return p;
    }
    return NULL;
}

static NSString *nsstr_key(const char *symName) {
    void *sym = resolve(symName);
    if (!sym) { step("  key %s MISSING", symName); return nil; }
    return *(NSString *__strong *)sym;
}

static IOSurfaceRef create_surface(uint32_t w, uint32_t h) {
    uint32_t bpe = 4, bpr = w * bpe;

    NSMutableDictionary *d = [NSMutableDictionary dictionary];
    void *k;
    if ((k = resolve("kIOSurfaceWidth"))) d[(__bridge id)*(CFStringRef *)k] = @(w);
    if ((k = resolve("kIOSurfaceHeight"))) d[(__bridge id)*(CFStringRef *)k] = @(h);
    if ((k = resolve("kIOSurfaceBytesPerElement"))) d[(__bridge id)*(CFStringRef *)k] = @(bpe);
    if ((k = resolve("kIOSurfaceBytesPerRow"))) d[(__bridge id)*(CFStringRef *)k] = @(bpr);
    if ((k = resolve("kIOSurfacePixelFormat"))) d[(__bridge id)*(CFStringRef *)k] = @(0x42475241);
    if ((k = resolve("kIOSurfaceAllocSize"))) d[(__bridge id)*(CFStringRef *)k] = @(bpr * h);
    if ((k = resolve("kIOSurfaceIsGlobal"))) d[(__bridge id)*(CFStringRef *)k] = @YES;

    step("[1] dict has %lu keys", (unsigned long)d.count);

    IOSurfaceRef (*iosCreate)(CFDictionaryRef) =
        (IOSurfaceRef (*)(CFDictionaryRef))resolve("IOSurfaceCreate");
    IOSurfaceRef surface = iosCreate ? iosCreate((__bridge CFDictionaryRef)d) : NULL;
    step("[2] surface=%p", surface);
    return surface;
}

static BOOL save_png(uint8_t *bgra, uint32_t w, uint32_t h, const char *path) {
    size_t dstBPR = (size_t)w * 4;
    CGColorSpaceRef cs = CGColorSpaceCreateDeviceRGB();
    CGContextRef ctx = CGBitmapContextCreate(bgra, w, h, 8, dstBPR, cs,
        kCGImageAlphaPremultipliedFirst | kCGBitmapByteOrder32Little);
    if (!ctx) { CGColorSpaceRelease(cs); return NO; }

    CGImageRef img = CGBitmapContextCreateImage(ctx);
    BOOL ok = NO;
    if (img) {
        CFURLRef url = CFURLCreateFromFileSystemRepresentation(
            NULL, (const UInt8 *)path, (CFIndex)strlen(path), false);
        CGImageDestinationRef dst = CGImageDestinationCreateWithURL(
            url, CFSTR("public.png"), 1, NULL);
        if (dst) {
            CGImageDestinationAddImage(dst, img, NULL);
            ok = CGImageDestinationFinalize(dst);
            CFRelease(dst);
        }
        CFRelease(url);
        CGImageRelease(img);
    }
    CGContextRelease(ctx);
    CGColorSpaceRelease(cs);
    return ok;
}

int main(int argc, char *argv[]) {
    @autoreleasepool {
        setbuf(stdout, NULL);
        step("yhagent capture v2");

        uint32_t w = 750, h = 1334;
        const char *outPath = "/var/mobile/yhagent_shot.png";
        if (argc > 1) outPath = argv[1];

        IOSurfaceRef surface = create_surface(w, h);
        if (!surface) return 1;

        uint32_t (*getW)(IOSurfaceRef) = (uint32_t (*)(IOSurfaceRef))resolve("IOSurfaceGetWidth");
        uint32_t (*getH)(IOSurfaceRef) = (uint32_t (*)(IOSurfaceRef))resolve("IOSurfaceGetHeight");
        uint32_t (*getBPR)(IOSurfaceRef) = (uint32_t (*)(IOSurfaceRef))resolve("IOSurfaceGetBytesPerRow");
        size_t (*getAlloc)(IOSurfaceRef) = (size_t (*)(IOSurfaceRef))resolve("IOSurfaceGetAllocSize");
        void *(*getBase)(IOSurfaceRef) = (void *(*)(IOSurfaceRef))resolve("IOSurfaceGetBaseAddress");
        int (*lock)(IOSurfaceRef, uint32_t, void *) = (int (*)(IOSurfaceRef, uint32_t, void *))resolve("IOSurfaceLock");
        int (*unlock)(IOSurfaceRef, uint32_t, void *) = (int (*)(IOSurfaceRef, uint32_t, void *))resolve("IOSurfaceUnlock");

        uint32_t gw = getW(surface), gh = getH(surface), bpr = getBPR(surface);
        size_t alloc = getAlloc(surface);
        step("[3] surface %ux%u bpr=%u alloc=%zu", gw, gh, bpr, alloc);

        mach_port_t (*getPort)(const char *) =
            (mach_port_t (*)(const char *))resolve("CARenderServerGetServerPort");
        void (*renderDisplay)(mach_port_t, CFStringRef, IOSurfaceRef, int, int) =
            (void (*)(mach_port_t, CFStringRef, IOSurfaceRef, int, int))
            resolve("CARenderServerRenderDisplay");
        step("[4] getPort=%p renderDisplay=%p", getPort, renderDisplay);
        if (!getPort || !renderDisplay) { CFRelease(surface); return 2; }

        mach_port_t port = getPort(NULL);
        step("[5] port(NULL)=%u (0x%x)", port, port);

        const char *displayNames[] = { "defaultDisplay", "LCD", "Display" };
        for (size_t i = 0; i < sizeof(displayNames)/sizeof(displayNames[0]); i++) {
            step("[6.%zu] render with \"%s\"", i + 1, displayNames[i]);
            CFStringRef name = CFStringCreateWithCString(NULL, displayNames[i], kCFStringEncodingUTF8);
            renderDisplay(port, name, surface, 0, 0);
            CFRelease(name);

            lock(surface, 0, NULL);
            uint8_t *base = (uint8_t *)getBase(surface);
            int nonZero = 0;
            size_t sample = alloc < (size_t)bpr * 32 ? alloc : (size_t)bpr * 32;
            if (base) for (size_t j = 0; j < sample; j++) if (base[j]) nonZero++;
            unlock(surface, 0, NULL);
            step("       non-zero %d / %zu", nonZero, sample);

            if (nonZero > 0 && base) {
                step("[7] got data, writing png");
                size_t dstBPR = (size_t)gw * 4;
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
                    BOOL ok = save_png(bgra, gw, gh, outPath);
                    free(bgra);
                    step("[8] png %s", ok ? "OK" : "FAILED");
                    struct stat st;
                    if (ok && stat(outPath, &st) == 0)
                        step("[9] %lld bytes", (long long)st.st_size);
                    CFRelease(surface);
                    return ok ? 0 : 3;
                }
            }
        }

        step("[!] all display names produced an empty surface");
        CFRelease(surface);
        return 4;
    }
}