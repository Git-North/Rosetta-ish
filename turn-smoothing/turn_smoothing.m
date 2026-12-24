// Turn smoothing: turn-only asynchronous reprojection, injected into the game process.
// Why: a game drawn at a low, steady frame rate still shows camera turns at the display's
// refresh rate. On every refresh the newest game frame is rotated by the mouse turn it has
// not drawn yet. A pure rotation needs no depth, so this works below every engine
// (D3DMetal, DXMT, DXVK/MoltenVK all end in a CAMetalLayer drawable). Walking is not warped.
// Experimental and opt-in: does nothing unless game_policy.c says yes for this game.
// [Claude Opus 5.6, 2026-12-23]
// The HUD is kept still on top of the turned world by hud_passes.m (an exact pre-HUD copy
// where the game draws its HUD in its own final passes) or hud_vision.m (a Vision mask).
// [Claude Opus 5.5, 2026-12-22]
//
// Ideas taken from an existing Windows add-on, credited in README.md. Only its README and
// docs were read, no code: learning how the camera answers the
// mouse from how the picture moves, a lower-resolution memory of scenery seen before for
// areas a turn reveals, and stretched edge pixels as the last fallback. Everything here is
// written for this file. [Claude Opus 5.5, 2026-12-22]

#import <AppKit/AppKit.h>
#import <ImageIO/ImageIO.h>
#import <Metal/Metal.h>
#import <QuartzCore/QuartzCore.h>
#import <simd/simd.h>

#import <crt_externs.h>
#import <errno.h>
#import <fcntl.h>
#import <mach-o/dyld.h>
#import <math.h>
#import <objc/runtime.h>
#import <os/lock.h>
#import <stdatomic.h>
#import <stdio.h>
#import <stdlib.h>
#import <string.h>

#import <pthread.h>

#import "turn_smoothing.h"
#import "game_policy.h"

#pragma mark - Settings and shared state

// Tunables. Why these numbers: latency in 0.5 ms steps up to 60 ms, because mouse moves
// reach the main thread in bursts (120 Hz in the test app) and a coarser step lands on the
// wrong side of a burst; 256x144 luminance is enough for sub-pixel picture motion and costs
// ~1 ms of CPU; 6 px/degree history is about a quarter of a 1080p frame's density, the
// same choice as the project credited in README.md. [Claude Opus 5.5, 2026-12-22]
#define LW TS_LW
#define LH TS_LH
#define CW (LW / 4)
#define CH (LH / 4)
#define TS_LAT_N 121
#define TS_LAT_STEP 0.0005
#define TS_FOV_MIN 40
#define TS_FOV_N 91
#define TS_MOUSE_RING 8192
#define TS_PANO_PPD 6.0
#define TS_DECAY 0.995
#define TS_PITCH_LIMIT (89.0 * M_PI / 180.0)

atomic_int ts_enabled;
atomic_int ts_hud_mode = 1;         // shared flags, see turn_smoothing.h [Claude Opus 5.5, 2026-12-22]
atomic_int ts_tracking;
atomic_int ts_log_passes;
atomic_int ts_vision_compare;
static atomic_int ts_history = 1;
static atomic_int ts_tint;
static atomic_int ts_log_stats = 1;
static double ts_crop = 0.03;
static double ts_max_age = 0.25;
double ts_t0;

// Manual overrides; a negative value means "learn it". [Claude Opus 5.5, 2026-12-22]
static double ov_hfov = -1, ov_gain_x = -1e9, ov_gain_y = -1e9, ov_latency = -1;

// Logs to stderr, which Rosetta-ish's game logs collect. [Claude Opus 5.5, 2026-12-22]
void ts_log(const char *fmt, ...)
{
	va_list ap;
	va_start(ap, fmt);
	fputs("turn_smoothing: ", stderr);
	vfprintf(stderr, fmt, ap);
	fputc('\n', stderr);
	va_end(ap);
	fflush(stderr);
}

// Seconds on the same clock as CADisplayLink and Metal's GPU times. [Claude Opus 5.5, 2026-12-22]
double ts_now(void) { return CACurrentMediaTime(); }

#pragma mark - Mouse history

// Mouse history (mouse_sample is in turn_smoothing.h): raw counts plus the camera angles
// integrated with the gain known then. Why both: learning needs raw counts, the warp needs
// angles that saturate at the pitch limit like games do. [Claude Opus 5.5, 2026-12-22]

static os_unfair_lock mouse_lock = OS_UNFAIR_LOCK_INIT;
static mouse_sample mouse_ring[TS_MOUSE_RING];
static uint64_t mouse_count;

// Learned (or overridden) model (ts_model is in turn_smoothing.h), read by the display tick
// and the mouse handler.

static os_unfair_lock model_lock = OS_UNFAIR_LOCK_INIT;
static ts_model model = {0, 0, M_PI / 2, 0.008, 0};
static double hold_until;
_Atomic(void *) ts_game_queue;
static atomic_int gpu_measuring;
static os_unfair_lock gpu_measure_lock = OS_UNFAIR_LOCK_INIT;
static double gpu_measured;

// The hold for menus, for the Vision mask (no learning while the picture ignores the mouse).
// [Claude Opus 5.5, 2026-12-22]
int ts_holding(void)
{
	return ts_now() < hold_until;
}

// GPU time of command buffers that are neither the game's nor ours, committed while
// measuring is on: Vision's own work. Why: the task GPU counter stays 0 on Apple GPUs.
// [Claude Opus 5.5, 2026-12-22]
void ts_gpu_measure(int on)
{
	atomic_store(&gpu_measuring, on);
}

double ts_gpu_measured_ms(void)
{
	os_unfair_lock_lock(&gpu_measure_lock);
	double ms = gpu_measured * 1000;
	gpu_measured = 0;
	os_unfair_lock_unlock(&gpu_measure_lock);
	return ms;
}
static FILE *debug_file;        // ROSETTAISH_TURNSMOOTHING_DEBUG=<path>: pairs and mouse moves
static atomic_int holds;

// Copy of the model under its lock; read from the main thread and the learning queue.
// [Claude Opus 5.5, 2026-12-22]
ts_model ts_model_get(void)
{
	os_unfair_lock_lock(&model_lock);
	ts_model m = model;
	os_unfair_lock_unlock(&model_lock);
	return m;
}

// Adds a mouse move to the history, integrating the camera with the current gain.
// Runs on the main thread from the event monitor. [Claude Opus 5.5, 2026-12-22]
static void mouse_moved(double dx, double dy)
{
	ts_model m = ts_model_get();
	double t = ts_now();

	os_unfair_lock_lock(&mouse_lock);
	mouse_sample s = mouse_ring[(mouse_count - 1) % TS_MOUSE_RING];
	s.t = t;
	s.mx += dx;
	s.my += dy;
	s.yaw = remainder(s.yaw + m.gx * dx, 2 * M_PI);
	s.pitch = fmin(fmax(s.pitch + m.gy * dy, -TS_PITCH_LIMIT), TS_PITCH_LIMIT);
	mouse_ring[mouse_count % TS_MOUSE_RING] = s;
	mouse_count++;
	os_unfair_lock_unlock(&mouse_lock);
	if (debug_file)
		fprintf(debug_file, "M %.6f %.1f %.1f\n", t, s.mx, s.my);
}

// Newest sample at or before t (the oldest kept one if t is older). Scans back from the
// newest because lookups are at most ~100 ms old. [Claude Opus 5.5, 2026-12-22]
mouse_sample ts_mouse_at(double t)
{
	os_unfair_lock_lock(&mouse_lock);
	uint64_t n = mouse_count < TS_MOUSE_RING ? mouse_count : TS_MOUSE_RING;
	mouse_sample s = mouse_ring[(mouse_count - n) % TS_MOUSE_RING];
	for (uint64_t i = 1; i <= n; i++) {
		mouse_sample c = mouse_ring[(mouse_count - i) % TS_MOUSE_RING];
		if (c.t <= t) {
			s = c;
			break;
		}
	}
	os_unfair_lock_unlock(&mouse_lock);
	return s;
}

// The current camera, from the newest mouse sample. [Claude Opus 5.5, 2026-12-22]
static mouse_sample mouse_newest(void)
{
	os_unfair_lock_lock(&mouse_lock);
	mouse_sample s = mouse_ring[(mouse_count - 1) % TS_MOUSE_RING];
	os_unfair_lock_unlock(&mouse_lock);
	return s;
}

#pragma mark - Captured frames

static os_unfair_lock slot_lock = OS_UNFAIR_LOCK_INIT;
static id<MTLTexture> slots[TS_SLOTS];
static uint64_t write_count;

static os_unfair_lock frame_lock = OS_UNFAIR_LOCK_INIT;
static id<MTLTexture> latest_tex, latest_pre;
static double latest_t;
static uint64_t latest_serial;

id<MTLDevice> ts_device;
id<MTLCommandQueue> ts_queue;
static dispatch_queue_t proc_queue;
static atomic_uintptr_t warp_layer_id;

// Stats, reset every second by the display tick. [Claude Opus 5.5, 2026-12-22]
static os_unfair_lock stats_lock = OS_UNFAIR_LOCK_INIT;
static struct {
	int ticks, frames, warp_n, proc_n;
	double warp_ms, warp_max, proc_ms, proc_max, learn_ms;
} acc, shown;
static double shown_warp_hz, shown_src_hz, stats_since, log_since;

static void process_frame(id<MTLTexture> tex, id<MTLTexture> pre, double t);
static void attach_to_layer(CAMetalLayer *layer);
static __weak CAMetalLayer *game_layer;

// Which slot is being processed (-1: none), under slot_lock, and counters for the tests.
// Why only one: a game faster than the processing would otherwise pile up frames without
// end, and overwrite the slots of the waiting ones. [Claude Opus 5.6, 2026-12-23]
static int busy_slot = -1, skip_capture;
static _Atomic double last_gpu_ms, last_cpu_ms, last_warp_ms;
static atomic_int proc_waiting, proc_waiting_max, frames_skipped, frames_processed, test_slow_ms;

// The slot the next capture will write; the pre-HUD copy goes into the same slot number.
// -1 when that slot is still being processed: then the whole frame is left out, because a
// frame without its pre-HUD copy would make the HUD jump. [Claude Opus 5.6, 2026-12-23]
int ts_peek_slot(void)
{
	os_unfair_lock_lock(&slot_lock);
	int i = (int)(write_count % TS_SLOTS);
	if (i == busy_slot) {
		skip_capture = 1;
		i = -1;
	}
	os_unfair_lock_unlock(&slot_lock);
	return i;
}

// Takes a captured frame for processing, if nothing else is being processed and the game
// can't be about to write its slot: the last test also covers a pre-HUD copy that is
// already on its way there. [Claude Opus 5.6, 2026-12-23]
static int claim_slot(uint64_t serial)
{
	os_unfair_lock_lock(&slot_lock);
	int ok = busy_slot < 0 && write_count - serial < TS_SLOTS - 1;
	if (ok)
		busy_slot = (int)((serial - 1) % TS_SLOTS);
	os_unfair_lock_unlock(&slot_lock);
	return ok;
}

static void release_slot(void)
{
	os_unfair_lock_lock(&slot_lock);
	busy_slot = -1;
	os_unfair_lock_unlock(&slot_lock);
}

// A game frame finished on the GPU: make it the newest one and start learning and history
// work, unless an earlier frame is still being worked on; then this one is only shown. pre
// is the frame's pre-HUD copy, or nil. Runs on Metal's completion thread. The layer is
// compared through the weak pointer, not by address: a new layer can get the address of a
// freed one. [Claude Opus 5.6, 2026-12-23]
static void frame_done(uint64_t serial, double t, id<MTLTexture> tex, id<MTLTexture> pre, CAMetalLayer *layer)
{
	os_unfair_lock_lock(&frame_lock);
	if (serial > latest_serial) {
		latest_serial = serial;
		latest_tex = tex;
		latest_pre = pre;
		latest_t = t;
	}
	os_unfair_lock_unlock(&frame_lock);

	os_unfair_lock_lock(&stats_lock);
	acc.frames++;
	os_unfair_lock_unlock(&stats_lock);

	if (layer != nil && layer != game_layer)
		dispatch_async(dispatch_get_main_queue(), ^{ attach_to_layer(layer); });

	if (!claim_slot(serial)) {
		atomic_fetch_add(&frames_skipped, 1);
		return;
	}
	int waiting = atomic_fetch_add(&proc_waiting, 1) + 1;
	if (waiting > atomic_load(&proc_waiting_max))
		atomic_store(&proc_waiting_max, waiting);
	dispatch_async(proc_queue, ^{
		if (atomic_load(&test_slow_ms))
			usleep((useconds_t)atomic_load(&test_slow_ms) * 1000);
		process_frame(tex, pre, t);
		atomic_fetch_sub(&proc_waiting, 1);
		release_slot();
	});
}

// Copies the drawable into a private slot inside the game's own command buffer, right
// before it commits. Why here and not at presentDrawable:: a game may call presentDrawable:
// before it encodes the pass that draws the frame; at commit every encoder has ended, so
// the copy is ordered after all of the game's drawing. info says whether the pass tracker
// took a pre-HUD copy for this frame, into the same slot number. [Claude Opus 5.5, 2026-12-22]
static void capture(id<MTLCommandBuffer> buffer, id<CAMetalDrawable> drawable, ts_pre_info info)
{
	static int fb_only_logged;
	id<MTLTexture> src = drawable.texture;
	if (src == nil)
		return;
	if (src.framebufferOnly) {
		if (!fb_only_logged++)
			ts_log("drawable is framebufferOnly, frame not captured (layer set up before the hook?)");
		return;
	}

	NSUInteger w = src.width, h = src.height;
	MTLPixelFormat fmt = src.pixelFormat;

	os_unfair_lock_lock(&slot_lock);
	int index = (int)(write_count % TS_SLOTS);
	if (skip_capture || index == busy_slot) {   // still being processed, see ts_peek_slot()
		skip_capture = 0;
		os_unfair_lock_unlock(&slot_lock);
		atomic_fetch_add(&frames_skipped, 1);
		return;
	}
	uint64_t serial = ++write_count;
	id<MTLTexture> dst = slots[index];
	if (dst == nil || dst.width != w || dst.height != h || dst.pixelFormat != fmt ||
	    dst.device != buffer.device) {
		MTLTextureDescriptor *d = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:fmt
		                                                                            width:w
		                                                                           height:h
		                                                                        mipmapped:NO];
		d.usage = MTLTextureUsageShaderRead;
		d.storageMode = MTLStorageModePrivate;
		dst = [buffer.device newTextureWithDescriptor:d];
		slots[index] = dst;
	}
	os_unfair_lock_unlock(&slot_lock);
	if (dst == nil)
		return;
	id<MTLTexture> pre = info.has_pre && info.slot == index ? ts_passes_pre_texture(index) : nil;
	if (pre != nil && (pre.width != w || pre.height != h || pre.pixelFormat != fmt))
		pre = nil;

	ts_own_encoding = 1;
	id<MTLBlitCommandEncoder> blit = [buffer blitCommandEncoder];
	[blit copyFromTexture:src toTexture:dst];
	[blit endEncoding];
	ts_own_encoding = 0;

	double t = ts_now();
	__weak CAMetalLayer *weak_layer = drawable.layer;
	[buffer addCompletedHandler:^(id<MTLCommandBuffer> done) {
		if (done.status == MTLCommandBufferStatusCompleted)
			frame_done(serial, t, dst, pre, weak_layer);
	}];
}

#pragma mark - Hooks

static const char present_key;
typedef void (*present_fn)(id, SEL, id);
typedef void (*present_time_fn)(id, SEL, id, CFTimeInterval);
typedef void (*commit_fn)(id, SEL);
typedef id (*next_drawable_fn)(id, SEL);

static present_fn next_present;
static present_time_fn next_present_at, next_present_after;
static commit_fn next_commit;
static next_drawable_fn next_next_drawable;

// Remembers which drawable a command buffer presents; the copy happens at commit.
// Our own warp layer is skipped. [Claude Opus 5.5, 2026-12-22]
static void note_present(id buffer, id drawable)
{
	if ((!atomic_load(&ts_enabled) && !atomic_load(&ts_tracking)) || drawable == nil)
		return;
	if ((uintptr_t)(__bridge void *)[(id<CAMetalDrawable>)drawable layer] == atomic_load(&warp_layer_id))
		return;
	objc_setAssociatedObject(buffer, &present_key, drawable, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
}

// The three present variants and commit: note the drawable, copy it at commit.
// [Claude Opus 5.5, 2026-12-22]
static void hook_present(id buffer, SEL sel, id drawable)
{
	note_present(buffer, drawable);
	next_present(buffer, sel, drawable);
}

static void hook_present_at(id buffer, SEL sel, id drawable, CFTimeInterval when)
{
	note_present(buffer, drawable);
	next_present_at(buffer, sel, drawable, when);
}

static void hook_present_after(id buffer, SEL sel, id drawable, CFTimeInterval duration)
{
	note_present(buffer, drawable);
	next_present_after(buffer, sel, drawable, duration);
}

static void hook_commit(id buffer, SEL sel)
{
	if (atomic_load(&gpu_measuring)) {
		id<MTLCommandBuffer> cb = buffer;
		void *q = (__bridge void *)cb.commandQueue;
		if (q != (__bridge void *)ts_queue && q != ts_game_queue)
			[cb addCompletedHandler:^(id<MTLCommandBuffer> done) {
				os_unfair_lock_lock(&gpu_measure_lock);
				gpu_measured += done.GPUEndTime - done.GPUStartTime;
				os_unfair_lock_unlock(&gpu_measure_lock);
			}];
	}
	id drawable = objc_getAssociatedObject(buffer, &present_key);
	if (drawable != nil) {
		objc_setAssociatedObject(buffer, &present_key, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
		ts_game_queue = (__bridge void *)[(id<MTLCommandBuffer>)buffer commandQueue];
		ts_pre_info info = ts_passes_frame_end([(id<CAMetalDrawable>)drawable texture]);
		if (atomic_load(&ts_enabled))
			capture(buffer, drawable, info);
	}
	next_commit(buffer, sel);
}

// Replaces a method where it is defined. Same approach as overlay_shim.m's interpose(), so
// hooks from either library chain through each other. The old method is stored before the
// swap as well, because the game may already be drawing on another thread and would call
// through an empty pointer. [Claude Opus 5.6, 2026-12-23]
int ts_interpose(Class target, const char *name, IMP replacement, IMP *previous)
{
	Method m = target ? class_getInstanceMethod(target, sel_registerName(name)) : NULL;
	if (m == NULL)
		return 0;
	*previous = method_getImplementation(m);
	*previous = method_setImplementation(m, replacement);
	return 1;
}

// Hooks the command buffer class this device hands out, found from a probe buffer.
// Why a probe: MTLCommandBuffer is a protocol; the class is private and per GPU family.
// Not covered: Metal 4 queues (MTL4CommandQueue signalDrawable:), drawables presented
// directly with -present, and the Metal debug layer's wrapper class. [Claude Opus 5.5, 2026-12-22]
static void ensure_buffer_hooks(id<MTLDevice> device)
{
	static dispatch_once_t once;
	dispatch_once(&once, ^{
		ts_device = device;
		ts_queue = [device newCommandQueue];
		ts_queue.label = @"turn_smoothing";
		Class cls = object_getClass([ts_queue commandBuffer]);
		int n = ts_interpose(cls, "presentDrawable:", (IMP)hook_present, (IMP *)&next_present);
		n += ts_interpose(cls, "presentDrawable:atTime:", (IMP)hook_present_at, (IMP *)&next_present_at);
		n += ts_interpose(cls, "presentDrawable:afterMinimumDuration:", (IMP)hook_present_after,
		               (IMP *)&next_present_after);
		n += ts_interpose(cls, "commit", (IMP)hook_commit, (IMP *)&next_commit);
		ts_log("command buffer class %s, %d of 4 methods hooked", class_getName(cls), n);
		if (atomic_load(&ts_tracking))
			ts_passes_install(device, cls);
	});
}

static void setup_main_thread(void);

// Every drawable the game asks for: make it copyable (framebufferOnly = NO) and install
// the command buffer hooks for the layer's device. With only pass logging on, the layer
// is left as it is and the drawable's texture is noted for the pass tracker.
// [Claude Opus 5.5, 2026-12-22]
static id hook_next_drawable(id self, SEL sel)
{
	int enabled = atomic_load(&ts_enabled), tracking = atomic_load(&ts_tracking);
	if (!(enabled || tracking) || (uintptr_t)(__bridge void *)self == atomic_load(&warp_layer_id))
		return next_next_drawable(self, sel);
	CAMetalLayer *layer = self;
	if (enabled && layer.framebufferOnly)
		layer.framebufferOnly = NO;
	if (layer.device != nil) {
		ensure_buffer_hooks(layer.device);
		if (enabled) {
			static dispatch_once_t once;
			dispatch_once(&once, ^{ dispatch_async(dispatch_get_main_queue(), ^{ setup_main_thread(); }); });
		}
	}
	id<CAMetalDrawable> drawable = next_next_drawable(self, sel);
	if (tracking && drawable != nil)
		ts_passes_note_drawable(drawable.texture);
	return drawable;
}

#pragma mark - GPU programs

// Shaders, compiled at run time from source. Why: one source for both the arm64 and the
// x86_64 slice, and no metallib step in the Makefile. [Claude Opus 5.5, 2026-12-22]
static NSString *const shader_source = @R"MSL(
#include <metal_stdlib>
using namespace metal;

constexpr sampler lin(filter::linear, address::clamp_to_edge);
constexpr sampler panoS(filter::linear, s_address::repeat, t_address::clamp_to_edge);

struct WarpU {
	float3x3 cur;
	float3x3 frameInv;
	float2 srcSize;
	float2 panoSize;
	float focal;
	float crop;
	float now;
	float maxAge;
	float fadeStart;
	uint history;
	uint tint;
	uint hudMode;      // 0 none, 1 exact mask (src is the pre-HUD copy), 2 Vision mask
	float2 maskSize;
	float2 crossAt;    // the crosshair window's corner, in pixels
	float crossSide;   // ... and its side; 0 when there is no crosshair
};

struct PanoU {
	float3x3 frameInv;
	float2 srcSize;
	float2 panoSize;
	uint2 origin;
	uint2 count;
	float focal;
	float time;
	uint useMask;      // skip texels under the Vision HUD mask
	float crossSide;   // crosshair window as in WarpU, skipped too
	float2 crossAt;
};

constant float2 dirs[8] = {float2(1, 0), float2(-1, 0), float2(0, 1), float2(0, -1),
                           float2(0.7071, 0.7071), float2(-0.7071, 0.7071), float2(0.7071, -0.7071),
                           float2(-0.7071, -0.7071)};

struct VOut { float4 pos [[position]]; float2 uv; };

// Full-screen triangle.
vertex VOut ts_vs(uint vid [[vertex_id]])
{
	float2 p = float2((vid << 1) & 2, vid & 2);
	VOut o;
	o.pos = float4(p * 2.0 - 1.0, 0.0, 1.0);
	o.uv = float2(p.x, 1.0 - p.y);
	return o;
}

// History panorama at a world direction: colour, and in .a how young it is (1 = fresh,
// 0 = older than maxAge or never seen).
static float4 history_at(float3 world, constant WarpU &u, texture2d<float> pano, texture2d<float> panoT)
{
	float yaw = atan2(world.x, world.z);
	float pitch = asin(clamp(world.y, -1.0, 1.0));
	float2 puv = float2(yaw / (2.0 * M_PI_F) + 0.5, 0.5 - pitch / M_PI_F);
	uint2 tp = uint2(min(fract(puv.x) * u.panoSize.x, u.panoSize.x - 1.0),
	                 min(clamp(puv.y, 0.0, 1.0) * u.panoSize.y, u.panoSize.y - 1.0));
	float t = panoT.read(tp).r;
	float w = t > 0.0 ? 1.0 - smoothstep(u.fadeStart, u.maxAge, u.now - t) : 0.0;
	return float4(w > 0.0 ? pano.sample(panoS, puv).rgb : float3(0.0), w);
}

// World behind a HUD element that the Vision mask cut out of the source frame: the nearest
// unmasked pixels in 8 directions (1 to 64 mask cells away), weighted by closeness, the
// same idea as the stretched edges.
static float4 fill_hud_hole(texture2d<float> src, texture2d<float> mask, float2 fuv, float2 cell)
{
	float4 acc = 0.0;
	float wsum = 0.0;
	for (int d = 0; d < 8; d++) {
		float dist = 1.0;
		for (int k = 0; k < 7; k++, dist *= 2.0) {
			float2 p = fuv + dirs[d] * dist * cell;
			if (any(p < 0.0) || any(p > 1.0))
				break;
			if (mask.sample(lin, p).r < 0.25) {
				acc += src.sample(lin, p) / dist;
				wsum += 1.0 / dist;
				break;
			}
		}
	}
	return wsum > 0.0 ? acc / wsum : src.sample(lin, fuv);
}

// How much of a picture position (in pixels) is cut out for the crosshair, 0 to 1.
static float cross_cut(texture2d<float> cross, float2 px, float2 at, float side)
{
	float2 q = px - at;
	return any(q <= 0.0) || any(q >= side) ? 0.0 : cross.sample(lin, q / side).g;
}

// World behind the crosshair: the nearest pixels beside it in 8 directions, weighted by
// closeness. Why not the history: its texels are about 15 pixels wide, crosshair lines 1 to 6.
static float4 fill_cross(texture2d<float> src, texture2d<float> cross, float2 px, constant WarpU &u)
{
	float4 acc = 0.0;
	float wsum = 0.0;
	for (int d = 0; d < 8; d++)
		for (float dist = 1.0; dist < 65.0; dist *= 1.5) {
			float2 p = px + dirs[d] * dist;
			if (cross_cut(cross, p, u.crossAt, u.crossSide) > 0.0)
				continue;
			acc += src.sample(lin, p / u.srcSize) / dist;
			wsum += 1.0 / dist;
			break;
		}
	return wsum > 0.0 ? acc / wsum : src.sample(lin, px / u.srcSize);
}

// Rotates the newest game frame to the current camera; areas outside it come from the
// history panorama while it is young, else from blurred, stretched edge pixels. With a HUD
// mask, the newest frame's HUD is laid on top unmoved (at its own screen place, outside the
// crop zoom). With the exact mask src is the pre-HUD copy, so the world has no HUD in it;
// with the Vision mask the HUD is cut out of the world and filled like an edge.
fragment float4 ts_warp(VOut in [[stage_in]], constant WarpU &u [[buffer(0)]],
                        texture2d<float> src [[texture(0)]],
                        texture2d<float> pano [[texture(1)]],
                        texture2d<float> panoT [[texture(2)]],
                        texture2d<float> fin [[texture(3)]],
                        texture2d<float> mask [[texture(4)]],
                        texture2d<float> cross [[texture(5)]])
{
	float2 px = (in.uv - 0.5) * u.srcSize * u.crop;
	float3 ray = normalize(float3(px.x, -px.y, u.focal));
	float3 world = u.cur * ray;
	float3 fc = u.frameInv * world;
	bool front = fc.z > 1e-4;
	float2 fuv = front ? float2(fc.x, -fc.y) / fc.z * u.focal / u.srcSize + 0.5
	                   : float2(fc.x, -fc.y) * 1e4 + 0.5;
	float4 col;
	float wHist = 0.0, hole = 0.0;
	if (front && all(fuv >= 0.0) && all(fuv <= 1.0)) {
		col = src.sample(lin, fuv);
		if (u.hudMode == 2) {
			hole = smoothstep(0.25, 0.6, mask.sample(lin, fuv).r);
			if (hole > 0.0) {
				float4 h = u.history != 0 ? history_at(world, u, pano, panoT) : float4(0.0);
				float4 fill = mix(fill_hud_hole(src, mask, fuv, 1.0 / u.maskSize), float4(h.rgb, 1.0), h.a);
				col = mix(col, fill, hole);
			}
		}
		if (u.crossSide > 0.0) {
			float cut = cross_cut(cross, fuv * u.srcSize, u.crossAt, u.crossSide);
			if (cut > 0.0)
				col = mix(col, fill_cross(src, cross, fuv * u.srcSize, u), cut);
		}
	} else {
		float2 cuv = clamp(fuv, 0.0, 1.0);
		float outPx = min(length((fuv - cuv) * u.srcSize), 1e5);
		float2 texel = min(1.5 + outPx * 0.08, 12.0) / u.srcSize;
		col = 0.0;
		for (int j = -1; j <= 1; j++)
			for (int i = -1; i <= 1; i++)
				col += src.sample(lin, clamp(cuv + float2(i, j) * texel, 0.0, 1.0));
		col /= 9.0;
		if (u.history != 0) {
			float4 h = history_at(world, u, pano, panoT);
			wHist = h.a;
			col = mix(col, float4(h.rgb, 1.0), wHist);
		}
		if (u.tint != 0)
			col.rgb = mix(col.rgb, mix(float3(1.0, 0.2, 0.2), float3(0.2, 1.0, 0.2), wHist), 0.35);
	}
	if (u.tint != 0 && hole > 0.0)
		col.rgb = mix(col.rgb, float3(1.0, 0.9, 0.1), 0.35 * hole);
	if (u.hudMode != 0) {
		float m = mask.sample(lin, in.uv).r;
		col = mix(col, fin.sample(lin, in.uv), m);
		if (u.tint != 0)
			col.rgb = mix(col.rgb, float3(0.2, 0.4, 1.0), 0.35 * m);
	}
	// the crosshair's own pixels, at their own place, whatever the HUD mode
	float2 cp = in.uv * u.srcSize - u.crossAt;
	if (u.crossSide > 0.0 && all(cp >= 0.0) && all(cp < u.crossSide) && cross.read(uint2(cp)).r > 0.5) {
		col = fin.sample(lin, in.uv);
		if (u.tint != 0)
			col.rgb = mix(col.rgb, float3(1.0, 0.2, 1.0), 0.35);
	}
	col.a = 1.0;
	return col;
}

// Writes one game frame into the panorama, placed by the camera direction it was drawn at.
kernel void ts_pano(constant PanoU &u [[buffer(0)]], texture2d<float> src [[texture(0)]],
                    texture2d<float, access::write> pano [[texture(1)]],
                    texture2d<float, access::write> panoT [[texture(2)]],
                    texture2d<float> mask [[texture(3)]], texture2d<float> cross [[texture(4)]],
                    uint2 gid [[thread_position_in_grid]])
{
	if (any(gid >= u.count))
		return;
	uint px = (u.origin.x + gid.x) % uint(u.panoSize.x);
	uint py = u.origin.y + gid.y;
	if (py >= uint(u.panoSize.y))
		return;
	float yaw = ((float(px) + 0.5) / u.panoSize.x - 0.5) * 2.0 * M_PI_F;
	float pitch = (0.5 - (float(py) + 0.5) / u.panoSize.y) * M_PI_F;
	float3 w = float3(cos(pitch) * sin(yaw), sin(pitch), cos(pitch) * cos(yaw));
	float3 c = u.frameInv * w;
	if (c.z <= 1e-4)
		return;
	float2 uv = float2(c.x, -c.y) / c.z * u.focal / u.srcSize + 0.5;
	if (any(uv < 0.0) || any(uv > 1.0))
		return;
	if (u.useMask != 0 && mask.sample(lin, uv).r > 0.25)
		return;
	// four taps a quarter panorama texel apart, so the denser frame does not alias
	float2 foot = (2.0 * M_PI_F / u.panoSize.x) * u.focal / u.srcSize * 0.25;
	if (u.crossSide > 0.0)
		for (int i = 0; i < 4; i++) {
			float2 tap = uv + float2(i & 1 ? foot.x : -foot.x, i & 2 ? foot.y : -foot.y);
			if (cross_cut(cross, tap * u.srcSize, u.crossAt, u.crossSide) > 0.0)
				return;
		}
	float4 col = src.sample(lin, uv + float2(-foot.x, -foot.y)) + src.sample(lin, uv + float2(foot.x, -foot.y)) +
	             src.sample(lin, uv + float2(-foot.x, foot.y)) + src.sample(lin, uv + float2(foot.x, foot.y));
	pano.write(float4(col.rgb * 0.25, 1.0), uint2(px, py));
	panoT.write(float4(u.time), uint2(px, py));
}

// Exact HUD mask at half size: 1 where the final frame differs from the pre-HUD copy in
// any of the 4x4 full-size pixels around it (a one-pixel dilation), by more than 2/255.
kernel void ts_hud_exact(texture2d<float> pre [[texture(0)]], texture2d<float> fin [[texture(1)]],
                         texture2d<float, access::write> out [[texture(2)]], uint2 gid [[thread_position_in_grid]])
{
	if (gid.x >= out.get_width() || gid.y >= out.get_height())
		return;
	int2 base = int2(gid) * 2 - 1;
	int2 lim = int2(pre.get_width(), pre.get_height()) - 1;
	float m = 0.0;
	for (int j = 0; j < 4; j++)
		for (int i = 0; i < 4; i++) {
			uint2 p = uint2(clamp(base + int2(i, j), int2(0), lim));
			float3 d = abs(fin.read(p).rgb - pre.read(p).rgb);
			m = max(m, max(d.r, max(d.g, d.b)));
		}
	out.write(float4(m > 0.008 ? 1.0 : 0.0), gid);
}

// Share of each grid cell where the final frame differs from the pre-HUD copy (64 samples),
// to compare the Vision mask with the exact one.
kernel void ts_hud_grid(texture2d<float> pre [[texture(0)]], texture2d<float> fin [[texture(1)]],
                        device float *out [[buffer(0)]], constant uint2 &gs [[buffer(1)]],
                        uint2 gid [[thread_position_in_grid]])
{
	if (any(gid >= gs))
		return;
	float2 cell = float2(pre.get_width(), pre.get_height()) / float2(gs);
	int hits = 0;
	for (int j = 0; j < 8; j++)
		for (int i = 0; i < 8; i++) {
			uint2 p = uint2((float2(gid) + (float2(i, j) + 0.5) / 8.0) * cell);
			float3 d = abs(fin.read(p).rgb - pre.read(p).rgb);
			hits += max(d.r, max(d.g, d.b)) > 0.008 ? 1 : 0;
		}
	out[gid.y * gs.x + gid.x] = float(hits) / 64.0;
}

// Downscale (2x2 bilinear taps per pixel) into a BGRA8 picture for Vision.
kernel void ts_down(texture2d<float> src [[texture(0)]], texture2d<float, access::write> dst [[texture(1)]],
                    uint2 gid [[thread_position_in_grid]])
{
	if (gid.x >= dst.get_width() || gid.y >= dst.get_height())
		return;
	float2 size = float2(dst.get_width(), dst.get_height());
	float4 c = 0.0;
	for (int j = 0; j < 2; j++)
		for (int i = 0; i < 2; i++)
			c += src.sample(lin, (float2(gid) + (float2(i, j) + 0.5) / 2.0) / size);
	dst.write(float4(clamp(c.rgb / 4.0, 0.0, 1.0), 1.0), gid);
}

kernel void ts_clear(texture2d<float, access::write> panoT [[texture(0)]], uint2 gid [[thread_position_in_grid]])
{
	if (gid.x < panoT.get_width() && gid.y < panoT.get_height())
		panoT.write(float4(0.0), gid);
}

// Box-averaged luminance of the frame for motion matching on the CPU.
kernel void ts_lum(texture2d<float> src [[texture(0)]], device float *out [[buffer(0)]],
                   constant uint2 &size [[buffer(1)]], uint2 gid [[thread_position_in_grid]])
{
	if (any(gid >= size))
		return;
	float2 cell = 1.0 / float2(size);
	float acc = 0.0;
	for (int j = 0; j < 4; j++)
		for (int i = 0; i < 4; i++) {
			float2 uv = (float2(gid) + (float2(i, j) + 0.5) / 4.0) * cell;
			acc += dot(src.sample(lin, uv).rgb, float3(0.299, 0.587, 0.114));
		}
	out[gid.y * size.x + gid.x] = acc / 16.0;
}
)MSL";

// Uniform layouts; simd types match MSL's float3x3 (three 16-byte columns) and float2.
typedef struct {
	simd_float3x3 cur;
	simd_float3x3 frame_inv;
	simd_float2 src_size;
	simd_float2 pano_size;
	float focal, crop, now, max_age, fade_start;
	uint32_t history, tint, hud_mode;
	simd_float2 mask_size;
	simd_float2 cross_at;
	float cross_side;
} warp_uniforms;

typedef struct {
	simd_float3x3 frame_inv;
	simd_float2 src_size;
	simd_float2 pano_size;
	simd_uint2 origin;
	simd_uint2 count;
	float focal, time;
	uint32_t use_mask;
	float cross_side;
	simd_float2 cross_at;
} pano_uniforms;

static atomic_int gpu_ready;
id<MTLLibrary> ts_library;
static id<MTLComputePipelineState> lum_pipe, pano_pipe, clear_pipe, exact_pipe;
// Exact HUD mask of the last processed frame with a pre-HUD copy. Under frame_lock: the
// processing queue replaces it when the size changes while the display tick reads it.
// [Claude Opus 5.6, 2026-12-23]
static id<MTLTexture> hud_exact;
static atomic_int hud_used;               // what the last refresh used: 0 none, 1 exact, 2 Vision
static id<MTLBuffer> lum_buffer;
static id<MTLTexture> pano_tex, pano_time;

// Compute pipeline from the compiled shader library, logged when it fails. [Claude Opus 5.5, 2026-12-22]
static id<MTLComputePipelineState> compute_pipe(NSString *name)
{
	NSError *err = nil;
	id<MTLComputePipelineState> p =
		[ts_device newComputePipelineStateWithFunction:[ts_library newFunctionWithName:name] error:&err];
	if (p == nil)
		ts_log("pipeline %s failed: %s", name.UTF8String, err.localizedDescription.UTF8String);
	return p;
}

// Compiles the shaders and makes the history panorama, once, on the processing queue.
// Why there: compiling takes tens of milliseconds and must not stall the game's present
// thread. [Claude Opus 5.5, 2026-12-22]
static int setup_gpu(void)
{
	NSError *err = nil;
	ts_library = [ts_device newLibraryWithSource:shader_source options:nil error:&err];
	if (ts_library == nil) {
		ts_log("shader compile failed: %s", err.localizedDescription.UTF8String);
		return 0;
	}
	lum_pipe = compute_pipe(@"ts_lum");
	pano_pipe = compute_pipe(@"ts_pano");
	clear_pipe = compute_pipe(@"ts_clear");
	exact_pipe = compute_pipe(@"ts_hud_exact");
	lum_buffer = [ts_device newBufferWithLength:LW * LH * sizeof(float) options:MTLResourceStorageModeShared];

	NSUInteger pw = (NSUInteger)(360 * TS_PANO_PPD), ph = (NSUInteger)(180 * TS_PANO_PPD);
	MTLTextureDescriptor *d = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatRGBA16Float
	                                                                            width:pw
	                                                                           height:ph
	                                                                        mipmapped:NO];
	d.usage = MTLTextureUsageShaderRead | MTLTextureUsageShaderWrite;
	d.storageMode = MTLStorageModePrivate;
	pano_tex = [ts_device newTextureWithDescriptor:d];
	d.pixelFormat = MTLPixelFormatR32Float;
	pano_time = [ts_device newTextureWithDescriptor:d];
	if (!lum_pipe || !pano_pipe || !clear_pipe || !exact_pipe || !pano_tex || !pano_time)
		return 0;

	id<MTLCommandBuffer> cb = [ts_queue commandBuffer];
	id<MTLComputeCommandEncoder> enc = [cb computeCommandEncoder];
	[enc setComputePipelineState:clear_pipe];
	[enc setTexture:pano_time atIndex:0];
	[enc dispatchThreads:MTLSizeMake(pw, ph, 1) threadsPerThreadgroup:MTLSizeMake(16, 16, 1)];
	[enc endEncoding];
	[cb commit];
	[cb waitUntilCompleted];
	ts_log("GPU set up: history %lux%lu", (unsigned long)pw, (unsigned long)ph);
	return 1;
}

// Camera to world rotation: yaw about world up, then pitch about the camera's right axis.
// x right, y up, z forward; positive yaw turns right, positive pitch looks up.
// [Claude Opus 5.5, 2026-12-22]
simd_float3x3 ts_cam_rot(double yaw, double pitch)
{
	float cy = (float)cos(yaw), sy = (float)sin(yaw), cp = (float)cos(pitch), sp = (float)sin(pitch);
	simd_float3x3 ry = simd_matrix(simd_make_float3(cy, 0, -sy), simd_make_float3(0, 1, 0),
	                               simd_make_float3(sy, 0, cy));
	simd_float3x3 rx = simd_matrix(simd_make_float3(1, 0, 0), simd_make_float3(0, cp, -sp),
	                               simd_make_float3(0, sp, cp));
	return simd_mul(ry, rx);
}

#pragma mark - Learning gain, field of view and latency

// Learning works in "normalised" picture units where half the frame width is 1, so it
// does not care about resolution. A yaw turn d moves the centre by tan(d)/tan(hfov/2);
// comparing that with mouse counts gives the gain. The field of view is the one whose
// exact rotation of the previous frame best matches the new frame (see rotation_err).
// Latency (input sample to present) is picked from 121 candidates by the best linear fit.
// [Claude Opus 5.5, 2026-12-22]
static float lum_prev[LW * LH], lum_cur[LW * LH], coarse_prev[CW * CH], coarse_cur[CW * CH];
static double lum_prev_t;
static int have_prev;

static struct {
	double sxx[TS_LAT_N], sxy[TS_LAT_N], syy[TS_LAT_N];
	double txx[TS_LAT_N], txy[TS_LAT_N], tyy[TS_LAT_N];
	double nx, ny;
	double fov_err[TS_FOV_N], fov_n;
	double kx, ky;
	double cx, cy;          // mean squared normalised x (y) over the centre band
	int lat_index, active_x, active_y;
} L;

typedef ts_shift shift;

// Quarter-size luminance for the coarse search (4x4 box). [Claude Opus 5.5, 2026-12-22]
static void make_coarse(const float *src, float *dst)
{
	for (int y = 0; y < CH; y++)
		for (int x = 0; x < CW; x++) {
			float s = 0;
			for (int j = 0; j < 4; j++)
				for (int i = 0; i < 4; i++)
					s += src[(y * 4 + j) * LW + x * 4 + i];
			dst[y * CW + x] = s / 16;
		}
}

// Mean absolute difference between cur and prev moved by (sx, sy); INFINITY when less than
// half the region overlaps. [Claude Opus 5.5, 2026-12-22]
static double region_err(const float *cur, const float *prev, int w, int h, int x0, int x1, int y0, int y1,
                         int sx, int sy)
{
	double sum = 0;
	int n = 0, total = 0;
	for (int y = y0; y < y1; y++)
		for (int x = x0; x < x1; x++) {
			total++;
			int px = x - sx, py = y - sy;
			if (px < 0 || py < 0 || px >= w || py >= h)
				continue;
			sum += fabsf(cur[y * w + x] - prev[py * w + px]);
			n++;
		}
	return n * 2 < total ? INFINITY : sum / n;
}

// How far the picture in a region moved since the last frame, in luminance pixels.
// Coarse 2D search at quarter size (+-12 x +-8, about 19% of the width per frame), then
// +-4 at full size, then a parabola for the sub-pixel part. Refuses flat regions and
// matches that are not clearly better than average. [Claude Opus 5.5, 2026-12-22]
static shift match_region(int x0, int x1, int y0, int y1)
{
	shift r = {0, 0, 0};
	double mean = 0, dev = 0;
	int n = (x1 - x0) * (y1 - y0);
	for (int y = y0; y < y1; y++)
		for (int x = x0; x < x1; x++)
			mean += lum_cur[y * LW + x];
	mean /= n;
	for (int y = y0; y < y1; y++)
		for (int x = x0; x < x1; x++)
			dev += fabs(lum_cur[y * LW + x] - mean);
	if (dev / n < 0.01)
		return r;

	double best = INFINITY, sum = 0;
	int count = 0, bx = 0, by = 0;
	for (int sy = -8; sy <= 8; sy++)
		for (int sx = -12; sx <= 12; sx++) {
			double e = region_err(coarse_cur, coarse_prev, CW, CH, x0 / 4, x1 / 4, y0 / 4, y1 / 4, sx, sy);
			if (!isfinite(e))
				continue;
			sum += e;
			count++;
			if (e < best) {
				best = e;
				bx = sx;
				by = sy;
			}
		}
	if (count == 0 || best > 0.6 * (sum / count))
		return r;

	double fe[9][9];
	int fx = 0, fy = 0;
	best = INFINITY;
	for (int j = -4; j <= 4; j++)
		for (int i = -4; i <= 4; i++) {
			double e = region_err(lum_cur, lum_prev, LW, LH, x0, x1, y0, y1, 4 * bx + i, 4 * by + j);
			fe[j + 4][i + 4] = e;
			if (e < best) {
				best = e;
				fx = i;
				fy = j;
			}
		}
	if (!isfinite(best))
		return r;
	double ox = 0, oy = 0;
	int ii = fx + 4, jj = fy + 4;
	if (ii > 0 && ii < 8 && isfinite(fe[jj][ii - 1]) && isfinite(fe[jj][ii + 1])) {
		double den = fe[jj][ii - 1] - 2 * fe[jj][ii] + fe[jj][ii + 1];
		if (den > 1e-9)
			ox = 0.5 * (fe[jj][ii - 1] - fe[jj][ii + 1]) / den;
	}
	if (jj > 0 && jj < 8 && isfinite(fe[jj - 1][ii]) && isfinite(fe[jj + 1][ii])) {
		double den = fe[jj - 1][ii] - 2 * fe[jj][ii] + fe[jj + 1][ii];
		if (den > 1e-9)
			oy = 0.5 * (fe[jj - 1][ii] - fe[jj + 1][ii]) / den;
	}
	r.dx = 4 * bx + fx + ox;
	r.dy = 4 * by + fy + oy;
	r.ok = 1;
	return r;
}

// Like region_err() for the centre band, from every other pixel both ways: a quarter of the
// work, because this runs 200 times per game frame. [Claude Opus 5.6, 2026-12-24]
static double band_err(const float *now, const float *old, int sx, int sy)
{
	if (102 - sx < 0 || 154 - sx > LW || 36 - sy < 0 || 108 - sy > LH)
		return INFINITY;
	float sum = 0;
	for (int y = 36; y < 108; y += 2)
		for (int x = 102; x < 154; x += 2)
			sum += fabsf(now[y * LW + x] - old[(y - sy) * LW + x - sx]);
	return sum / (36 * 26);
}

// Measures the motion since an older picture again, within 2 luminance pixels of the given
// one, and corrects it. Why: adding up the motion from frame to frame adds up the errors as
// well, and the crosshair detector needs a pixel or two over eight pictures. Returns 0 and
// changes nothing where the picture gives no clear answer. [Claude Opus 5.6, 2026-12-24]
int ts_lum_refine(const float *old, const float *now, double *dx, double *dy)
{
	int bx = (int)lround(*dx), by = (int)lround(*dy), ix = 0, iy = 0;
	double e[5][5], best = INFINITY, sum = 0;
	for (int j = 0; j < 5; j++)
		for (int i = 0; i < 5; i++) {
			e[j][i] = band_err(now, old, bx + i - 2, by + j - 2);
			sum += e[j][i];
			if (e[j][i] < best) {
				best = e[j][i];
				ix = i;
				iy = j;
			}
		}
	if (!isfinite(sum) || best > 0.8 * sum / 25 || sum / 25 < 0.004 || ix == 0 || ix == 4 || iy == 0 || iy == 4)
		return 0;
	double cx = e[iy][ix - 1] - 2 * best + e[iy][ix + 1], cy = e[iy - 1][ix] - 2 * best + e[iy + 1][ix];
	*dx = bx + ix - 2 + (cx > 1e-9 ? 0.5 * (e[iy][ix - 1] - e[iy][ix + 1]) / cx : 0);
	*dy = by + iy - 2 + (cy > 1e-9 ? 0.5 * (e[iy - 1][ix] - e[iy + 1][ix]) / cy : 0);
	return 1;
}

// Mean absolute difference between the new frame and the previous frame rotated by a world
// yaw dyaw while the pitch went from pitch_a to pitch_b, for t = tan(hfov/2), sampled on
// every other luminance pixel. The pitches matter: a yaw about world up seen from a
// pitched camera is a smaller camera yaw plus a roll.
// Why not compare shifts at the edges with the centre (the first try): block matching
// locks onto the inner end of an edge region where content moves outward and is
// magnified, which biased the field of view 7-12 degrees low in the test app.
// [Claude Opus 5.5, 2026-12-22]
static double rotation_err(double t, double dyaw, double pitch_a, double pitch_b, double aspect)
{
	// previous camera <- current camera: Rx(-pitch_a) * Ry(dyaw) * Rx(pitch_b)
	simd_float3x3 rel = simd_mul(simd_transpose(ts_cam_rot(0, pitch_a)), ts_cam_rot(dyaw, pitch_b));
	double sum = 0;
	int n = 0;
	for (int y = 8; y < LH - 8; y += 2)
		for (int x = 8; x < LW - 8; x += 2) {
			simd_float3 r = {(float)(((x + 0.5) / LW - 0.5) * 2 * t),
			                 (float)(-((y + 0.5) / LH - 0.5) * 2 * aspect * t), 1};
			simd_float3 q = simd_mul(rel, r);
			if (q.z <= 1e-3)
				continue;
			double fx = (q.x / q.z / t / 2 + 0.5) * LW - 0.5;
			double fy = (-q.y / q.z / t / (2 * aspect) + 0.5) * LH - 0.5;
			if (fx < 0 || fy < 0 || fx >= LW - 1 || fy >= LH - 1)
				continue;
			int ix = (int)fx, iy = (int)fy;
			double ax = fx - ix, wy = fy - iy;
			const float *p = &lum_prev[iy * LW + ix];
			double v = (p[0] * (1 - ax) + p[1] * ax) * (1 - wy) + (p[LW] * (1 - ax) + p[LW + 1] * ax) * wy;
			sum += fabs(lum_cur[y * LW + x] - v);
			n++;
		}
	return n > 1000 ? sum / n : 1.0;
}

// Turns the accumulated fits into the published model, applying manual overrides.
// [Claude Opus 5.5, 2026-12-22]
static void publish_model(void)
{
	// Latency: the best fit, but only replacing the current one when clearly better (3%).
	// Why: on smooth turns neighbouring latencies fit almost equally and the pick hopped
	// between 4 and 24 ms, each hop moving the warp by up to 3 degrees. [Claude Opus 5.5, 2026-12-22]
	double res[TS_LAT_N];
	int best = L.lat_index;
	for (int k = 0; k < TS_LAT_N; k++) {
		res[k] = 0;
		if (L.sxx[k] > 0)
			res[k] += L.syy[k] - L.sxy[k] * L.sxy[k] / L.sxx[k];
		if (L.txx[k] > 0)
			res[k] += L.tyy[k] - L.txy[k] * L.txy[k] / L.txx[k];
	}
	int argmin = 0;
	for (int k = 1; k < TS_LAT_N; k++)
		if (res[k] < res[argmin])
			argmin = k;
	if (res[argmin] < 0.97 * res[best])
		best = argmin;
	if (ov_latency >= 0)
		best = (int)fmin(TS_LAT_N - 1, round(ov_latency / TS_LAT_STEP));
	L.lat_index = best;

	double r2x = 0, r2y = 0;
	L.kx = L.sxx[best] > 0 ? L.sxy[best] / L.sxx[best] : 0;
	L.ky = L.txx[best] > 0 ? L.txy[best] / L.txx[best] : 0;
	if (L.sxx[best] > 0 && L.syy[best] > 0)
		r2x = L.sxy[best] * L.sxy[best] / (L.sxx[best] * L.syy[best]);
	if (L.txx[best] > 0 && L.tyy[best] > 0)
		r2y = L.txy[best] * L.txy[best] / (L.txx[best] * L.tyy[best]);
	L.active_x = L.nx >= 8 && r2x > 0.85;
	L.active_y = L.ny >= 8 && r2y > 0.85;

	double hfov = M_PI / 2;
	if (L.fov_n >= 20) {
		int bi = 0;
		for (int i = 1; i < TS_FOV_N; i++)
			if (L.fov_err[i] < L.fov_err[bi])
				bi = i;
		hfov = (TS_FOV_MIN + bi) * M_PI / 180;
	}
	if (ov_hfov > 0)
		hfov = ov_hfov * M_PI / 180;
	double t = tan(hfov / 2);

	// the centre band's mean shift is (1 + c t^2) d / t for a turn d (see band_turn)
	ts_model m = {
		.gx = L.active_x ? L.kx * t / (1 + L.cx * t * t) : 0,
		.gy = L.active_y ? L.ky * t / (1 + L.cy * t * t) : 0,
		.hfov = hfov,
		.latency = best * TS_LAT_STEP,
	};
	if (ov_gain_x > -1e8)
		m.gx = ov_gain_x * M_PI / 180;
	if (ov_gain_y > -1e8)
		m.gy = ov_gain_y * M_PI / 180;
	m.active = m.gx != 0 || m.gy != 0;

	os_unfair_lock_lock(&model_lock);
	model = m;
	os_unfair_lock_unlock(&model_lock);
}

// Mean squared normalised coordinate over band pixels lo..hi-1 of n; scale is the
// aspect ratio for rows. Why: a turn d moves a point at x by about (1 + x^2 t^2) d / t,
// so the band's average shift reads (1 + mean(x^2) t^2) d / t: about 1% more than the
// centre's at 90 degrees for the 20% band, 5% for the 40% band tried first.
// [Claude Opus 5.5, 2026-12-22]
static double band_mean_sq(int lo, int hi, int n, double scale)
{
	double s = 0;
	for (int i = lo; i < hi; i++) {
		double x = ((i + 0.5) / n - 0.5) * 2 * scale;
		s += x * x;
	}
	return s / (hi - lo);
}

// Learns from one pair of consecutive frames. Also the menu gate: when the model is sure
// the mouse should have turned the picture and it did not (a cursor menu, a map), the warp
// holds still for 300 ms. [Claude Opus 5.5, 2026-12-22]
static void learn_pair(shift sc, double ta, double tb, NSUInteger src_w, NSUInteger src_h)
{
	if (!sc.ok)
		return;

	double half = src_w / 2.0;
	L.cx = band_mean_sq(102, 154, LW, 1);
	L.cy = band_mean_sq(36, 108, LH, (double)src_h / src_w);
	double ux = 2.0 / LW;                          // luminance px -> normalised, horizontal
	double uy = (double)src_h / LH / half;         // luminance px -> normalised, vertical
	double u = -sc.dx * ux, v = sc.dy * uy;

	// Pitch of both frames from the integrated mouse; skip steep views, where the
	// unknown pitch zero matters most. [Claude Opus 5.5, 2026-12-22]
	double lat = L.lat_index * TS_LAT_STEP;
	double pb = ts_mouse_at(tb - lat).pitch;
	if (fabs(pb) > M_PI / 3)
		return;
	double cos_b = cos(pb);

	double dmx[TS_LAT_N], dmy[TS_LAT_N];
	for (int k = 0; k < TS_LAT_N; k++) {
		mouse_sample a = ts_mouse_at(ta - k * TS_LAT_STEP), b = ts_mouse_at(tb - k * TS_LAT_STEP);
		dmx[k] = b.mx - a.mx;
		dmy[k] = b.my - a.my;
	}

	if (L.active_x || L.active_y) {
		double px = L.active_x ? L.kx * cos_b * dmx[L.lat_index] : 0;
		double py = L.active_y ? L.ky * dmy[L.lat_index] : 0;
		double pred = hypot(px, py), seen = hypot(L.active_x ? u : 0, L.active_y ? v : 0);
		if (pred > 0.015 && seen < 0.25 * pred) {
			hold_until = tb + 0.3;
			atomic_fetch_add(&holds, 1);
			return;
		}
		if (hypot(u - px, v - py) > fmax(0.03, 0.5 * pred))
			return;
	}

	// An axis forgets only while it is in use. Why: after 20 s of turning left and right
	// only, the pitch fit had decayed away and pitch warping switched itself off.
	// [Claude Opus 5.5, 2026-12-22]
	int moved_x = fabs(u) > 0.004 || fabs(dmx[L.lat_index]) > 2;
	int moved_y = fabs(v) > 0.004 || fabs(dmy[L.lat_index]) > 2;
	for (int k = 0; k < TS_LAT_N; k++) {
		if (moved_x) {
			L.sxx[k] = TS_DECAY * L.sxx[k] + dmx[k] * dmx[k];
			L.sxy[k] = TS_DECAY * L.sxy[k] + dmx[k] * u / cos_b;
			L.syy[k] = TS_DECAY * L.syy[k] + u * u / (cos_b * cos_b);
		}
		if (moved_y) {
			L.txx[k] = TS_DECAY * L.txx[k] + dmy[k] * dmy[k];
			L.txy[k] = TS_DECAY * L.txy[k] + dmy[k] * v;
			L.tyy[k] = TS_DECAY * L.tyy[k] + v * v;
		}
	}
	if (moved_x)
		L.nx = TS_DECAY * L.nx + (fabs(u) > 0.004);
	if (moved_y)
		L.ny = TS_DECAY * L.ny + (fabs(v) > 0.004);
	if (debug_file)
		fprintf(debug_file, "P %.6f %.6f %.6f %.6f\n", ta, tb, u, v);

	if (fabs(u) > 0.02 && fabs(v) < 0.3 * fabs(u)) {
		double aspect = (double)src_h / src_w;
		for (int i = 0; i < TS_FOV_N; i++) {
			double t = tan((TS_FOV_MIN + i) * M_PI / 360);
			double dyaw = atan(u * t / (1 + L.cx * t * t)) / cos_b;
			double dpitch = atan(v * t / (1 + L.cy * t * t));
			L.fov_err[i] = TS_DECAY * L.fov_err[i] + rotation_err(t, dyaw, pb - dpitch, pb, aspect);
		}
		L.fov_n = TS_DECAY * L.fov_n + 1;
	}
	publish_model();
}

#pragma mark - Per game frame work

// Writes a frame into the history panorama with the camera direction it was drawn at, from
// the HUD-free picture or skipping the Vision mask, and without the crosshair.
// [Claude Opus 5.6, 2026-12-24]
static void write_history(id<MTLCommandBuffer> cb, id<MTLTexture> world, id<MTLTexture> vmask, ts_model m, double t)
{
	mouse_sample s = ts_mouse_at(t - m.latency);
	double w = world.width, h = world.height;
	double focal = (w / 2) / tan(m.hfov / 2);
	double hf = atan(w / 2 / focal), diag = atan(hypot(w, h) / 2 / focal);
	double lo = fmax(s.pitch - diag, -M_PI / 2), hi = fmin(s.pitch + diag, M_PI / 2);
	double edge = fmax(fabs(lo), fabs(hi));
	double yh = edge > 80 * M_PI / 180 ? M_PI : fmin(M_PI, hf / cos(edge) + 2 * M_PI / 180);
	double ppd = TS_PANO_PPD * 180 / M_PI;  // texels per radian
	double pw = pano_tex.width, ph = pano_tex.height;
	long ox = (long)floor((s.yaw - yh + M_PI) * ppd);
	ox = ((ox % (long)pw) + (long)pw) % (long)pw;
	pano_uniforms pu = {
		.frame_inv = simd_transpose(ts_cam_rot(s.yaw, s.pitch)),
		.src_size = {(float)w, (float)h},
		.pano_size = {(float)pw, (float)ph},
		.origin = {(uint32_t)ox, (uint32_t)fmax(0, floor((M_PI / 2 - hi) * ppd))},
		.count = {(uint32_t)fmin(pw, ceil(2 * yh * ppd) + 1), (uint32_t)ceil((hi - lo) * ppd) + 1},
		.focal = (float)focal,
		.time = (float)(t - ts_t0),
	};
	pu.use_mask = vmask != nil;
	ts_cross_mask cross = ts_cross_get();
	pu.cross_side = cross.tex ? (float)cross.side : 0;
	pu.cross_at = simd_make_float2((float)cross.x, (float)cross.y);
	id<MTLComputeCommandEncoder> enc = [cb computeCommandEncoder];
	[enc setComputePipelineState:pano_pipe];
	[enc setBytes:&pu length:sizeof pu atIndex:0];
	[enc setTexture:world atIndex:0];
	[enc setTexture:pano_tex atIndex:1];
	[enc setTexture:pano_time atIndex:2];
	[enc setTexture:vmask ?: world atIndex:3];
	[enc setTexture:cross.tex ?: world atIndex:4];
	[enc dispatchThreads:MTLSizeMake(pu.count.x, pu.count.y, 1) threadsPerThreadgroup:MTLSizeMake(16, 16, 1)];
	[enc endEncoding];
}

// Per game frame, on our own queue: luminance for learning, the exact HUD mask when there
// is a pre-HUD copy, and the Vision intake; then, once the luminance has shown how far the
// picture moved, the crosshair detector and the history. Why two command buffers: the
// detector needs that motion, and the history must not take in the crosshair.
// [Claude Opus 5.6, 2026-12-24]
static void process_frame(id<MTLTexture> tex, id<MTLTexture> pre, double t)
{
	static int setup_state;
	if (setup_state == 0)
		setup_state = setup_gpu() ? 1 : -1;
	if (setup_state < 0)
		return;
	atomic_store(&gpu_ready, 1);

	id<MTLTexture> world = pre ?: tex;
	id<MTLTexture> vmask = pre == nil && atomic_load(&ts_hud_mode) != 0 ? ts_vision_mask() : nil;
	id<MTLCommandBuffer> cb = [ts_queue commandBuffer];
	id<MTLComputeCommandEncoder> enc = [cb computeCommandEncoder];
	simd_uint2 lsize = {LW, LH};
	[enc setComputePipelineState:lum_pipe];
	[enc setTexture:world atIndex:0];
	[enc setBuffer:lum_buffer offset:0 atIndex:0];
	[enc setBytes:&lsize length:sizeof lsize atIndex:1];
	[enc dispatchThreads:MTLSizeMake(LW, LH, 1) threadsPerThreadgroup:MTLSizeMake(16, 16, 1)];

	if (pre != nil) {
		NSUInteger mw = (tex.width + 1) / 2, mh = (tex.height + 1) / 2;
		os_unfair_lock_lock(&frame_lock);
		id<MTLTexture> exact = hud_exact;
		os_unfair_lock_unlock(&frame_lock);
		if (exact == nil || exact.width != mw || exact.height != mh) {
			MTLTextureDescriptor *d = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatR8Unorm
			                                                                            width:mw
			                                                                           height:mh
			                                                                        mipmapped:NO];
			d.usage = MTLTextureUsageShaderRead | MTLTextureUsageShaderWrite;
			d.storageMode = MTLStorageModePrivate;
			exact = [ts_device newTextureWithDescriptor:d];
			os_unfair_lock_lock(&frame_lock);
			hud_exact = exact;
			os_unfair_lock_unlock(&frame_lock);
		}
		[enc setComputePipelineState:exact_pipe];
		[enc setTexture:pre atIndex:0];
		[enc setTexture:tex atIndex:1];
		[enc setTexture:exact atIndex:2];
		[enc dispatchThreads:MTLSizeMake(mw, mh, 1) threadsPerThreadgroup:MTLSizeMake(16, 16, 1)];
	}
	[enc endEncoding];
	ts_vision_frame(cb, tex, pre, t);
	[cb commit];
	[cb waitUntilCompleted];
	ts_vision_after_frame();

	double gpu = (cb.GPUEndTime - cb.GPUStartTime) * 1000;
	double c0 = ts_now();
	memcpy(lum_cur, lum_buffer.contents, sizeof lum_cur);
	make_coarse(lum_cur, coarse_cur);
	// the centre band, 20% of the width across the middle half of the height; narrow so the
	// shift barely varies across it (a 40% band read gains 3-5% off) [Claude Opus 5.5, 2026-12-22]
	shift moved = {0, 0, 0};
	if (have_prev && t > lum_prev_t)
		moved = match_region(102, 154, 36, 108);
	if (have_prev && t - lum_prev_t < 0.2 && t > lum_prev_t)
		learn_pair(moved, lum_prev_t, t, tex.width, tex.height);
	memcpy(lum_prev, lum_cur, sizeof lum_prev);
	memcpy(coarse_prev, coarse_cur, sizeof coarse_prev);
	lum_prev_t = t;
	have_prev = 1;
	ts_model m = ts_model_get();
	int find = atomic_load(&ts_cross_on), keep = atomic_load(&ts_history) && m.active && t >= hold_until && ts_cross_ready();
	id<MTLCommandBuffer> second = find || keep ? [ts_queue commandBuffer] : nil;
	if (find)
		ts_cross_frame(second, world, lum_cur, moved, t);
	double cpu = (ts_now() - c0) * 1000;
	if (keep)
		write_history(second, world, vmask, m, t);
	if (second != nil) {
		[second commit];
		[second waitUntilCompleted];
		gpu += (second.GPUEndTime - second.GPUStartTime) * 1000;
	}
	if (find)
		ts_cross_after_frame();
	last_gpu_ms = gpu;
	last_cpu_ms = cpu;
	atomic_fetch_add(&frames_processed, 1);

	os_unfair_lock_lock(&stats_lock);
	acc.proc_n++;
	acc.proc_ms += gpu;
	acc.proc_max = fmax(acc.proc_max, gpu);
	acc.learn_ms += cpu;
	os_unfair_lock_unlock(&stats_lock);
}

#pragma mark - The warp layer, paced by the display

static CAMetalLayer *warp_layer;
static CADisplayLink *display_link;
static __weak NSView *link_view;
static id<MTLRenderPipelineState> warp_pipe;
static MTLPixelFormat warp_pipe_format;
static char *snapshot_path;
static os_unfair_lock snapshot_lock = OS_UNFAIR_LOCK_INIT;

// Display link target; CADisplayLink needs an object and a selector. [Claude Opus 5.5, 2026-12-22]
@interface TSTicker : NSObject
- (void)tick:(CADisplayLink *)link;
@end

static TSTicker *ticker;

// The view that owns a layer, searching up the layer tree. [Claude Opus 5.5, 2026-12-22]
static NSView *view_for_layer(CALayer *layer)
{
	for (CALayer *l = layer; l != nil; l = l.superlayer)
		if ([(id)l.delegate isKindOfClass:[NSView class]])
			return (NSView *)l.delegate;
	return nil;
}

// Display link on the game's view, so it follows the window to its screen; the main
// screen when the layer has no view. Asks for the screen's full rate (120 Hz on ProMotion).
// [Claude Opus 5.5, 2026-12-22]
static void make_display_link(CAMetalLayer *layer)
{
	NSView *view = view_for_layer(layer);
	if (display_link != nil && view == link_view)
		return;
	[display_link invalidate];
	link_view = view;
	display_link = view ? [view displayLinkWithTarget:ticker selector:@selector(tick:)]
	                    : [NSScreen.mainScreen displayLinkWithTarget:ticker selector:@selector(tick:)];
	float hz = (float)(view.window.screen ?: NSScreen.mainScreen).maximumFramesPerSecond;
	display_link.preferredFrameRateRange = CAFrameRateRangeMake(30, hz, hz);
	[display_link addToRunLoop:NSRunLoop.mainRunLoop forMode:NSRunLoopCommonModes];
	ts_log("display link on %s, up to %.0f Hz", view ? "the game view" : "the main screen", hz);

	// Display links do not tick while the display sleeps; say so instead of failing quietly.
	// [Claude Opus 5.5, 2026-12-22]
	dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 2 * NSEC_PER_SEC), dispatch_get_main_queue(), ^{
		if (stats_since == 0)
			ts_log("display link has not ticked in 2 s (display asleep?), the warp is not drawing");
	});
}

// Puts our layer on top of the game's layer as a sublayer. Why a sublayer: it moves and
// resizes with the game's window for free, and is composited above the game's own picture,
// which keeps being presented underneath. [Claude Opus 5.5, 2026-12-22]
static void attach_to_layer(CAMetalLayer *layer)
{
	if (layer == nil || layer == game_layer)
		return;
	game_layer = layer;
	[CATransaction begin];
	[CATransaction setDisableActions:YES];
	if (warp_layer == nil) {
		warp_layer = [CAMetalLayer layer];
		warp_layer.device = ts_device;
		warp_layer.framebufferOnly = NO;
		warp_layer.opaque = YES;
		warp_layer.maximumDrawableCount = 3;
		warp_layer.allowsNextDrawableTimeout = YES;
		warp_layer.name = @"turn_smoothing";
		atomic_store(&warp_layer_id, (uintptr_t)(__bridge void *)warp_layer);
	}
	[warp_layer removeFromSuperlayer];
	[layer addSublayer:warp_layer];
	[CATransaction commit];
	make_display_link(layer);
	ts_log("attached to the game layer (%.0fx%.0f)", layer.drawableSize.width, layer.drawableSize.height);
}

// Keeps our layer the same size, format and colour space as the game's. [Claude Opus 5.5, 2026-12-22]
static void match_game_layer(CAMetalLayer *game)
{
	[CATransaction begin];
	[CATransaction setDisableActions:YES];
	if (!CGRectEqualToRect(warp_layer.frame, game.bounds))
		warp_layer.frame = game.bounds;
	if (warp_layer.contentsScale != game.contentsScale)
		warp_layer.contentsScale = game.contentsScale;
	if (!CGSizeEqualToSize(warp_layer.drawableSize, game.drawableSize))
		warp_layer.drawableSize = game.drawableSize;
	if (warp_layer.pixelFormat != game.pixelFormat)
		warp_layer.pixelFormat = game.pixelFormat;
	if (warp_layer.colorspace != game.colorspace)
		warp_layer.colorspace = game.colorspace;
	if (warp_layer.wantsExtendedDynamicRangeContent != game.wantsExtendedDynamicRangeContent)
		warp_layer.wantsExtendedDynamicRangeContent = game.wantsExtendedDynamicRangeContent;
	[CATransaction commit];
}

// Warp pipeline for the game layer's pixel format, rebuilt when the format changes.
// [Claude Opus 5.5, 2026-12-22]
static id<MTLRenderPipelineState> pipeline_for(MTLPixelFormat fmt)
{
	if (warp_pipe != nil && warp_pipe_format == fmt)
		return warp_pipe;
	MTLRenderPipelineDescriptor *d = [MTLRenderPipelineDescriptor new];
	d.vertexFunction = [ts_library newFunctionWithName:@"ts_vs"];
	d.fragmentFunction = [ts_library newFunctionWithName:@"ts_warp"];
	d.colorAttachments[0].pixelFormat = fmt;
	NSError *err = nil;
	warp_pipe = [ts_device newRenderPipelineStateWithDescriptor:d error:&err];
	warp_pipe_format = fmt;
	if (warp_pipe == nil)
		ts_log("warp pipeline failed: %s", err.localizedDescription.UTF8String);
	return warp_pipe;
}

// Writes a BGRA8 snapshot of the warp output as PNG (for the test app). [Claude Opus 5.5, 2026-12-22]
static void write_png(id<MTLBuffer> buf, NSUInteger w, NSUInteger h, char *path)
{
	CGColorSpaceRef cs = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
	CGDataProviderRef dp = CGDataProviderCreateWithData(NULL, buf.contents, w * h * 4, NULL);
	CGImageRef img = CGImageCreate(w, h, 8, 32, w * 4, cs,
	                               kCGBitmapByteOrder32Little | (CGBitmapInfo)kCGImageAlphaNoneSkipFirst, dp,
	                               NULL, false, kCGRenderingIntentDefault);
	NSURL *url = [NSURL fileURLWithPath:@(path)];
	CGImageDestinationRef dst = CGImageDestinationCreateWithURL((__bridge CFURLRef)url, CFSTR("public.png"), 1, NULL);
	if (dst && img) {
		CGImageDestinationAddImage(dst, img, NULL);
		CGImageDestinationFinalize(dst);
	}
	if (dst)
		CFRelease(dst);
	CGImageRelease(img);
	CGDataProviderRelease(dp);
	CGColorSpaceRelease(cs);
	ts_log("snapshot written: %s", path);
	free(path);
}

static void log_stats(void);
double turn_smoothing_get(const char *key);

// For the tests: a texture's pixels into a buffer, rows packed. test_picture is set only
// while a test asks for a refresh's picture, on the main thread. [Claude Opus 5.6, 2026-12-24]
static id<MTLBuffer> test_picture;
static int pictures_drawn;
static void copy_out(id<MTLCommandBuffer> cb, id<MTLTexture> tex, id<MTLBuffer> out)
{
	id<MTLBlitCommandEncoder> blit = [cb blitCommandEncoder];
	[blit copyFromTexture:tex sourceSlice:0 sourceLevel:0 sourceOrigin:MTLOriginMake(0, 0, 0)
	           sourceSize:MTLSizeMake(tex.width, tex.height, 1) toBuffer:out destinationOffset:0
	  destinationBytesPerRow:out.length / tex.height destinationBytesPerImage:out.length];
	[blit endEncoding];
}

// Shows or hides our layer. After a hide, the first new picture is drawn while still
// hidden and shown on the next refresh, so the old picture never flashes up.
// [Claude Opus 5.6, 2026-12-23]
#define TS_STALE 0.5
static int drawn_while_hidden;
static void show_warp(int show)
{
	if (warp_layer == nil || warp_layer.hidden == !show)
		return;
	[CATransaction begin];
	[CATransaction setDisableActions:YES];
	warp_layer.hidden = !show;
	[CATransaction commit];
	drawn_while_hidden = 0;
}

@implementation TSTicker
// One display refresh: rotate the newest game frame to where the camera is now.
// Without a confident model (or during a hold) the frame is shown as it is, with only the
// crop applied, so turning the warp on never shows a wrong picture for long.
// When no new game frame has come for half a second, our layer is hidden and the game's own
// picture shows: the game may now be presenting in a way we don't see, and ours would stay
// on top, frozen. Why half a second: slow games and short hitches stay below it.
// [Claude Opus 5.6, 2026-12-23]
- (void)tick:(CADisplayLink *)link
{
	double now = ts_now();
	if (stats_since == 0)
		ts_log("first display tick");
	if (now - stats_since >= 1.0)
		log_stats();

	CAMetalLayer *game = game_layer;
	if (!atomic_load(&ts_enabled) || game == nil || !atomic_load(&gpu_ready)) {
		show_warp(0);
		return;
	}
	os_unfair_lock_lock(&frame_lock);
	id<MTLTexture> src = latest_tex, pre = latest_pre, exact = hud_exact;
	double frame_t = latest_t;
	os_unfair_lock_unlock(&frame_lock);
	if (src == nil)
		return;
	if (now - frame_t > TS_STALE) {
		show_warp(0);
		return;
	}

	// HUD source: the exact mask with the pre-HUD copy as the world, else the Vision mask
	int hud = atomic_load(&ts_hud_mode);
	id<MTLTexture> mask = nil;
	uint32_t hud_mode = 0;
	if (hud == 1 && pre != nil && exact != nil) {
		mask = exact;
		hud_mode = 1;
	} else if (hud != 0 && (mask = ts_vision_mask()) != nil) {
		hud_mode = 2;
	}
	id<MTLTexture> world = hud_mode == 1 ? pre : src;
	atomic_store(&hud_used, (int)hud_mode);

	match_game_layer(game);
	id<MTLRenderPipelineState> pipe = pipeline_for(warp_layer.pixelFormat);
	if (pipe == nil)
		return;
	id<CAMetalDrawable> drawable = [warp_layer nextDrawable];
	if (drawable == nil)
		return;
	if (warp_layer.hidden) {
		if (drawn_while_hidden)
			show_warp(1);
		else
			drawn_while_hidden = 1;
	}

	ts_cross_mask cross = {0};
	int ready = ts_cross_ready();   // before that it may be half found, and nothing is turned
	if (atomic_load(&ts_cross_on) && ready)
		cross = ts_cross_get();

	ts_model m = ts_model_get();
	mouse_sample f = ts_mouse_at(frame_t - m.latency), c = mouse_newest();
	if (!m.active || now < hold_until || !ready)
		c = f;
	double w = src.width, h = src.height;
	warp_uniforms u = {
		.cur = ts_cam_rot(c.yaw, c.pitch),
		.frame_inv = simd_transpose(ts_cam_rot(f.yaw, f.pitch)),
		.src_size = {(float)w, (float)h},
		.pano_size = {(float)pano_tex.width, (float)pano_tex.height},
		.focal = (float)((w / 2) / tan(m.hfov / 2)),
		.crop = (float)(1 - 2 * fmin(fmax(ts_crop, 0), 0.10)),
		.now = (float)(now - ts_t0),
		.max_age = (float)ts_max_age,
		.fade_start = (float)(ts_max_age * 0.6),
		.history = (uint32_t)(atomic_load(&ts_history) && m.active),
		.tint = (uint32_t)atomic_load(&ts_tint),
		.hud_mode = hud_mode,
		.mask_size = {mask ? (float)mask.width : 1, mask ? (float)mask.height : 1},
		.cross_at = {(float)cross.x, (float)cross.y},
		.cross_side = cross.pixels ? (float)cross.side : 0,
	};

	id<MTLCommandBuffer> cb = [ts_queue commandBuffer];
	MTLRenderPassDescriptor *pass = [MTLRenderPassDescriptor renderPassDescriptor];
	pass.colorAttachments[0].texture = drawable.texture;
	pass.colorAttachments[0].loadAction = MTLLoadActionDontCare;
	pass.colorAttachments[0].storeAction = MTLStoreActionStore;
	id<MTLRenderCommandEncoder> enc = [cb renderCommandEncoderWithDescriptor:pass];
	[enc setRenderPipelineState:pipe];
	[enc setFragmentBytes:&u length:sizeof u atIndex:0];
	[enc setFragmentTexture:world atIndex:0];
	[enc setFragmentTexture:pano_tex atIndex:1];
	[enc setFragmentTexture:pano_time atIndex:2];
	[enc setFragmentTexture:src atIndex:3];
	[enc setFragmentTexture:mask ?: src atIndex:4];
	[enc setFragmentTexture:cross.tex ?: src atIndex:5];
	[enc drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:3];
	[enc endEncoding];

	os_unfair_lock_lock(&snapshot_lock);
	char *snap = snapshot_path;
	snapshot_path = NULL;
	os_unfair_lock_unlock(&snapshot_lock);
	MTLPixelFormat fmt = drawable.texture.pixelFormat;
	if (snap && (fmt == MTLPixelFormatBGRA8Unorm || fmt == MTLPixelFormatBGRA8Unorm_sRGB)) {
		NSUInteger tw = drawable.texture.width, th = drawable.texture.height;
		id<MTLBuffer> buf = [ts_device newBufferWithLength:tw * th * 4 options:MTLResourceStorageModeShared];
		id<MTLBlitCommandEncoder> blit = [cb blitCommandEncoder];
		[blit copyFromTexture:drawable.texture sourceSlice:0 sourceLevel:0 sourceOrigin:MTLOriginMake(0, 0, 0)
		           sourceSize:MTLSizeMake(tw, th, 1) toBuffer:buf destinationOffset:0
		  destinationBytesPerRow:tw * 4 destinationBytesPerImage:tw * th * 4];
		[blit endEncoding];
		[cb addCompletedHandler:^(id<MTLCommandBuffer> done) {
			dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{ write_png(buf, tw, th, snap); });
		}];
	} else if (snap) {
		ts_log("snapshot skipped: pixel format %lu is not BGRA8", (unsigned long)fmt);
		free(snap);
	}

	[cb addCompletedHandler:^(id<MTLCommandBuffer> done) {
		double ms = (done.GPUEndTime - done.GPUStartTime) * 1000;
		last_warp_ms = ms;
		os_unfair_lock_lock(&stats_lock);
		acc.warp_n++;
		acc.warp_ms += ms;
		acc.warp_max = fmax(acc.warp_max, ms);
		os_unfair_lock_unlock(&stats_lock);
	}];
	if (test_picture != nil)
		copy_out(cb, drawable.texture, test_picture);
	[cb presentDrawable:drawable];
	[cb commit];
	pictures_drawn++;
	if (test_picture != nil)
		[cb waitUntilCompleted];

	os_unfair_lock_lock(&stats_lock);
	acc.ticks++;
	os_unfair_lock_unlock(&stats_lock);
}
@end

// Rolls the one-second counters and logs them every 2 s when logging is on.
// [Claude Opus 5.5, 2026-12-22]
static void log_stats(void)
{
	double now = ts_now();
	double span = stats_since > 0 ? now - stats_since : 1;
	os_unfair_lock_lock(&stats_lock);
	shown = acc;
	memset(&acc, 0, sizeof acc);
	os_unfair_lock_unlock(&stats_lock);
	shown_warp_hz = shown.ticks / span;
	shown_src_hz = shown.frames / span;
	stats_since = now;
	if (!atomic_load(&ts_log_stats) || now - log_since < 2.0)
		return;
	log_since = now;
	ts_model m = ts_model_get();
	static const char *hud_names[] = {"none", "exact", "Vision"};
	ts_log("warp %.1f Hz, game %.1f fps | warp GPU %.3f ms avg %.3f max | per-frame GPU %.3f ms, CPU %.2f ms | "
	       "gain x %.4f y %.4f deg/count, hfov %.1f, latency %.0f ms, active %d, holds %d | HUD %s, crosshair %.0f px",
	       shown_warp_hz, shown_src_hz, shown.warp_n ? shown.warp_ms / shown.warp_n : 0, shown.warp_max,
	       shown.proc_n ? shown.proc_ms / shown.proc_n : 0, shown.proc_n ? shown.learn_ms / shown.proc_n : 0,
	       m.gx * 180 / M_PI, m.gy * 180 / M_PI, m.hfov * 180 / M_PI, m.latency * 1000, m.active,
	       atomic_load(&holds), hud_names[atomic_load(&hud_used) % 3], turn_smoothing_get("crosshair"));
}

// Mouse deltas in-process, from the same AppKit events Wine turns into game input.
// Why a local monitor: it needs no Input Monitoring permission. [Claude Opus 5.5, 2026-12-22]
static void setup_main_thread(void)
{
	ticker = [TSTicker new];
	NSEventMask mask = NSEventMaskMouseMoved | NSEventMaskLeftMouseDragged | NSEventMaskRightMouseDragged |
	                   NSEventMaskOtherMouseDragged;
	[NSEvent addLocalMonitorForEventsMatchingMask:mask
	                                      handler:^NSEvent *(NSEvent *e) {
		                                      mouse_moved(e.deltaX, e.deltaY);
		                                      return e;
	                                      }];
	ts_log("mouse monitor installed");
}

// What the policy answered, for the log, turn_smoothing_get("policy") and turn_smoothing_policy().
// The text is written before the reason. [Claude Opus 5.6, 2026-12-23]
static atomic_int policy_reason = TS_POLICY_OFF_DEFAULT;
static char policy_text[768];
static os_unfair_lock policy_lock = OS_UNFAIR_LOCK_INIT;
static ts_policy_settings policy_settings;
static ts_process process;

// Back to the state after loading, for the tests; on the processing queue. The view starts
// level again. [Claude Opus 5.6, 2026-12-24]
static void forget_all(void)
{
	memset(&L, 0, sizeof L);
	have_prev = 0;
	os_unfair_lock_lock(&model_lock);
	model = (ts_model){0, 0, M_PI / 2, 0.008, 0};
	os_unfair_lock_unlock(&model_lock);
	os_unfair_lock_lock(&mouse_lock);
	mouse_ring[0] = (mouse_sample){0, 0, 0, 0, 0};
	mouse_count = 1;
	os_unfair_lock_unlock(&mouse_lock);
	ts_cross_reset();
}

// Empties the history as well: its times and its colours. [Claude Opus 5.6, 2026-12-24]
static void clear_history(void)
{
	if (pano_tex == nil)
		return;
	id<MTLCommandBuffer> cb = [ts_queue commandBuffer];
	id<MTLComputeCommandEncoder> enc = [cb computeCommandEncoder];
	[enc setComputePipelineState:clear_pipe];
	for (id<MTLTexture> tex in @[pano_time, pano_tex]) {
		[enc setTexture:tex atIndex:0];
		[enc dispatchThreads:MTLSizeMake(tex.width, tex.height, 1) threadsPerThreadgroup:MTLSizeMake(16, 16, 1)];
	}
	[enc endEncoding];
	[cb commit];
	[cb waitUntilCompleted];
}

#pragma mark - Public API (used by the test app; later by Rosetta-ish settings)

// Sets one option by name. [Claude Opus 5.5, 2026-12-22]
__attribute__((visibility("default"))) void turn_smoothing_set(const char *key, double value)
{
	if (!strcmp(key, "enabled"))
		atomic_store(&ts_enabled, value != 0);
	else if (!strcmp(key, "history"))
		atomic_store(&ts_history, value != 0);
	else if (!strcmp(key, "tint"))
		atomic_store(&ts_tint, value != 0);
	else if (!strcmp(key, "crop"))
		ts_crop = fmin(fmax(value, 0), 0.10);
	else if (!strcmp(key, "log"))
		atomic_store(&ts_log_stats, value != 0);
	else if (!strcmp(key, "hfov"))
		ov_hfov = value;
	else if (!strcmp(key, "gain_x"))
		ov_gain_x = value;
	else if (!strcmp(key, "gain_y"))
		ov_gain_y = value;
	else if (!strcmp(key, "latency_ms"))
		ov_latency = value < 0 ? -1 : value / 1000;
	else if (!strcmp(key, "hud"))
		atomic_store(&ts_hud_mode, (int)value);
	else if (!strcmp(key, "test_slow_ms"))   // tests: make the processing this much slower
		atomic_store(&test_slow_ms, (int)value);
	else if (!strcmp(key, "test_tick"))      // tests: one refresh, also with the display asleep
		[ticker tick:nil];
	else if (!strcmp(key, "crosshair"))
		atomic_store(&ts_cross_on, value != 0);
	else if (!strcmp(key, "test_mouse_x"))   // tests: a mouse move, without an event
		mouse_moved(value, 0);
	else if (!strcmp(key, "test_mouse_y"))
		mouse_moved(0, value);
	else if (!strcmp(key, "test_reset"))     // tests: forget everything learned, or with 2 only the crosshair
		dispatch_sync(proc_queue, ^{ 
			value == 2 ? ts_cross_reset() : forget_all();
			clear_history();
		});
	else if (!strcmp(key, "vision_compare"))
		atomic_store(&ts_vision_compare, value != 0);
	else
		ts_log("unknown option %s", key);
}

// Reads one value by name; NAN for an unknown name. [Claude Opus 5.5, 2026-12-22]
__attribute__((visibility("default"))) double turn_smoothing_get(const char *key)
{
	ts_model m = ts_model_get();
	if (!strcmp(key, "gain_x"))
		return m.gx * 180 / M_PI;
	if (!strcmp(key, "gain_y"))
		return m.gy * 180 / M_PI;
	if (!strcmp(key, "hfov"))
		return m.hfov * 180 / M_PI;
	if (!strcmp(key, "latency_ms"))
		return m.latency * 1000;
	if (!strcmp(key, "active"))
		return m.active;
	if (!strcmp(key, "holds"))
		return atomic_load(&holds);
	if (!strcmp(key, "warp_hz"))
		return shown_warp_hz;
	if (!strcmp(key, "src_hz"))
		return shown_src_hz;
	if (!strcmp(key, "warp_gpu_ms"))
		return shown.warp_n ? shown.warp_ms / shown.warp_n : 0;
	if (!strcmp(key, "warp_gpu_max_ms"))
		return shown.warp_max;
	if (!strcmp(key, "frame_gpu_ms"))
		return shown.proc_n ? shown.proc_ms / shown.proc_n : 0;
	if (!strcmp(key, "frame_cpu_ms"))
		return shown.proc_n ? shown.learn_ms / shown.proc_n : 0;
	if (!strcmp(key, "crop"))
		return ts_crop;
	if (!strcmp(key, "history"))
		return atomic_load(&ts_history);
	if (!strcmp(key, "enabled"))
		return atomic_load(&ts_enabled);
	if (!strcmp(key, "policy"))
		return atomic_load(&policy_reason);
	if (!strcmp(key, "waiting_max"))
		return atomic_load(&proc_waiting_max);
	if (!strcmp(key, "skipped"))
		return atomic_load(&frames_skipped);
	if (!strcmp(key, "processed"))
		return atomic_load(&frames_processed);
	if (!strcmp(key, "last_gpu_ms"))
		return last_gpu_ms;
	if (!strcmp(key, "last_cpu_ms"))
		return last_cpu_ms;
	if (!strcmp(key, "last_warp_ms"))
		return last_warp_ms;
	if (!strcmp(key, "crosshair"))
		return atomic_load(&ts_cross_on) ? ts_cross_get().pixels : 0;
	if (!strcmp(key, "crosshair_ready"))
		return ts_cross_ready();
	if (!strcmp(key, "hud_used"))
		return atomic_load(&hud_used);
	if (!strcmp(key, "boundary"))
		return ts_passes_armed();
	return ts_vision_stat(key);
}

// Copies a HUD mask grid (320x180 bytes, 255 = HUD): "vision" or "exact" (from the pre-HUD
// copy). Returns 0 when that mask does not exist yet. For the test app's comparisons.
// [Claude Opus 5.5, 2026-12-22]
__attribute__((visibility("default"))) int turn_smoothing_hud_grid(const char *which, uint8_t *out)
{
	return ts_vision_grid(which, out);
}

// For the tests: "crosshair" copies the crosshair mask (2 bytes a pixel: shown, cut) and its
// place into at (x, y, side); "output" draws one refresh and copies its picture (BGRA8).
// "history" copies the panorama (RGBA16F). Returns 0 when there is none or size does not
// fit. Main thread. [Claude Opus 5.6, 2026-12-24]
__attribute__((visibility("default"))) int turn_smoothing_test_read(const char *what, uint8_t *out, size_t size, int at[3])
{
	id<MTLBuffer> buf = [ts_device newBufferWithLength:size options:MTLResourceStorageModeShared];
	if (!strcmp(what, "crosshair")) {
		ts_cross_mask m = ts_cross_get();
		if (m.tex == nil || size != (size_t)(m.side * m.side * 2))
			return 0;
		id<MTLCommandBuffer> cb = [ts_queue commandBuffer];
		copy_out(cb, m.tex, buf);
		[cb commit];
		[cb waitUntilCompleted];
		at[0] = m.x;
		at[1] = m.y;
		at[2] = m.side;
	} else if (!strcmp(what, "history")) {
		if (pano_tex == nil || size != pano_tex.width * pano_tex.height * 8)
			return 0;
		id<MTLCommandBuffer> cb = [ts_queue commandBuffer];
		copy_out(cb, pano_tex, buf);
		[cb commit];
		[cb waitUntilCompleted];
	} else {
		CGSize s = warp_layer.drawableSize;
		if (size != (size_t)(s.width * s.height * 4))
			return 0;
		int before = pictures_drawn;
		test_picture = buf;
		[ticker tick:nil];
		test_picture = nil;
		if (pictures_drawn == before)
			return 0;
	}
	memcpy(out, buf.contents, size);
	return 1;
}

// Asks for a PNG of the next warp output. [Claude Opus 5.5, 2026-12-22]
__attribute__((visibility("default"))) void turn_smoothing_snapshot(const char *path)
{
	os_unfair_lock_lock(&snapshot_lock);
	free(snapshot_path);
	snapshot_path = strdup(path);
	os_unfair_lock_unlock(&snapshot_lock);
}

// A number from the environment, or fallback when unset or empty. [Claude Opus 5.5, 2026-12-22]
static double env_num(const char *name, double fallback)
{
	const char *v = getenv(name);
	return v && *v ? atof(v) : fallback;
}

// Publishes one answer and logs it. Returns whether the warp may run. [Claude Opus 5.6, 2026-12-23]
static int policy_answer(const ts_scan_result *scan)
{
	ts_policy_reason reason = ts_policy_decide(&policy_settings, scan);
	char text[sizeof policy_text];
	ts_policy_describe(&policy_settings, scan, text, sizeof text);
	os_unfair_lock_lock(&policy_lock);
	memcpy(policy_text, text, sizeof text);
	os_unfair_lock_unlock(&policy_lock);
	atomic_store(&policy_reason, reason);
	ts_log("%s", text);
	return ts_policy_allows(reason);
}

// Why turn smoothing is on or off for this game, as text; returns 1 when it may run. For the test
// app, and later for whatever shows the reason. [Claude Opus 5.6, 2026-12-23]
__attribute__((visibility("default"))) int turn_smoothing_policy(char *out, size_t size)
{
	os_unfair_lock_lock(&policy_lock);
	snprintf(out, size, "%s", policy_text);
	os_unfair_lock_unlock(&policy_lock);
	return ts_policy_allows(atomic_load(&policy_reason));
}

// Opens "<path>.<pid>" for the learning data, one per process, because every process of a
// game loads the library. It must be a new file: nothing is overwritten, and a link planted
// under that name is refused. [Claude Opus 5.6, 2026-12-23]
static FILE *open_debug_file(const char *path)
{
	char name[PATH_MAX];
	int fd = -1;
	if (snprintf(name, sizeof name, "%s.%d", path, getpid()) < (int)sizeof name)
		fd = open(name, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0600);
	FILE *file = fd < 0 ? NULL : fdopen(fd, "w");
	if (!file)
		ts_log("could not create the debug file: %s", strerror(errno));
	return file;
}

// Starts the warp, or with ROSETTAISH_TURNSMOOTHING_LOG_PASSES=only just the pass log. Called
// once, only after the policy said yes. Only CAMetalLayer's nextDrawable is hooked here,
// and last: by now the game may be drawing, and everything the hook reads must be set. The
// rest waits for the next drawable. [Claude Opus 5.6, 2026-12-23]
static void start_warp(void)
{
	const char *log = getenv("ROSETTAISH_TURNSMOOTHING_LOG_PASSES");
	int enable = !(log && !strcmp(log, "only"));
	int log_passes = !enable || env_num("ROSETTAISH_TURNSMOOTHING_LOG_PASSES", 0) != 0;
	ts_t0 = ts_now() - 1.0;
	mouse_ring[0] = (mouse_sample){0, 0, 0, 0, 0};
	mouse_count = 1;
	proc_queue = dispatch_queue_create("turn_smoothing.process", DISPATCH_QUEUE_SERIAL);

	ts_crop = fmin(fmax(env_num("ROSETTAISH_TURNSMOOTHING_CROP", 3) / 100, 0), 0.10);
	atomic_store(&ts_history, env_num("ROSETTAISH_TURNSMOOTHING_HISTORY", 1) != 0);
	atomic_store(&ts_tint, env_num("ROSETTAISH_TURNSMOOTHING_TINT", 0) != 0);
	atomic_store(&ts_log_stats, env_num("ROSETTAISH_TURNSMOOTHING_LOG", 1) != 0);
	ov_hfov = env_num("ROSETTAISH_TURNSMOOTHING_HFOV", -1);
	ov_gain_x = env_num("ROSETTAISH_TURNSMOOTHING_GAIN_X", -1e9);
	ov_gain_y = env_num("ROSETTAISH_TURNSMOOTHING_GAIN_Y", -1e9);
	double lat = env_num("ROSETTAISH_TURNSMOOTHING_LATENCY_MS", -1);
	ov_latency = lat < 0 ? -1 : lat / 1000;
	const char *dbg = getenv("ROSETTAISH_TURNSMOOTHING_DEBUG");
	if (dbg && *dbg)
		debug_file = open_debug_file(dbg);
	const char *hud = getenv("ROSETTAISH_TURNSMOOTHING_HUD");
	int hud_mode = 1;
	if (hud && (!strcmp(hud, "off") || !strcmp(hud, "0")))
		hud_mode = 0;
	else if (hud && (!strcmp(hud, "vision") || !strcmp(hud, "2")))
		hud_mode = 2;
	atomic_store(&ts_hud_mode, hud_mode);
	atomic_store(&ts_cross_on, env_num("ROSETTAISH_TURNSMOOTHING_CROSSHAIR", 1) != 0);
	atomic_store(&ts_vision_compare, env_num("ROSETTAISH_TURNSMOOTHING_VISION_COMPARE", 0) != 0);
	atomic_store(&ts_log_passes, log_passes);
	atomic_store(&ts_tracking, log_passes || (enable && hud_mode == 1));
	atomic_store(&ts_enabled, enable);
	ts_log("loaded in pid %d (%s), warp %s, crop %.0f%%, history %d, HUD %s%s", getpid(), getprogname(),
	       enable ? "on" : "off", ts_crop * 100, atomic_load(&ts_history),
	       hud_mode == 0 ? "off" : hud_mode == 1 ? "auto" : "Vision only", log_passes ? ", logging passes" : "");
	Class layer = objc_getClass("CAMetalLayer");
	if (layer == Nil || !ts_interpose(layer, "nextDrawable", (IMP)hook_next_drawable, (IMP *)&next_next_drawable))
		ts_log("CAMetalLayer nextDrawable not found, turn smoothing stays off");
}

// Checks the game folder and the running program's, then starts the warp if the answer is yes. [Claude Opus 5.6, 2026-12-23]
static void *check_folder(void *arg)
{
	pthread_setname_np("turn_smoothing.policy");
	ts_scan_result scan = ts_scan_game(policy_settings.folder, &process, ts_scan_default_limits);
	if (policy_answer(&scan))
		start_warp();
	return NULL;
}

static const char *env_text(const char *name)
{
	return getenv(name);
}

// Notes what the folder check needs to know about this process. Why now and as copies: Wine
// changes its arguments, and the game its current folder, while the check runs.
// [Claude Opus 5.6, 2026-12-23]
static void describe_process(void)
{
	char executable[PATH_MAX];
	uint32_t size = sizeof executable;
	int argc = *_NSGetArgc();
	const char **argv = calloc((size_t)argc + 1, sizeof *argv);
	for (int i = 0; argv && i < argc; i++)
		argv[i] = strdup((*_NSGetArgv())[i]);
	const char *prefix = getenv("WINEPREFIX");
	process = (ts_process){
		.argc = argv ? argc : 0,
		.argv = argv,
		.cwd = getcwd(NULL, 0),
		.prefix = prefix && *prefix ? strdup(prefix) : NULL,
		.executable = _NSGetExecutablePath(executable, &size) == 0 ? strdup(executable) : NULL,
	};
}

// Runs when the library loads, in every process of the game. Without a yes from the
// settings nothing else happens here. Otherwise the folder is checked on a thread of its
// own, so neither loading nor the first frame waits for the disk; the warp joins in when
// the answer is yes. Why a plain thread and not a dispatch queue: Wine forks, and a used
// dispatch queue does not survive that. [Claude Opus 5.6, 2026-12-23]
__attribute__((constructor)) static void turn_smoothing_load(void)
{
	policy_settings = ts_policy_settings_from(env_text);
	// A copy, because the game may change its environment while the thread reads the path.
	policy_settings.folder = policy_settings.folder ? strdup(policy_settings.folder) : NULL;
	policy_answer(NULL);
	if (atomic_load(&policy_reason) != TS_POLICY_CHECKING)
		return;
	describe_process();
	pthread_attr_t attr;
	pthread_t thread;
	pthread_attr_init(&attr);
	pthread_attr_setdetachstate(&attr, PTHREAD_CREATE_DETACHED);
	pthread_attr_set_qos_class_np(&attr, QOS_CLASS_UTILITY, 0);
	if (pthread_create(&thread, &attr, check_folder, NULL) != 0)
		ts_log("could not start the folder check, turn smoothing stays off");
	pthread_attr_destroy(&attr);
}
