// Shared between turn smoothing's parts: turn_smoothing.m (capture, learning, warp),
// hud_passes.m (render pass tracking and the pre-HUD copy), hud_vision.m (Vision
// HUD mask) and crosshair.m (the crosshair). Why a header: the HUD work doubled the code, and one 2,500-line file was
// hard to follow. Everything here is hidden from other libraries by -fvisibility=hidden.
// [Claude Opus 5.5, 2026-12-22]

#import <Metal/Metal.h>
#import <QuartzCore/QuartzCore.h>
#import <simd/simd.h>
#import <stdatomic.h>

// Captured frames kept. Why 5: up to 3 can be under way in the game, one is on screen and
// one is being processed. [Claude Opus 5.6, 2026-12-23]
#define TS_SLOTS 5
#define TS_GW 320          // HUD mask grid for Vision and mask comparisons
#define TS_GH 180

// Learned camera model: radians per mouse count, horizontal field of view (radians),
// input-to-present latency (seconds).
typedef struct {
	double gx, gy;
	double hfov;
	double latency;
	int active;
} ts_model;

// One mouse sample: raw counts and the camera angles integrated from them.
typedef struct {
	double t, mx, my, yaw, pitch;
} mouse_sample;

// The small luminance picture used for measuring motion. [Claude Opus 5.6, 2026-12-24]
#define TS_LW 256
#define TS_LH 144

// How far the picture moved, in luminance pixels, and whether that could be measured.
typedef struct {
	double dx, dy;
	int ok;
} ts_shift;

// The crosshair mask: a square of the picture, side pixels wide with its corner at x, y.
// Red is shown at its own place, green is cut out of the world. pixels is 0 when there is
// no crosshair. [Claude Opus 5.6, 2026-12-24]
typedef struct {
	id<MTLTexture> tex;
	int x, y, side, pixels;
} ts_cross_mask;

// What the pass tracker did in the frame that is being presented.
typedef struct {
	int has_pre;       // a pre-HUD copy was taken this frame
	int slot;          // ... into pre-HUD slot number
} ts_pre_info;

// HUD handling: 0 off, 1 automatic (pre-HUD copy where possible, else Vision),
// 2 Vision only (for comparing the two).
extern atomic_int ts_hud_mode;
extern atomic_int ts_enabled;           // the warp is drawing
extern atomic_int ts_tracking;          // render passes are being followed
extern atomic_int ts_log_passes;        // ROSETTAISH_TURNSMOOTHING_LOG_PASSES=1
extern atomic_int ts_vision_compare;    // run Vision even where the pre-HUD copy works
extern __thread int ts_own_encoding;    // set around our own encoders on game threads
extern id<MTLDevice> ts_device;
extern id<MTLCommandQueue> ts_queue;
extern id<MTLLibrary> ts_library;
extern double ts_t0;

void ts_log(const char *fmt, ...) __attribute__((format(printf, 1, 2)));
double ts_now(void);
ts_model ts_model_get(void);
mouse_sample ts_mouse_at(double t);
simd_float3x3 ts_cam_rot(double yaw, double pitch);
int ts_interpose(Class target, const char *name, IMP replacement, IMP *previous);
int ts_peek_slot(void);
uint64_t ts_task_gpu_ns(void);
int ts_holding(void);                    // the menu hold is on
void ts_gpu_measure(int on);             // sum GPU time of other code's command buffers
double ts_gpu_measured_ms(void);         // ... and take the sum
extern _Atomic(void *) ts_game_queue;    // the queue that presents the game's drawable; only compared

int ts_lum_refine(const float *old, const float *now, double *dx, double *dy);

// crosshair.m. All but the first three run on the processing queue. [Claude Opus 5.6, 2026-12-24]
extern atomic_int ts_cross_on;
ts_cross_mask ts_cross_get(void);
int ts_cross_ready(void);
void ts_cross_frame(id<MTLCommandBuffer> cb, id<MTLTexture> world, const float *lum, ts_shift moved, double t);
void ts_cross_after_frame(void);
void ts_cross_reset(void);

// hud_passes.m
void ts_passes_install(id<MTLDevice> device, Class command_buffer_class);
void ts_passes_note_drawable(id<MTLTexture> texture);
ts_pre_info ts_passes_frame_end(id<MTLTexture> presented);
id<MTLTexture> ts_passes_pre_texture(int slot);
int ts_passes_armed(void);

// hud_vision.m
void ts_vision_frame(id<MTLCommandBuffer> cb, id<MTLTexture> final_image, id<MTLTexture> pre_hud, double t);
void ts_vision_after_frame(void);
id<MTLTexture> ts_vision_mask(void);
int ts_vision_grid(const char *which, uint8_t *out);
double ts_vision_stat(const char *key);
