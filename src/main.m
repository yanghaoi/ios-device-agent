#import <Foundation/Foundation.h>
#import <dlfcn.h>

typedef unsigned int mach_port_name_t;

static void *resolve(const char *name) {
    void *p = dlsym(RTLD_DEFAULT, name);
    if (!p) {
        void *h = dlopen("/System/Library/Frameworks/QuartzCore.framework/QuartzCore",
                         RTLD_LAZY);
        if (h) p = dlsym(h, name);
    }
    if (!p) {
        void *h = dlopen("/System/Library/Frameworks/IOSurface.framework/IOSurface",
                         RTLD_LAZY);
        if (h) p = dlsym(h, name);
    }
    return p;
}

int main(int argc, char *argv[]) {
    @autoreleasepool {
        printf("yhagent probe\n---\n");

        const char *names[] = {
            "CARenderServerGetServerPort",
            "CARenderServerRenderDisplay",
            "IOSurfaceCreate",
            "IOSurfaceLock",
            "IOSurfaceUnlock",
            "IOSurfaceGetBaseAddress",
            "IOSurfaceGetWidth",
            "IOSurfaceGetHeight",
            "IOSurfaceGetBytesPerRow",
            "IOSurfaceGetAllocSize",
        };

        for (size_t i = 0; i < sizeof(names) / sizeof(names[0]); i++) {
            void *p = resolve(names[i]);
            printf("%-32s %p %s\n", names[i], p, p ? "OK" : "MISSING");
        }

        printf("---\n");

        void *getPortSym = resolve("CARenderServerGetServerPort");
        if (getPortSym) {
            mach_port_name_t (*getPort)(mach_port_name_t) =
                (mach_port_name_t (*)(mach_port_name_t))getPortSym;
            mach_port_name_t port = getPort(0);
            printf("%-32s %u (0x%x) valid=%s\n", "server port", port, port,
                   (port != 0 && port != 0xffffffff) ? "yes" : "no");
        } else {
            printf("%-32s SKIPPED (symbol missing)\n", "server port");
        }

        printf("---\n");
        printf("kIOSurfaceWidth              %p\n", resolve("kIOSurfaceWidth"));
        printf("kIOSurfaceHeight             %p\n", resolve("kIOSurfaceHeight"));
        printf("kIOSurfaceBytesPerElement    %p\n", resolve("kIOSurfaceBytesPerElement"));
        printf("kIOSurfaceBytesPerRow        %p\n", resolve("kIOSurfaceBytesPerRow"));
        printf("kIOSurfacePixelFormat        %p\n", resolve("kIOSurfacePixelFormat"));
        printf("kIOSurfaceAllocSize          %p\n", resolve("kIOSurfaceAllocSize"));
        printf("kIOSurfaceIsGlobal           %p\n", resolve("kIOSurfaceIsGlobal"));

        printf("---\ndone\n");
    }
    return 0;
}