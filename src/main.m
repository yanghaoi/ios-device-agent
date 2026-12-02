#import <Foundation/Foundation.h>
#import <dlfcn.h>

typedef unsigned int mach_port_name_t;
typedef void *IOSurfaceRef;

extern mach_port_name_t CARenderServerGetServerPort(mach_port_name_t bootstrap);
extern void CARenderServerRenderDisplay(mach_port_name_t server, CFStringRef name,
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

int main(int argc, char *argv[]) {
    @autoreleasepool {
        printf("yhagent probe\n---\n");
        probe_symbols();
        printf("---\n");
        mach_port_name_t port = CARenderServerGetServerPort(0);
        printf("%-32s %u (0x%x) valid=%s\n", "server port", port, port,
               (port != 0 && port != 0xffffffff) ? "yes" : "no");
        printf("---\ndone\n");
    }
    return 0;
}