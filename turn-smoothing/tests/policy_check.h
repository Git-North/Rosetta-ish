// The test app's checks of the per-game switch, see policy_check.m. [Claude Opus 5.6, 2026-12-23]

int policy_check(const char *app, const char *dylib);
int hooks_check(const char *expect);
void count_mouse_monitors(void);
int report_warp_traces(void);

#import <Metal/Metal.h>
#import <QuartzCore/QuartzCore.h>
// The crosshair checks, see crosshair_check.m; the pointers are the library's functions.
// [Claude Opus 5.6, 2026-12-24]
int crosshair_check(void (*check)(int, NSString *), id<MTLDevice> device, CAMetalLayer *layer, void *set, void *get, void *read);
