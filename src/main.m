#import <Foundation/Foundation.h>
#import <IOSurface/IOSurface.h>
#import <dlfcn.h>

typedef unsigned int mach_port_t;
typedef void *IOSurfaceRef;

extern mach_port_t CARenderServerGetServerPort(mach_port_t bootstrap);
extern void CARenderServerRenderDisplay(mach_port_t server, CFStringRef name,
                                        IOSurfaceRef surface, int x, int y);

static void probe_symbols(void) {
    const char *names[] = {
        "CARenderServerGetServerPort",
        "CARenderServerRenderDisplay",
        "IOSurfaceCreate",
        "IOSurfaceLock",
        "IOSurfaceUnlock",
        "IOSurfaceGetBaseAddress",
    };
    for (size_t i = 0; i < sizeof(names) / sizeof(names[0]); i++) {
        void *p = dlsym(RTLD_DEFAULT, names[i]);
        printf("%-32s %p\n", names[i], p);
    }
}

static void probe_server_port(void) {
    mach_port_t port = CARenderServerGetServerPort(0);
    printf("%-32s %u (0x%x) valid=%s\n", "server port", port, port,
           (port != 0 && port != 0xffffffff) ? "yes" : "no");
}

static void probe_surface(int width, int height) {
    int bpe = 4;
    int bpr = bpe * width;

    NSDictionary *props = @{
        (id)kIOSurfaceIsGlobal: @YES,
        (id)kIOSurfaceBytesPerElement: @(bpe),
        (id)kIOSurfaceBytesPerRow: @(bpr),
        (id)kIOSurfaceWidth: @(width),
        (id)kIOSurfaceHeight: @(height),
        (id)kIOSurfacePixelFormat: @(0x42475241),
        (id)kIOSurfaceAllocSize: @(bpr * height),
    };

    IOSurfaceRef surface = IOSurfaceCreate((__bridge CFDictionaryRef)props);
    printf("%-32s %p\n", "IOSurfaceCreate", surface);

    if (surface) {
        printf("%-32s %zu x %zu\n", "surface size",
               IOSurfaceGetWidth(surface), IOSurfaceGetHeight(surface));
        printf("%-32s %zu\n", "bytes per row", IOSurfaceGetBytesPerRow(surface));
        printf("%-32s %zu\n", "alloc size", IOSurfaceGetAllocSize(surface));
        CFRelease(surface);
    }
}

int main(int argc, char *argv[]) {
    @autoreleasepool {
        printf("yhagent probe\n");
        printf("---\n");
        probe_symbols();
        printf("---\n");
        probe_server_port();
        printf("---\n");
        probe_surface(750, 1334);
        printf("---\n");
        printf("done\n");
    }
    return 0;
}