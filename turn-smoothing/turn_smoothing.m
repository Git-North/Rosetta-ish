// Turn smoothing: turn-only asynchronous reprojection, injected into the game process.
// Why: a game drawn at a low, steady frame rate still shows camera turns at the display's
// refresh rate. On every refresh the newest game frame is rotated by the mouse turn it has
// not drawn yet. A pure rotation needs no depth, so this works below every engine
// (D3DMetal, DXMT, DXVK/MoltenVK all end in a CAMetalLayer drawable). Walking is not warped.
// Experimental and opt-in: does nothing unless ROSETTAISH_TURNSMOOTHING=1. [Claude Opus 5.5, 2026-12-22]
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

#import <math.h>
#import <objc/runtime.h>
#import <os/lock.h>
#import <stdatomic.h>
#import <stdio.h>
#import <stdlib.h>
#import <string.h>

#pragma mark - Settings and shared state

// Tunables. Why these numbers: latency in 0.5 ms steps up to 60 ms, because mouse moves
// reach the main thread in bursts (120 Hz in the test app) and a coarser step lands on the
// wrong side of a burst; 4 slots keep the slot being warped safe for two more game
// frames; 256x144 luminance is enough for sub-pixel picture motion and costs ~1 ms of CPU;
// 6 px/degree history is about a quarter of a 1080p frame's density, the
// same choice as the project credited in README.md. [Claude Opus 5.5, 2026-12-22]
#define TS_SLOTS 4
#define LW 256
#define LH 144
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

static atomic_int ts_enabled;
static atomic_int ts_history = 1;
static atomic_int ts_tint;
static atomic_int ts_log_stats = 1;
static double ts_crop = 0.03;
static double ts_max_age = 0.25;
static double ts_t0;

// Manual overrides; a negative value means "learn it". [Claude Opus 5.5, 2026-12-22]
static double ov_hfov = -1, ov_gain_x = -1e9, ov_gain_y = -1e9, ov_latency = -1;

// Logs to stderr, which Rosetta-ish's game logs collect. [Claude Opus 5.5, 2026-12-22]
__attribute__((format(printf, 1, 2)))
static void ts_log(const char *fmt, ...)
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
static double now_s(void) { return CACurrentMediaTime(); }

#pragma mark - Mouse history

// One mouse sample: raw counts plus the camera angles integrated with the gain known then.
// Why both: learning needs raw counts, the warp needs angles that saturate at the pitch
// limit like games do. [Claude Opus 5.5, 2026-12-22]
typedef struct {
	double t, mx, my, yaw, pitch;
} mouse_sample;

static os_unfair_lock mouse_lock = OS_UNFAIR_LOCK_INIT;
static mouse_sample mouse_ring[TS_MOUSE_RING];
static uint64_t mouse_count;

// Learned (or overridden) model, read by the display tick and the mouse handler.
typedef struct {
	double gx, gy;      // radians per mouse count; 0 = do not warp that axis
	double hfov;        // horizontal field of view, radians
	double latency;     // seconds from input sample to present call
	int active;
} ts_model;

static os_unfair_lock model_lock = OS_UNFAIR_LOCK_INIT;
static ts_model model = {0, 0, M_PI / 2, 0.008, 0};
static double hold_until;
static FILE *debug_file;        // ROSETTAISH_TURNSMOOTHING_DEBUG=<path>: pairs and mouse moves
static atomic_int holds;

// Copy of the model under its lock; read from the main thread and the learning queue.
// [Claude Opus 5.5, 2026-12-22]
static ts_model model_get(void)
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
	ts_model m = model_get();
	double t = now_s();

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
static mouse_sample mouse_at(double t)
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
static id<MTLTexture> latest_tex;
static double latest_t;
static uint64_t latest_serial;

static id<MTLDevice> ts_device;
static id<MTLCommandQueue> ts_queue;
static dispatch_queue_t proc_queue;
static atomic_uintptr_t warp_layer_id;
static atomic_uintptr_t game_layer_id;

// Stats, reset every second by the display tick. [Claude Opus 5.5, 2026-12-22]
static os_unfair_lock stats_lock = OS_UNFAIR_LOCK_INIT;
static struct {
	int ticks, frames, warp_n, proc_n;
	double warp_ms, warp_max, proc_ms, proc_max, learn_ms;
} acc, shown;
static double shown_warp_hz, shown_src_hz, stats_since, log_since;

static void process_frame(id<MTLTexture> tex, double t);
static void attach_to_layer(CAMetalLayer *layer);

// A game frame finished on the GPU: make it the newest one and queue learning and
// history work. Runs on Metal's completion thread. [Claude Opus 5.5, 2026-12-22]
static void frame_done(uint64_t serial, double t, id<MTLTexture> tex, CAMetalLayer *layer)
{
	os_unfair_lock_lock(&frame_lock);
	if (serial > latest_serial) {
		latest_serial = serial;
		latest_tex = tex;
		latest_t = t;
	}
	os_unfair_lock_unlock(&frame_lock);

	os_unfair_lock_lock(&stats_lock);
	acc.frames++;
	os_unfair_lock_unlock(&stats_lock);

	if (layer != nil && (uintptr_t)(__bridge void *)layer != atomic_load(&game_layer_id))
		dispatch_async(dispatch_get_main_queue(), ^{ attach_to_layer(layer); });

	dispatch_async(proc_queue, ^{ process_frame(tex, t); });
}

// Copies the drawable into a private slot inside the game's own command buffer, right
// before it commits. Why here and not at presentDrawable:: a game may call presentDrawable:
// before it encodes the pass that draws the frame; at commit every encoder has ended, so
// the copy is ordered after all of the game's drawing. [Claude Opus 5.5, 2026-12-22]
static void capture(id<MTLCommandBuffer> buffer, id<CAMetalDrawable> drawable)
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

	id<MTLBlitCommandEncoder> blit = [buffer blitCommandEncoder];
	[blit copyFromTexture:src toTexture:dst];
	[blit endEncoding];

	double t = now_s();
	__weak CAMetalLayer *weak_layer = drawable.layer;
	[buffer addCompletedHandler:^(id<MTLCommandBuffer> done) {
		if (done.status == MTLCommandBufferStatusCompleted)
			frame_done(serial, t, dst, weak_layer);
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
	if (!atomic_load(&ts_enabled) || drawable == nil)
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
	id drawable = objc_getAssociatedObject(buffer, &present_key);
	if (drawable != nil) {
		objc_setAssociatedObject(buffer, &present_key, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
		capture(buffer, drawable);
	}
	next_commit(buffer, sel);
}

// Replaces a method where it is defined. Same approach as overlay_shim.m's interpose(), so
// hooks from either library chain through each other. [Claude Opus 5.5, 2026-12-22]
static int interpose(Class target, const char *name, IMP replacement, IMP *previous)
{
	Method m = target ? class_getInstanceMethod(target, sel_registerName(name)) : NULL;
	if (m == NULL)
		return 0;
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
		int n = interpose(cls, "presentDrawable:", (IMP)hook_present, (IMP *)&next_present);
		n += interpose(cls, "presentDrawable:atTime:", (IMP)hook_present_at, (IMP *)&next_present_at);
		n += interpose(cls, "presentDrawable:afterMinimumDuration:", (IMP)hook_present_after,
		               (IMP *)&next_present_after);
		n += interpose(cls, "commit", (IMP)hook_commit, (IMP *)&next_commit);
		ts_log("command buffer class %s, %d of 4 methods hooked", class_getName(cls), n);
	});
}

static void setup_main_thread(void);

// Every drawable the game asks for: make it copyable (framebufferOnly = NO) and install
// the command buffer hooks for the layer's device. [Claude Opus 5.5, 2026-12-22]
static id hook_next_drawable(id self, SEL sel)
{
	if (atomic_load(&ts_enabled) && (uintptr_t)(__bridge void *)self != atomic_load(&warp_layer_id)) {
		CAMetalLayer *layer = self;
		if (layer.framebufferOnly)
			layer.framebufferOnly = NO;
		if (layer.device != nil) {
			ensure_buffer_hooks(layer.device);
			static dispatch_once_t once;
			dispatch_once(&once, ^{ dispatch_async(dispatch_get_main_queue(), ^{ setup_main_thread(); }); });
		}
	}
	return next_next_drawable(self, sel);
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
};

struct PanoU {
	float3x3 frameInv;
	float2 srcSize;
	float2 panoSize;
	uint2 origin;
	uint2 count;
	float focal;
	float time;
};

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

// Rotates the newest game frame to the current camera; areas outside it come from the
// history panorama while it is young, else from blurred, stretched edge pixels.
fragment float4 ts_warp(VOut in [[stage_in]], constant WarpU &u [[buffer(0)]],
                        texture2d<float> src [[texture(0)]],
                        texture2d<float> pano [[texture(1)]],
                        texture2d<float> panoT [[texture(2)]])
{
	float2 px = (in.uv - 0.5) * u.srcSize * u.crop;
	float3 ray = normalize(float3(px.x, -px.y, u.focal));
	float3 world = u.cur * ray;
	float3 fc = u.frameInv * world;
	bool front = fc.z > 1e-4;
	float2 fuv = front ? float2(fc.x, -fc.y) / fc.z * u.focal / u.srcSize + 0.5
	                   : float2(fc.x, -fc.y) * 1e4 + 0.5;
	if (front && all(fuv >= 0.0) && all(fuv <= 1.0))
		return src.sample(lin, fuv);

	float2 cuv = clamp(fuv, 0.0, 1.0);
	float outPx = min(length((fuv - cuv) * u.srcSize), 1e5);
	float2 texel = min(1.5 + outPx * 0.08, 12.0) / u.srcSize;
	float4 col = 0.0;
	for (int j = -1; j <= 1; j++)
		for (int i = -1; i <= 1; i++)
			col += src.sample(lin, clamp(cuv + float2(i, j) * texel, 0.0, 1.0));
	col /= 9.0;

	float wHist = 0.0;
	if (u.history != 0) {
		float yaw = atan2(world.x, world.z);
		float pitch = asin(clamp(world.y, -1.0, 1.0));
		float2 puv = float2(yaw / (2.0 * M_PI_F) + 0.5, 0.5 - pitch / M_PI_F);
		uint2 tp = uint2(min(fract(puv.x) * u.panoSize.x, u.panoSize.x - 1.0),
		                 min(clamp(puv.y, 0.0, 1.0) * u.panoSize.y, u.panoSize.y - 1.0));
		float t = panoT.read(tp).r;
		if (t > 0.0)
			wHist = 1.0 - smoothstep(u.fadeStart, u.maxAge, u.now - t);
		if (wHist > 0.0)
			col = mix(col, float4(pano.sample(panoS, puv).rgb, 1.0), wHist);
	}
	if (u.tint != 0)
		col.rgb = mix(col.rgb, mix(float3(1.0, 0.2, 0.2), float3(0.2, 1.0, 0.2), wHist), 0.35);
	col.a = 1.0;
	return col;
}

// Writes one game frame into the panorama, placed by the camera direction it was drawn at.
kernel void ts_pano(constant PanoU &u [[buffer(0)]], texture2d<float> src [[texture(0)]],
                    texture2d<float, access::write> pano [[texture(1)]],
                    texture2d<float, access::write> panoT [[texture(2)]],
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
	// four taps a quarter panorama texel apart, so the denser frame does not alias
	float2 foot = (2.0 * M_PI_F / u.panoSize.x) * u.focal / u.srcSize * 0.25;
	float4 col = src.sample(lin, uv + float2(-foot.x, -foot.y)) + src.sample(lin, uv + float2(foot.x, -foot.y)) +
	             src.sample(lin, uv + float2(-foot.x, foot.y)) + src.sample(lin, uv + float2(foot.x, foot.y));
	pano.write(float4(col.rgb * 0.25, 1.0), uint2(px, py));
	panoT.write(float4(u.time), uint2(px, py));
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
	uint32_t history, tint;
} warp_uniforms;

typedef struct {
	simd_float3x3 frame_inv;
	simd_float2 src_size;
	simd_float2 pano_size;
	simd_uint2 origin;
	simd_uint2 count;
	float focal, time;
} pano_uniforms;

static atomic_int gpu_ready;
static id<MTLLibrary> library;
static id<MTLComputePipelineState> lum_pipe, pano_pipe, clear_pipe;
static id<MTLBuffer> lum_buffer;
static id<MTLTexture> pano_tex, pano_time;

// Compute pipeline from the compiled shader library, logged when it fails. [Claude Opus 5.5, 2026-12-22]
static id<MTLComputePipelineState> compute_pipe(NSString *name)
{
	NSError *err = nil;
	id<MTLComputePipelineState> p =
		[ts_device newComputePipelineStateWithFunction:[library newFunctionWithName:name] error:&err];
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
	library = [ts_device newLibraryWithSource:shader_source options:nil error:&err];
	if (library == nil) {
		ts_log("shader compile failed: %s", err.localizedDescription.UTF8String);
		return 0;
	}
	lum_pipe = compute_pipe(@"ts_lum");
	pano_pipe = compute_pipe(@"ts_pano");
	clear_pipe = compute_pipe(@"ts_clear");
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
	if (!lum_pipe || !pano_pipe || !clear_pipe || !pano_tex || !pano_time)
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
static simd_float3x3 cam_rot(double yaw, double pitch)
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

typedef struct {
	double dx, dy;
	int ok;
} shift;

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
	simd_float3x3 rel = simd_mul(simd_transpose(cam_rot(0, pitch_a)), cam_rot(dyaw, pitch_b));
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
static void learn_pair(double ta, double tb, NSUInteger src_w, NSUInteger src_h)
{
	// the centre band, 20% of the width across the middle half of the height; narrow so the
	// shift barely varies across it (a 40% band read gains 3-5% off) [Claude Opus 5.5, 2026-12-22]
	shift sc = match_region(102, 154, 36, 108);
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
	double pb = mouse_at(tb - lat).pitch;
	if (fabs(pb) > M_PI / 3)
		return;
	double cos_b = cos(pb);

	double dmx[TS_LAT_N], dmy[TS_LAT_N];
	for (int k = 0; k < TS_LAT_N; k++) {
		mouse_sample a = mouse_at(ta - k * TS_LAT_STEP), b = mouse_at(tb - k * TS_LAT_STEP);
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

// Per game frame, on our own queue: luminance for learning, then the history write with
// the camera direction the frame was drawn at. [Claude Opus 5.5, 2026-12-22]
static void process_frame(id<MTLTexture> tex, double t)
{
	static int setup_state;
	if (setup_state == 0)
		setup_state = setup_gpu() ? 1 : -1;
	if (setup_state < 0)
		return;
	atomic_store(&gpu_ready, 1);

	ts_model m = model_get();
	id<MTLCommandBuffer> cb = [ts_queue commandBuffer];
	id<MTLComputeCommandEncoder> enc = [cb computeCommandEncoder];
	simd_uint2 lsize = {LW, LH};
	[enc setComputePipelineState:lum_pipe];
	[enc setTexture:tex atIndex:0];
	[enc setBuffer:lum_buffer offset:0 atIndex:0];
	[enc setBytes:&lsize length:sizeof lsize atIndex:1];
	[enc dispatchThreads:MTLSizeMake(LW, LH, 1) threadsPerThreadgroup:MTLSizeMake(16, 16, 1)];

	if (atomic_load(&ts_history) && m.active && t >= hold_until) {
		mouse_sample s = mouse_at(t - m.latency);
		double w = tex.width, h = tex.height;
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
			.frame_inv = simd_transpose(cam_rot(s.yaw, s.pitch)),
			.src_size = {(float)w, (float)h},
			.pano_size = {(float)pw, (float)ph},
			.origin = {(uint32_t)ox, (uint32_t)fmax(0, floor((M_PI / 2 - hi) * ppd))},
			.count = {(uint32_t)fmin(pw, ceil(2 * yh * ppd) + 1), (uint32_t)ceil((hi - lo) * ppd) + 1},
			.focal = (float)focal,
			.time = (float)(t - ts_t0),
		};
		[enc setComputePipelineState:pano_pipe];
		[enc setBytes:&pu length:sizeof pu atIndex:0];
		[enc setTexture:tex atIndex:0];
		[enc setTexture:pano_tex atIndex:1];
		[enc setTexture:pano_time atIndex:2];
		[enc dispatchThreads:MTLSizeMake(pu.count.x, pu.count.y, 1) threadsPerThreadgroup:MTLSizeMake(16, 16, 1)];
	}
	[enc endEncoding];
	[cb commit];
	[cb waitUntilCompleted];

	double gpu = (cb.GPUEndTime - cb.GPUStartTime) * 1000;
	double c0 = now_s();
	memcpy(lum_cur, lum_buffer.contents, sizeof lum_cur);
	make_coarse(lum_cur, coarse_cur);
	if (have_prev && t - lum_prev_t < 0.2 && t > lum_prev_t)
		learn_pair(lum_prev_t, t, tex.width, tex.height);
	memcpy(lum_prev, lum_cur, sizeof lum_prev);
	memcpy(coarse_prev, coarse_cur, sizeof coarse_prev);
	lum_prev_t = t;
	have_prev = 1;
	double cpu = (now_s() - c0) * 1000;

	os_unfair_lock_lock(&stats_lock);
	acc.proc_n++;
	acc.proc_ms += gpu;
	acc.proc_max = fmax(acc.proc_max, gpu);
	acc.learn_ms += cpu;
	os_unfair_lock_unlock(&stats_lock);
}

#pragma mark - The warp layer, paced by the display

static CAMetalLayer *warp_layer;
static __weak CAMetalLayer *game_layer;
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
	atomic_store(&game_layer_id, (uintptr_t)(__bridge void *)layer);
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
	d.vertexFunction = [library newFunctionWithName:@"ts_vs"];
	d.fragmentFunction = [library newFunctionWithName:@"ts_warp"];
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

@implementation TSTicker
// One display refresh: rotate the newest game frame to where the camera is now.
// Without a confident model (or during a hold) the frame is shown as it is, with only the
// crop applied, so turning the warp on never shows a wrong picture for long.
// [Claude Opus 5.5, 2026-12-22]
- (void)tick:(CADisplayLink *)link
{
	double now = now_s();
	if (stats_since == 0)
		ts_log("first display tick");
	if (now - stats_since >= 1.0)
		log_stats();

	CAMetalLayer *game = game_layer;
	if (!atomic_load(&ts_enabled) || game == nil || !atomic_load(&gpu_ready)) {
		if (warp_layer && !warp_layer.hidden)
			warp_layer.hidden = YES;
		return;
	}
	os_unfair_lock_lock(&frame_lock);
	id<MTLTexture> src = latest_tex;
	double frame_t = latest_t;
	os_unfair_lock_unlock(&frame_lock);
	if (src == nil)
		return;

	match_game_layer(game);
	id<MTLRenderPipelineState> pipe = pipeline_for(warp_layer.pixelFormat);
	if (pipe == nil)
		return;
	id<CAMetalDrawable> drawable = [warp_layer nextDrawable];
	if (drawable == nil)
		return;
	if (warp_layer.hidden) {
		[CATransaction begin];
		[CATransaction setDisableActions:YES];
		warp_layer.hidden = NO;
		[CATransaction commit];
	}

	ts_model m = model_get();
	mouse_sample f = mouse_at(frame_t - m.latency), c = mouse_newest();
	if (!m.active || now < hold_until)
		c = f;
	double w = src.width, h = src.height;
	warp_uniforms u = {
		.cur = cam_rot(c.yaw, c.pitch),
		.frame_inv = simd_transpose(cam_rot(f.yaw, f.pitch)),
		.src_size = {(float)w, (float)h},
		.pano_size = {(float)pano_tex.width, (float)pano_tex.height},
		.focal = (float)((w / 2) / tan(m.hfov / 2)),
		.crop = (float)(1 - 2 * fmin(fmax(ts_crop, 0), 0.10)),
		.now = (float)(now - ts_t0),
		.max_age = (float)ts_max_age,
		.fade_start = (float)(ts_max_age * 0.6),
		.history = (uint32_t)(atomic_load(&ts_history) && m.active),
		.tint = (uint32_t)atomic_load(&ts_tint),
	};

	id<MTLCommandBuffer> cb = [ts_queue commandBuffer];
	MTLRenderPassDescriptor *pass = [MTLRenderPassDescriptor renderPassDescriptor];
	pass.colorAttachments[0].texture = drawable.texture;
	pass.colorAttachments[0].loadAction = MTLLoadActionDontCare;
	pass.colorAttachments[0].storeAction = MTLStoreActionStore;
	id<MTLRenderCommandEncoder> enc = [cb renderCommandEncoderWithDescriptor:pass];
	[enc setRenderPipelineState:pipe];
	[enc setFragmentBytes:&u length:sizeof u atIndex:0];
	[enc setFragmentTexture:src atIndex:0];
	[enc setFragmentTexture:pano_tex atIndex:1];
	[enc setFragmentTexture:pano_time atIndex:2];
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
		os_unfair_lock_lock(&stats_lock);
		acc.warp_n++;
		acc.warp_ms += ms;
		acc.warp_max = fmax(acc.warp_max, ms);
		os_unfair_lock_unlock(&stats_lock);
	}];
	[cb presentDrawable:drawable];
	[cb commit];

	os_unfair_lock_lock(&stats_lock);
	acc.ticks++;
	os_unfair_lock_unlock(&stats_lock);
}
@end

// Rolls the one-second counters and logs them every 2 s when logging is on.
// [Claude Opus 5.5, 2026-12-22]
static void log_stats(void)
{
	double now = now_s();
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
	ts_model m = model_get();
	ts_log("warp %.1f Hz, game %.1f fps | warp GPU %.3f ms avg %.3f max | per-frame GPU %.3f ms, CPU %.2f ms | "
	       "gain x %.4f y %.4f deg/count, hfov %.1f, latency %.0f ms, active %d, holds %d",
	       shown_warp_hz, shown_src_hz, shown.warp_n ? shown.warp_ms / shown.warp_n : 0, shown.warp_max,
	       shown.proc_n ? shown.proc_ms / shown.proc_n : 0, shown.proc_n ? shown.learn_ms / shown.proc_n : 0,
	       m.gx * 180 / M_PI, m.gy * 180 / M_PI, m.hfov * 180 / M_PI, m.latency * 1000, m.active,
	       atomic_load(&holds));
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
	else
		ts_log("unknown option %s", key);
}

// Reads one value by name; NAN for an unknown name. [Claude Opus 5.5, 2026-12-22]
__attribute__((visibility("default"))) double turn_smoothing_get(const char *key)
{
	ts_model m = model_get();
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
	return NAN;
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

// Opt-in: nothing is hooked unless ROSETTAISH_TURNSMOOTHING=1. Only CAMetalLayer's
// nextDrawable is hooked here; the rest waits for the game's first drawable.
// [Claude Opus 5.5, 2026-12-22]
__attribute__((constructor)) static void turn_smoothing_load(void)
{
	const char *on = getenv("ROSETTAISH_TURNSMOOTHING");
	if (on == NULL || strcmp(on, "1") != 0)
		return;
	Class layer = objc_getClass("CAMetalLayer");
	if (layer == Nil || !interpose(layer, "nextDrawable", (IMP)hook_next_drawable, (IMP *)&next_next_drawable)) {
		ts_log("CAMetalLayer nextDrawable not found, not loaded");
		return;
	}
	ts_t0 = now_s() - 1.0;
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
		debug_file = fopen(dbg, "w");
	atomic_store(&ts_enabled, 1);
	ts_log("loaded in pid %d (%s), crop %.0f%%, history %d", getpid(), getprogname(), ts_crop * 100,
	       atomic_load(&ts_history));
}
