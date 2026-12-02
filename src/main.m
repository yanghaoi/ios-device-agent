#import <Foundation/Foundation.h>
#import <CoreGraphics/CoreGraphics.h>
#import <dlfcn.h>
#import <mach/mach.h>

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

int main(void) {
    @autoreleasepool {
        setbuf(stdout, NULL);
        step("display probe");

        const char *names[] = {
            "CARenderServerCopyDisplayInfo",
            "CARenderServerGetDisplayCount",
            "CARenderServerGetDisplayInfo",
            "CARenderServerRenderDisplay",
            "CARenderServerGetServerPort",
            "CARenderServerFlushDisplay",
            "CARenderServerSnapshot",
            "CARenderServerRenderDisplayToFB",
        };
        for (size_t i = 0; i < sizeof(names)/sizeof(names[0]); i++) {
            void *p = resolve(names[i]);
            step("  %-38s %p", names[i], p);
        }

        step("---");
        CFStringRef candidates[] = {
            CFSTR("LCD"),
            CFSTR("Display"),
            CFSTR("Primary"),
            CFSTR("main"),
            CFSTR("Main"),
        };
        const char *labels[] = { "LCD", "Display", "Primary", "main", "Main" };
        for (size_t i = 0; i < sizeof(candidates)/sizeof(candidates[0]); i++) {
            step("  display name candidate: %s", labels[i]);
        }
        step("---");
        step("done");
    }
    return 0;
}