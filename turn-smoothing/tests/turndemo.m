// Standalone Metal test app for turn smoothing: a stand-in "game" that draws a skybox-like
// world at a low frame rate (30 fps by default) and turns its camera with the mouse.
// Why a skybox: every pixel is a pure direction, so a camera turn is a pure rotation and
// the warp should match the true picture exactly; the only errors left are the warp's.
// Run with the warp injected: DYLD_INSERT_LIBRARIES=out/turn-smoothing.dylib ROSETTAISH_TURNSMOOTHING=1.
// --auto N posts scripted mouse moves for N seconds, takes snapshots of every edge mode
// (and of the true picture at the same moment), prints learned vs true values and exits.
// TURNDEMO_VERBOSE=1 prints each frame's camera sample and commit time.
// --hud none|separate|shared|offscreen draws a HUD (crosshair, round minimap turning with
// the camera, changing text, a see-through panel with a solid health bar): in its own final
// pass, in the scene's pass, or in an offscreen picture blitted to the screen. Ground-truth
// HUD masks score the warp's two HUD masks. --draws N adds N empty draws per frame to time
// the warp's draw-call hooks. [Claude Opus 5.5, 2026-12-22]
// --check-policy [dylib] runs the windowless checks of the per-game switch instead, and
// <program> --check-hooks on|off|log|frames is the second process they start (policy_check.m). The warp now
// needs a game folder without anti-cheat files: set STEAM_COMPAT_INSTALL_PATH to one.
// [Claude Opus 5.6, 2026-12-23]

#import <AppKit/AppKit.h>
#import <CoreText/CoreText.h>
#import <ImageIO/ImageIO.h>
#import <Metal/Metal.h>
#import <QuartzCore/QuartzCore.h>
#import <simd/simd.h>

#import <dlfcn.h>
#import <math.h>
#import <os/lock.h>
#import <stdatomic.h>

#import "policy_check.h"

static double opt_pitch_amp = 400;
static double opt_fps = 30, opt_hfov = 90, opt_gain = 0.06, opt_latency_ms = 5, opt_auto = 0;
static const char *opt_snap_dir;
static atomic_int opt_hud = 1;       // 0 none, 1 separate pass, 2 shared pass, 3 offscreen + blit
static int opt_null_draws;
static const char *const hud_names[] = {"none", "separate", "shared", "offscreen"};

// The true camera, integrated like a game does: yaw wraps, pitch stops at +-89 degrees.
// Why a lock: the main thread turns it, the render thread reads it. [Claude Opus 5.5, 2026-12-22]
static os_unfair_lock cam_lock = OS_UNFAIR_LOCK_INIT;
static double cam_yaw, cam_pitch;
static atomic_int menu_mode;
static int holds_before_menu;     // mouse moves a cursor, the camera stays (tests the hold)
static atomic_int running = 1;
static atomic_int fps_milli;
static double lat_sum;          // camera sample to commit, render thread only
static atomic_int lat_avg_micro;
static os_unfair_lock gpu_lock = OS_UNFAIR_LOCK_INIT;
static double game_gpu_sum;     // the game's own command buffers, which carry the warp's copy
static int game_gpu_n;
static double encode_cpu_sum;   // render thread CPU from command buffer to commit (hook overhead)
static int encode_n;

// CPU time of the calling thread. [Claude Opus 5.5, 2026-12-22]
static double thread_cpu(void)
{
	struct timespec ts;
	clock_gettime(CLOCK_THREAD_CPUTIME_ID, &ts);
	return ts.tv_sec + ts.tv_nsec * 1e-9;
}

static void (*ts_set)(const char *, double);
static double (*ts_get)(const char *);
static void (*ts_snapshot)(const char *);
static int (*ts_hud_grid)(const char *, uint8_t *);

// The stand-in world: hashed colour cells every 10 degrees with fine noise (texture for
// the warp's motion matching), white pillars every 45 degrees and a dark horizon. The HUD
// has its own shader (hud_fs), drawn with blending; null_vs/null_fs make empty draws.
// [Claude Opus 5.5, 2026-12-22]
static NSString *const shader_source = @R"MSL(
#include <metal_stdlib>
using namespace metal;
struct DU { float3x3 cam; float2 size; float focal; float hud; };
struct VOut { float4 pos [[position]]; float2 uv; };
vertex VOut demo_vs(uint vid [[vertex_id]])
{
	float2 p = float2((vid << 1) & 2, vid & 2);
	VOut o; o.pos = float4(p * 2.0 - 1.0, 0.0, 1.0); o.uv = float2(p.x, 1.0 - p.y); return o;
}
static float hash(float2 p) { return fract(sin(dot(p, float2(127.1, 311.7))) * 43758.5453); }
static float noise(float2 p)
{
	float2 i = floor(p), f = fract(p); f = f * f * (3.0 - 2.0 * f);
	return mix(mix(hash(i), hash(i + float2(1, 0)), f.x), mix(hash(i + float2(0, 1)), hash(i + float2(1, 1)), f.x), f.y);
}
static float3 hsv(float h, float s, float v)
{
	float3 k = fract(float3(h) + float3(0.0, 2.0 / 3.0, 1.0 / 3.0)) * 6.0 - 3.0;
	return v * mix(float3(1.0), clamp(abs(k) - 1.0, 0.0, 1.0), s);
}
fragment float4 demo_fs(VOut in [[stage_in]], constant DU &u [[buffer(0)]])
{
	float2 px = (in.uv - 0.5) * u.size;
	float3 d = normalize(u.cam * float3(px.x, -px.y, u.focal));
	float yaw = atan2(d.x, d.z) * 57.29578, pitch = asin(clamp(d.y, -1.0, 1.0)) * 57.29578;
	float2 a = float2(yaw, pitch);
	float3 c = hsv(hash(floor(a / 10.0)), 0.55, 0.75) * (0.7 + 0.6 * noise(a / 1.2));
	float2 g = abs(fract(a / 10.0 + 0.5) - 0.5) * 10.0;
	c = mix(c, float3(0.05), (1.0 - smoothstep(0.08, 0.2, min(g.x, g.y))) * 0.8);
	if (abs(fract(yaw / 45.0 + 0.5) - 0.5) * 45.0 < 1.2) c = float3(1.0, 1.0, 0.9);
	if (abs(pitch) < 0.25) c = float3(0.1, 0.1, 0.1);
	return float4(c, 1.0);
}

struct HU { float4 rect; float2 size; float yaw; uint kind; };
struct HOut { float4 pos [[position]]; float2 local; };
vertex HOut hud_vs(uint vid [[vertex_id]], constant HU &h [[buffer(0)]])
{
	float2 c = float2(vid & 1, vid >> 1);
	float2 uv = mix(h.rect.xy, h.rect.zw, c);
	HOut o; o.pos = float4(uv.x * 2.0 - 1.0, 1.0 - uv.y * 2.0, 0.0, 1.0); o.local = c; return o;
}
fragment float4 hud_fs(HOut in [[stage_in]], constant HU &h [[buffer(0)]], texture2d<float> text [[texture(0)]])
{
	constexpr sampler lin(filter::linear, address::clamp_to_edge);
	float2 ext = (h.rect.zw - h.rect.xy) * h.size;
	float2 q = (in.local - 0.5) * ext;
	if (h.kind == 0) {
		bool bar = (abs(q.x) < 3.0 && abs(q.y) < 26.0) || (abs(q.y) < 3.0 && abs(q.x) < 26.0);
		if (!bar || length(q) < 7.0) discard_fragment();
		return float4(1.0);
	}
	if (h.kind == 1) {
		float r = length(q), R = ext.x * 0.5;
		if (r > R) discard_fragment();
		if (r > R - 7.0) return float4(0.92, 0.92, 0.85, 1.0);
		float c = cos(h.yaw), s = sin(h.yaw);
		float2 p = float2(c * q.x - s * q.y, s * q.x + c * q.y);
		float2 g = abs(fract(p / 46.0 + 0.5) - 0.5) * 46.0;
		float3 col = min(g.x, g.y) < 2.0 ? float3(0.3, 0.85, 0.4) : float3(0.05, 0.16, 0.1);
		if (abs(p.x - 60.0) < 14.0 && abs(p.y + 30.0) < 14.0) col = float3(0.9, 0.6, 0.2);
		if (r < 6.0) col = float3(1.0, 0.95, 0.3);
		return float4(col, 0.92);
	}
	if (h.kind == 2) {
		float a = text.sample(lin, in.local).r;
		if (a < 0.02) discard_fragment();
		return float4(1.0, 0.97, 0.85, a);
	}
	float2 pp = in.local * ext;
	if (pp.x > 18.0 && pp.x < ext.x * 0.72 && pp.y > ext.y * 0.5 && pp.y < ext.y * 0.78)
		return float4(0.85, 0.15, 0.15, 1.0);
	return float4(0.04, 0.05, 0.12, 0.5);
}
vertex float4 null_vs(uint vid [[vertex_id]]) { return float4(2.0, 2.0, 0.0, 1.0); }
fragment float4 null_fs() { return float4(0.0); }
)MSL";

typedef struct {
	simd_float4 rect;
	simd_float2 size;
	float yaw;
	uint32_t kind;
} hud_uniforms;

typedef struct {
	simd_float3x3 cam;
	simd_float2 size;
	float focal, hud;
} demo_uniforms;

// Same rotation convention as turn_smoothing.m: yaw about world up, then pitch. Why a copy:
// the test must not link the library it tests. [Claude Opus 5.5, 2026-12-22]
static simd_float3x3 cam_rot(double yaw, double pitch)
{
	float cy = (float)cos(yaw), sy = (float)sin(yaw), cp = (float)cos(pitch), sp = (float)sin(pitch);
	simd_float3x3 ry = simd_matrix(simd_make_float3(cy, 0, -sy), simd_make_float3(0, 1, 0),
	                               simd_make_float3(sy, 0, cy));
	simd_float3x3 rx = simd_matrix(simd_make_float3(1, 0, 0), simd_make_float3(0, cp, -sp),
	                               simd_make_float3(0, sp, cp));
	return simd_mul(ry, rx);
}

static id<MTLDevice> device;
static id<MTLCommandQueue> queue;
static id<MTLRenderPipelineState> pipe_layer, pipe_bgra, pipe_hud, pipe_null;
static id<MTLTexture> text_tex[2], offscreen;
static atomic_int text_cur;
static CAMetalLayer *game_layer;

// Builds the world pipeline for one pixel format; exits on failure. [Claude Opus 5.5, 2026-12-22]
static id<MTLRenderPipelineState> make_pipe(id<MTLLibrary> lib, MTLPixelFormat fmt)
{
	MTLRenderPipelineDescriptor *d = [MTLRenderPipelineDescriptor new];
	d.vertexFunction = [lib newFunctionWithName:@"demo_vs"];
	d.fragmentFunction = [lib newFunctionWithName:@"demo_fs"];
	d.colorAttachments[0].pixelFormat = fmt;
	NSError *err = nil;
	id<MTLRenderPipelineState> p = [device newRenderPipelineStateWithDescriptor:d error:&err];
	if (!p) {
		fprintf(stderr, "turndemo: pipeline: %s\n", err.localizedDescription.UTF8String);
		exit(1);
	}
	return p;
}

// Pipeline with straight alpha blending (and coverage in alpha) for the HUD.
// [Claude Opus 5.5, 2026-12-22]
static id<MTLRenderPipelineState> make_hud_pipe(id<MTLLibrary> lib, MTLPixelFormat fmt)
{
	MTLRenderPipelineDescriptor *d = [MTLRenderPipelineDescriptor new];
	d.vertexFunction = [lib newFunctionWithName:@"hud_vs"];
	d.fragmentFunction = [lib newFunctionWithName:@"hud_fs"];
	d.colorAttachments[0].pixelFormat = fmt;
	d.colorAttachments[0].blendingEnabled = YES;
	d.colorAttachments[0].sourceRGBBlendFactor = MTLBlendFactorSourceAlpha;
	d.colorAttachments[0].destinationRGBBlendFactor = MTLBlendFactorOneMinusSourceAlpha;
	d.colorAttachments[0].sourceAlphaBlendFactor = MTLBlendFactorOne;
	d.colorAttachments[0].destinationAlphaBlendFactor = MTLBlendFactorOneMinusSourceAlpha;
	NSError *err = nil;
	id<MTLRenderPipelineState> p = [device newRenderPipelineStateWithDescriptor:d error:&err];
	if (!p) {
		fprintf(stderr, "turndemo: HUD pipeline: %s\n", err.localizedDescription.UTF8String);
		exit(1);
	}
	return p;
}

// Renders the HUD text (ammo and score, changing every second) into an alpha texture,
// alternating two so the GPU never reads one being written. [Claude Opus 5.5, 2026-12-22]
static void render_text(int n)
{
	size_t w = 640, h = 80;
	uint8_t *buf = calloc(w * h, 1);
	CGContextRef ctx = CGBitmapContextCreate(buf, w, h, 8, w, NULL, (CGBitmapInfo)kCGImageAlphaOnly);
	CTFontRef font = CTFontCreateWithName(CFSTR("Menlo-Bold"), 40, NULL);
	NSString *str = [NSString stringWithFormat:@"AMMO %02d / 120   SCORE %05d", 30 - n % 31, 1250 + n * 35];
	NSAttributedString *as = [[NSAttributedString alloc]
		initWithString:str
		    attributes:@{
			    (id)kCTFontAttributeName : (__bridge id)font,
			    (id)kCTForegroundColorFromContextAttributeName : @YES
		    }];
	CTLineRef line = CTLineCreateWithAttributedString((__bridge CFAttributedStringRef)as);
	CGContextSetRGBFillColor(ctx, 1, 1, 1, 1);
	CGContextSetTextPosition(ctx, 8, 22);
	CTLineDraw(line, ctx);
	CFRelease(line);
	CFRelease(font);
	CGContextRelease(ctx);
	int next = atomic_load(&text_cur) ^ 1;
	[text_tex[next] replaceRegion:MTLRegionMake2D(0, 0, w, h) mipmapLevel:0 withBytes:buf bytesPerRow:w];
	atomic_store(&text_cur, next);
	free(buf);
}

// Draws the HUD elements in mask (bit 0 crosshair, 1 minimap, 2 text, 3 panel) into an
// open encoder. Sizes are pixels of a 1440-high picture: crosshair at the centre, 300 px
// minimap top right, text top left, 560x150 panel bottom left. w and h are the game
// picture's size, also when drawing a smaller truth mask. [Claude Opus 5.5, 2026-12-22]
static void encode_hud(id<MTLRenderCommandEncoder> enc, double w, double h, double yaw, unsigned mask)
{
	double s = h / 1440.0;
	double r[4][4] = {
		{0.5 - 30 * s / w, 0.5 - 30 * s / h, 0.5 + 30 * s / w, 0.5 + 30 * s / h},
		{1 - 340 * s / w, 40 * s / h, 1 - 40 * s / w, 340 * s / h},
		{50 * s / w, 50 * s / h, 690 * s / w, 130 * s / h},
		{40 * s / w, 1 - 190 * s / h, 600 * s / w, 1 - 40 * s / h},
	};
	[enc setRenderPipelineState:pipe_hud];
	[enc setFragmentTexture:text_tex[atomic_load(&text_cur)] atIndex:0];
	for (uint32_t k = 0; k < 4; k++) {
		if (!(mask & (1u << k)))
			continue;
		hud_uniforms u = {
			.rect = {(float)r[k][0], (float)r[k][1], (float)r[k][2], (float)r[k][3]},
			.size = {(float)w, (float)h},
			.yaw = (float)yaw,
			.kind = k,
		};
		[enc setVertexBytes:&u length:sizeof u atIndex:0];
		[enc setFragmentBytes:&u length:sizeof u atIndex:0];
		[enc drawPrimitives:MTLPrimitiveTypeTriangleStrip vertexStart:0 vertexCount:4];
	}
}

// One full-screen draw of the world for a camera, into an open encoder. [Claude Opus 5.5, 2026-12-22]
static void draw_world(id<MTLRenderCommandEncoder> enc, id<MTLRenderPipelineState> pipe, double w, double h,
                       double yaw, double pitch)
{
	demo_uniforms u = {
		.cam = cam_rot(yaw, pitch),
		.size = {(float)w, (float)h},
		.focal = (float)((w / 2) / tan(opt_hfov * M_PI / 360)),
	};
	[enc setRenderPipelineState:pipe];
	[enc setFragmentBytes:&u length:sizeof u atIndex:0];
	[enc drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:3];
}

// Render pass on one target with a load action (clear means transparent black).
// [Claude Opus 5.5, 2026-12-22]
static MTLRenderPassDescriptor *pass_for(id<MTLTexture> target, MTLLoadAction load)
{
	MTLRenderPassDescriptor *pass = [MTLRenderPassDescriptor renderPassDescriptor];
	pass.colorAttachments[0].texture = target;
	pass.colorAttachments[0].loadAction = load;
	pass.colorAttachments[0].clearColor = MTLClearColorMake(0, 0, 0, 0);
	pass.colorAttachments[0].storeAction = MTLStoreActionStore;
	return pass;
}

// Encodes one frame the way the chosen HUD mode does it: scene pass, then a HUD pass
// (separate), the HUD inside the scene pass (shared), or both into an offscreen picture
// blitted to target (offscreen). [Claude Opus 5.5, 2026-12-22]
static void encode_frame(id<MTLCommandBuffer> cb, id<MTLTexture> target, id<MTLRenderPipelineState> pipe,
                         double yaw, double pitch, int hud)
{
	double w = target.width, h = target.height;
	id<MTLTexture> draw_to = target;
	if (hud == 3) {
		if (offscreen == nil || offscreen.width != target.width || offscreen.height != target.height) {
			MTLTextureDescriptor *d = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:target.pixelFormat
			                                                                            width:target.width
			                                                                           height:target.height
			                                                                        mipmapped:NO];
			d.usage = MTLTextureUsageRenderTarget | MTLTextureUsageShaderRead;
			d.storageMode = MTLStorageModePrivate;
			offscreen = [device newTextureWithDescriptor:d];
		}
		draw_to = offscreen;
	}
	id<MTLRenderCommandEncoder> enc = [cb renderCommandEncoderWithDescriptor:pass_for(draw_to, MTLLoadActionDontCare)];
	draw_world(enc, pipe, w, h, yaw, pitch);
	if (opt_null_draws > 0) {
		[enc setRenderPipelineState:pipe_null];
		for (int i = 0; i < opt_null_draws; i++)
			[enc drawPrimitives:MTLPrimitiveTypePoint vertexStart:0 vertexCount:1];
	}
	if (hud == 2)
		encode_hud(enc, w, h, yaw, 15);
	[enc endEncoding];
	if (hud == 1 || hud == 3) {
		enc = [cb renderCommandEncoderWithDescriptor:pass_for(draw_to, MTLLoadActionLoad)];
		encode_hud(enc, w, h, yaw, 15);
		[enc endEncoding];
	}
	if (hud == 3) {
		id<MTLBlitCommandEncoder> blit = [cb blitCommandEncoder];
		[blit copyFromTexture:offscreen toTexture:target];
		[blit endEncoding];
	}
}

// Ground truth: which 320x180 cells hold the HUD element(s) in mask, from the HUD drawn
// alone at 1280x720 (a cell is HUD when at least 10% of it is covered). [Claude Opus 5.5, 2026-12-22]
static void hud_truth_grid(uint8_t *out, unsigned mask, double yaw)
{
	const int gw = 320, gh = 180, tw = 1280, th = 720;
	MTLTextureDescriptor *d = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatBGRA8Unorm
	                                                                            width:tw
	                                                                           height:th
	                                                                        mipmapped:NO];
	d.usage = MTLTextureUsageRenderTarget;
	d.storageMode = MTLStorageModePrivate;
	id<MTLTexture> tex = [device newTextureWithDescriptor:d];
	id<MTLBuffer> buf = [device newBufferWithLength:tw * th * 4 options:MTLResourceStorageModeShared];
	id<MTLCommandBuffer> cb = [queue commandBuffer];
	id<MTLRenderCommandEncoder> enc = [cb renderCommandEncoderWithDescriptor:pass_for(tex, MTLLoadActionClear)];
	encode_hud(enc, game_layer.drawableSize.width, game_layer.drawableSize.height, yaw, mask);
	[enc endEncoding];
	id<MTLBlitCommandEncoder> blit = [cb blitCommandEncoder];
	[blit copyFromTexture:tex sourceSlice:0 sourceLevel:0 sourceOrigin:MTLOriginMake(0, 0, 0)
	           sourceSize:MTLSizeMake(tw, th, 1) toBuffer:buf destinationOffset:0
	  destinationBytesPerRow:tw * 4 destinationBytesPerImage:tw * th * 4];
	[blit endEncoding];
	[cb commit];
	[cb waitUntilCompleted];
	const uint8_t *px = buf.contents;
	for (int j = 0; j < gh; j++)
		for (int i = 0; i < gw; i++) {
			int sum = 0;
			for (int y = 0; y < 4; y++)
				for (int x = 0; x < 4; x++)
					sum += px[((j * 4 + y) * tw + i * 4 + x) * 4 + 3];
			out[j * gw + i] = sum / 16 >= 26 ? 255 : 0;
		}
}

// Scores one of the warp's masks against the truth: IoU, precision, recall, and the share
// of each element's cells the mask found. [Claude Opus 5.5, 2026-12-22]
static void score_mask(const char *which, double yaw)
{
	static uint8_t got[320 * 180], all[320 * 180], part[4][320 * 180];
	if (!ts_hud_grid || !ts_hud_grid(which, got)) {
		printf("RESULT %s HUD mask: none\n", which);
		return;
	}
	hud_truth_grid(all, 15, yaw);
	for (int k = 0; k < 4; k++)
		hud_truth_grid(part[k], 1u << k, yaw);
	int both = 0, g = 0, t = 0, pk[4] = {0}, tk[4] = {0};
	for (int i = 0; i < 320 * 180; i++) {
		int a = got[i] >= 128, b = all[i] != 0;
		both += a && b;
		g += a;
		t += b;
		for (int k = 0; k < 4; k++)
			if (part[k][i]) {
				tk[k]++;
				pk[k] += a;
			}
	}
	printf("RESULT %s HUD mask vs truth: IoU %.2f, precision %.2f, recall %.2f; found crosshair %.0f%%, minimap "
	       "%.0f%%, text %.0f%%, panel %.0f%%\n",
	       which, (double)both / (g + t - both), g ? (double)both / g : 0, t ? (double)both / t : 0,
	       100.0 * pk[0] / tk[0], 100.0 * pk[1] / tk[1], 100.0 * pk[2] / tk[2], 100.0 * pk[3] / tk[3]);
}

static void write_png(id<MTLBuffer> buf, NSUInteger w, NSUInteger h, NSString *path);

// Renders the true picture for the current camera into a PNG, to compare with the warp's
// snapshot of the same moment. [Claude Opus 5.5, 2026-12-22]
static void snapshot_truth(const char *path)
{
	os_unfair_lock_lock(&cam_lock);
	double yaw = cam_yaw, pitch = cam_pitch;
	os_unfair_lock_unlock(&cam_lock);
	NSUInteger w = (NSUInteger)game_layer.drawableSize.width, h = (NSUInteger)game_layer.drawableSize.height;
	MTLTextureDescriptor *d = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatBGRA8Unorm
	                                                                            width:w
	                                                                           height:h
	                                                                        mipmapped:NO];
	d.usage = MTLTextureUsageRenderTarget;
	d.storageMode = MTLStorageModePrivate;
	id<MTLTexture> tex = [device newTextureWithDescriptor:d];
	id<MTLBuffer> buf = [device newBufferWithLength:w * h * 4 options:MTLResourceStorageModeShared];
	id<MTLCommandBuffer> cb = [queue commandBuffer];
	encode_frame(cb, tex, pipe_bgra, yaw, pitch, atomic_load(&opt_hud) ? 1 : 0);
	id<MTLBlitCommandEncoder> blit = [cb blitCommandEncoder];
	[blit copyFromTexture:tex sourceSlice:0 sourceLevel:0 sourceOrigin:MTLOriginMake(0, 0, 0)
	           sourceSize:MTLSizeMake(w, h, 1) toBuffer:buf destinationOffset:0
	  destinationBytesPerRow:w * 4 destinationBytesPerImage:w * h * 4];
	[blit endEncoding];
	[cb commit];
	[cb waitUntilCompleted];
	NSString *where = @(path);
	dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{ write_png(buf, w, h, where); });
}

// PNG from a BGRA8 buffer, on a background queue so the main thread (and the warp's
// display tick on it) is not held up. [Claude Opus 5.5, 2026-12-22]
static void write_png(id<MTLBuffer> buf, NSUInteger w, NSUInteger h, NSString *path)
{
	CGColorSpaceRef cs = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
	CGDataProviderRef dp = CGDataProviderCreateWithData(NULL, buf.contents, w * h * 4, NULL);
	CGImageRef img = CGImageCreate(w, h, 8, 32, w * 4, cs,
	                               kCGBitmapByteOrder32Little | (CGBitmapInfo)kCGImageAlphaNoneSkipFirst, dp,
	                               NULL, false, kCGRenderingIntentDefault);
	CGImageDestinationRef dst = CGImageDestinationCreateWithURL(
		(__bridge CFURLRef)[NSURL fileURLWithPath:path], CFSTR("public.png"), 1, NULL);
	CGImageDestinationAddImage(dst, img, NULL);
	CGImageDestinationFinalize(dst);
	CFRelease(dst);
	CGImageRelease(img);
	CGDataProviderRelease(dp);
	CGColorSpaceRelease(cs);
}

// The "game loop": sample the camera, spend opt_latency_ms like a frame's CPU work, draw,
// present through a command buffer (the path the warp hooks), then sleep to the frame cap.
// [Claude Opus 5.5, 2026-12-22]
static void render_loop(void)
{
	uint64_t frames = 0;
	double since = CACurrentMediaTime(), text_since = since;
	int text_n = 0;
	render_text(0);
	while (atomic_load(&running)) {
		double start = CACurrentMediaTime();
		os_unfair_lock_lock(&cam_lock);
		double yaw = cam_yaw, pitch = cam_pitch;
		os_unfair_lock_unlock(&cam_lock);
		if (opt_latency_ms > 0)
			usleep((useconds_t)(opt_latency_ms * 1000));
		@autoreleasepool {
			id<CAMetalDrawable> drawable = [game_layer nextDrawable];
			if (drawable) {
				if (CACurrentMediaTime() - text_since >= 1) {
					render_text(++text_n);
					text_since = CACurrentMediaTime();
				}
				double e0 = thread_cpu();
				id<MTLCommandBuffer> cb = [queue commandBuffer];
				encode_frame(cb, drawable.texture, pipe_layer, yaw, pitch, atomic_load(&opt_hud));
				[cb addCompletedHandler:^(id<MTLCommandBuffer> done) {
					os_unfair_lock_lock(&gpu_lock);
					game_gpu_sum += done.GPUEndTime - done.GPUStartTime;
					game_gpu_n++;
					os_unfair_lock_unlock(&gpu_lock);
				}];
				[cb presentDrawable:drawable];
				[cb commit];
				encode_cpu_sum += thread_cpu() - e0;
				encode_n++;
				lat_sum += CACurrentMediaTime() - start;
				if (getenv("TURNDEMO_VERBOSE"))
					fprintf(stderr, "F %.6f %.6f\n", start, CACurrentMediaTime());
				frames++;
			}
		}
		double now = CACurrentMediaTime();
		if (now - since >= 1) {
			atomic_store(&fps_milli, (int)(frames / (now - since) * 1000));
			if (frames)
				atomic_store(&lat_avg_micro, (int)(lat_sum / frames * 1e6));
			if (getenv("TURNDEMO_VERBOSE"))
				fprintf(stderr, "turndemo: %llu frames, sample to commit %.1f ms\n", frames, lat_sum / frames * 1000);
			lat_sum = 0;
			frames = 0;
			since = now;
		}
		double next = start + 1.0 / opt_fps;
		if (next > now)
			usleep((useconds_t)((next - now) * 1e6));
	}
}

// Turns the true camera from a mouse delta (skipped in menu mode). [Claude Opus 5.5, 2026-12-22]
static void apply_mouse(double dx, double dy)
{
	if (atomic_load(&menu_mode))
		return;
	double g = opt_gain * M_PI / 180;
	os_unfair_lock_lock(&cam_lock);
	cam_yaw = remainder(cam_yaw + g * dx, 2 * M_PI);
	cam_pitch = fmin(fmax(cam_pitch - g * dy, -89 * M_PI / 180), 89 * M_PI / 180);
	os_unfair_lock_unlock(&cam_lock);
}

// Posts one synthetic mouse move into the app's event queue, as a real mouse would arrive.
// Why CGEvent: NSEvent has no public constructor that sets deltaX/deltaY. [Claude Opus 5.5, 2026-12-22]
static void post_mouse(int dx, int dy)
{
	CGEventRef ev = CGEventCreateMouseEvent(NULL, kCGEventMouseMoved, CGPointMake(400, 400), kCGMouseButtonLeft);
	CGEventSetIntegerValueField(ev, kCGMouseEventDeltaX, dx);
	CGEventSetIntegerValueField(ev, kCGMouseEventDeltaY, dy);
	NSEvent *e = [NSEvent eventWithCGEvent:ev];
	CFRelease(ev);
	[NSApp postEvent:e atStart:NO];
}

// The game's view, backed by a CAMetalLayer like Wine's Metal views. [Claude Opus 5.5, 2026-12-22]
@interface GameView : NSView
@end

@implementation GameView
- (CALayer *)makeBackingLayer
{
	CAMetalLayer *l = [CAMetalLayer layer];
	l.device = device;
	l.pixelFormat = MTLPixelFormatBGRA8Unorm;
	return l;
}
- (BOOL)acceptsFirstResponder { return YES; }
// Click captures the mouse the way games do (cursor hidden and detached). [Claude Opus 5.5, 2026-12-22]
- (void)mouseDown:(NSEvent *)e
{
	CGAssociateMouseAndMouseCursorPosition(false);
	[NSCursor hide];
}
// Keys: Esc frees the mouse, w warp, h history, t tint, [ ] crop, m menu mode, u HUD drawing
// mode, q quit.
// [Claude Opus 5.5, 2026-12-22]
- (void)keyDown:(NSEvent *)e
{
	NSString *k = e.charactersIgnoringModifiers;
	if (e.keyCode == 53) {
		CGAssociateMouseAndMouseCursorPosition(true);
		[NSCursor unhide];
	} else if (!ts_set) {
		return;
	} else if ([k isEqual:@"w"]) {
		ts_set("enabled", !ts_get("enabled"));
	} else if ([k isEqual:@"h"]) {
		ts_set("history", !ts_get("history"));
	} else if ([k isEqual:@"t"]) {
		static int tint;
		ts_set("tint", tint = !tint);
	} else if ([k isEqual:@"["]) {
		ts_set("crop", ts_get("crop") - 0.01);
	} else if ([k isEqual:@"]"]) {
		ts_set("crop", ts_get("crop") + 0.01);
	} else if ([k isEqual:@"m"]) {
		atomic_store(&menu_mode, !atomic_load(&menu_mode));
	} else if ([k isEqual:@"u"]) {
		atomic_store(&opt_hud, (atomic_load(&opt_hud) + 1) % 4);
	}
	if ([k isEqual:@"q"])
		[NSApp terminate:nil];
}
@end

// The scripted test, 28 s in all. Why that short: with the session locked, macOS turns the
// display off again about 30 s after it was woken, and display links stop with it.
// Phases (seconds): 0-7 learn with sine turns; 7-9 still (HUD text detection); then four
// 4 s blocks, each a quick flick right and back (45 degrees each way) with a snapshot
// mid-turn and while turning back: A tint+history, B tint without history, C 10% crop,
// D defaults; 25-27.5 menu mode, where the mouse moves but the camera does not, to check
// the hold. At the end the HUD masks are scored. [Claude Opus 5.5, 2026-12-22]
@interface Script : NSObject
@property double start, carry_x, carry_y;
@property unsigned shots;   // bit per snapshot already taken
@end

@implementation Script
// Asks the warp for a snapshot and renders the true picture beside it. [Claude Opus 5.5, 2026-12-22]
- (void)snap:(const char *)name
{
	if (!opt_snap_dir || !ts_snapshot)
		return;
	char path[1024];
	snprintf(path, sizeof path, "%s/%s-warp.png", opt_snap_dir, name);
	ts_snapshot(path);
	snprintf(path, sizeof path, "%s/%s-truth.png", opt_snap_dir, name);
	snapshot_truth(path);
}

// One 4 ms step of the script: mouse speed for this moment, settings, snapshots, end.
// [Claude Opus 5.5, 2026-12-22]
- (void)step:(NSTimer *)timer
{
	double t = CACurrentMediaTime() - self.start;
	double vx = 0, vy = 0;      // mouse counts per second
	if (t < 7) {
		vx = 1500 * sin(2 * M_PI * t / 1.7) * (0.5 + 0.5 * sin(2 * M_PI * t / 5.3));
		vy = opt_pitch_amp * sin(2 * M_PI * t / 2.3);
	} else if (t < 9) {
		vx = vy = 0;   // still camera: HUD text detection
	} else if (t < 25) {
		int block = (int)((t - 9) / 4);
		double bt = fmod(t - 9, 4);
		static int set_block = -1;
		if (block != set_block && ts_set) {
			set_block = block;
			ts_set("tint", block < 2);
			ts_set("history", block != 1);
			ts_set("crop", block == 2 ? 0.10 : 0.03);
		}
		// a quick flick: 45 degrees right and back at 180 deg/s, so areas revealed on the
		// way back were seen within the history's 250 ms
		if (bt >= 1.0 && bt < 1.25)
			vx = 3000;
		else if (bt >= 1.25 && bt < 1.5)
			vx = -3000;
		static const char *names[] = {"A-tint-history", "B-tint-stretch-only", "C-crop10", "D-default"};
		char name[64];
		unsigned first = 1u << (block * 2), second = 1u << (block * 2 + 1);
		if (bt >= 1.15 && !(self.shots & first)) {
			self.shots |= first;
			snprintf(name, sizeof name, "%s-1-turning", names[block]);
			[self snap:name];
		}
		// 50 ms after reversing: what the turn back reveals was seen ~100 ms ago, inside the
		// history's 250 ms (at a steady speed its age is twice the time since reversing)
		if (bt >= 1.30 && !(self.shots & second)) {
			self.shots |= second;
			snprintf(name, sizeof name, "%s-2-turning-back", names[block]);
			[self snap:name];
		}
	} else if (t < 27.5) {
		if (!atomic_exchange(&menu_mode, 1) && ts_get) {
			holds_before_menu = (int)ts_get("holds");
			// score the HUD masks now: the menu phase comes after
			os_unfair_lock_lock(&cam_lock);
			double yaw = cam_yaw;
			os_unfair_lock_unlock(&cam_lock);
			score_mask("exact", yaw);
			score_mask("vision", yaw);
			printf("RESULT Vision mask vs exact mask (at 25 s): IoU %.2f precision %.2f recall %.2f\n",
			       ts_get("mask_iou"), ts_get("mask_precision"), ts_get("mask_recall"));
		}
		vx = 1500 * sin(2 * M_PI * t / 1.1);
	} else {
		atomic_store(&menu_mode, 0);
	}

	if (t >= opt_auto) {
		[timer invalidate];
		if (ts_get) {
			printf("RESULT gain_x learned %.4f true %.4f deg/count\n", ts_get("gain_x"), opt_gain);
			printf("RESULT gain_y learned %.4f true %.4f deg/count\n", ts_get("gain_y"), -opt_gain);
			printf("RESULT hfov learned %.1f true %.1f deg\n", ts_get("hfov"), opt_hfov);
			printf("RESULT latency learned %.0f ms, true camera sample to commit %.1f ms\n",
			       ts_get("latency_ms"), atomic_load(&lat_avg_micro) / 1000.0);
			printf("RESULT holds: %d while turning (should be 0), %d in the menu phase (25-27.5 s)\n",
			       holds_before_menu, (int)ts_get("holds") - holds_before_menu);
			printf("RESULT warp %.1f Hz, game %.1f fps, warp GPU %.3f ms avg %.3f ms max, per-frame GPU %.3f ms, "
			       "per-frame CPU %.2f ms\n",
			       ts_get("warp_hz"), ts_get("src_hz"), ts_get("warp_gpu_ms"), ts_get("warp_gpu_max_ms"),
			       ts_get("frame_gpu_ms"), ts_get("frame_cpu_ms"));
			static const char *used[] = {"no HUD mask", "the exact mask", "the Vision mask"};
			printf("RESULT HUD drawn %s; warp used %s; pre-HUD boundary armed %d\n", hud_names[atomic_load(&opt_hud)],
			       used[(int)ts_get("hud_used") % 3], (int)ts_get("boundary"));
			printf("RESULT Vision: %d flow updates, %.1f ms wall, %.1f ms CPU calling thread, %.1f ms CPU process, "
			       "%.2f ms GPU process; %d text runs, %.1f ms wall, %.1f ms CPU process, %.2f ms GPU\n",
			       (int)ts_get("vision_updates"), ts_get("vision_ms"), ts_get("vision_cpu_ms"),
			       ts_get("vision_proc_cpu_ms"), ts_get("vision_gpu_ms"), (int)ts_get("text_runs"), ts_get("text_ms"),
			       ts_get("text_proc_cpu_ms"), ts_get("text_gpu_ms"));
			printf("RESULT Vision mask vs exact mask (end): IoU %.2f precision %.2f recall %.2f; %d updates ignored as "
			       "menus\n",
			       ts_get("mask_iou"), ts_get("mask_precision"), ts_get("mask_recall"), (int)ts_get("vision_ignored"));
		} else {
			printf("RESULT the turn smoothing library is not loaded\n");
		}
		os_unfair_lock_lock(&gpu_lock);
		printf("RESULT game command buffer GPU %.3f ms avg over %d frames; encode CPU %.3f ms per frame (%d extra "
		       "draws)\n",
		       game_gpu_n ? game_gpu_sum / game_gpu_n * 1000 : 0, game_gpu_n,
		       encode_n ? encode_cpu_sum / encode_n * 1000 : 0, opt_null_draws);
		os_unfair_lock_unlock(&gpu_lock);
		report_warp_traces();
		fflush(stdout);
		dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.5 * NSEC_PER_SEC)), dispatch_get_main_queue(),
		               ^{ [NSApp terminate:nil]; });
		return;
	}

	// 250 Hz of whole counts, carrying the remainder like a real mouse's sensor
	double ex = vx / 250 + self.carry_x, ey = vy / 250 + self.carry_y;
	int ix = (int)lround(ex), iy = (int)lround(ey);
	self.carry_x = ex - ix;
	self.carry_y = ey - iy;
	if (ix || iy)
		post_mouse(ix, iy);
}
@end

// "--name value" from the command line, or fallback. [Claude Opus 5.5, 2026-12-22]
static double arg_num(int argc, char **argv, const char *name, double fallback)
{
	for (int i = 1; i + 1 < argc; i++)
		if (!strcmp(argv[i], name))
			return atof(argv[i + 1]);
	return fallback;
}

// Window, Metal, the render thread, the title bar stats and, with --auto, the script.
// The warp's API is looked up with dlsym so the app also runs without it. [Claude Opus 5.5, 2026-12-22]
int main(int argc, char **argv)
{
	@autoreleasepool {
		if (argc >= 2 && !strcmp(argv[1], "--check-policy"))
			return policy_check(argv[0], argc >= 3 ? argv[2] : NULL);
		if (argc >= 4 && !strcmp(argv[2], "--check-hooks"))   // argv[1] is a stand-in program
			return hooks_check(argv[3]);
		count_mouse_monitors();
		opt_fps = arg_num(argc, argv, "--fps", opt_fps);
		opt_hfov = arg_num(argc, argv, "--hfov", opt_hfov);
		opt_gain = arg_num(argc, argv, "--gain", opt_gain);
		opt_latency_ms = arg_num(argc, argv, "--latency", opt_latency_ms);
		opt_auto = arg_num(argc, argv, "--auto", 0);
		opt_pitch_amp = arg_num(argc, argv, "--pitch", opt_pitch_amp);
		opt_null_draws = (int)arg_num(argc, argv, "--draws", 0);
		for (int i = 1; i + 1 < argc; i++) {
			if (!strcmp(argv[i], "--snap"))
				opt_snap_dir = argv[i + 1];
			if (!strcmp(argv[i], "--hud"))
				for (int k = 0; k < 4; k++)
					if (!strcmp(argv[i + 1], hud_names[k]))
						atomic_store(&opt_hud, k);
		}

		ts_set = (void (*)(const char *, double))dlsym(RTLD_DEFAULT, "turn_smoothing_set");
		ts_get = (double (*)(const char *))dlsym(RTLD_DEFAULT, "turn_smoothing_get");
		ts_snapshot = (void (*)(const char *))dlsym(RTLD_DEFAULT, "turn_smoothing_snapshot");
		ts_hud_grid = (int (*)(const char *, uint8_t *))dlsym(RTLD_DEFAULT, "turn_smoothing_hud_grid");
		printf("turndemo: %s, game %.0f fps, hfov %.0f, gain %.3f deg/count\n",
		       ts_set ? "turn smoothing library loaded" : "turn smoothing library NOT loaded", opt_fps, opt_hfov, opt_gain);

		device = MTLCreateSystemDefaultDevice();
		queue = [device newCommandQueue];
		NSError *err = nil;
		id<MTLLibrary> lib = [device newLibraryWithSource:shader_source options:nil error:&err];
		if (!lib) {
			fprintf(stderr, "turndemo: shaders: %s\n", err.localizedDescription.UTF8String);
			return 1;
		}
		pipe_layer = make_pipe(lib, MTLPixelFormatBGRA8Unorm);
		pipe_bgra = pipe_layer;
		pipe_hud = make_hud_pipe(lib, MTLPixelFormatBGRA8Unorm);
		MTLRenderPipelineDescriptor *nd = [MTLRenderPipelineDescriptor new];
		nd.vertexFunction = [lib newFunctionWithName:@"null_vs"];
		nd.fragmentFunction = [lib newFunctionWithName:@"null_fs"];
		nd.colorAttachments[0].pixelFormat = MTLPixelFormatBGRA8Unorm;
		nd.inputPrimitiveTopology = MTLPrimitiveTopologyClassPoint;
		pipe_null = [device newRenderPipelineStateWithDescriptor:nd error:&err];
		MTLTextureDescriptor *td = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatR8Unorm
		                                                                             width:640
		                                                                            height:80
		                                                                         mipmapped:NO];
		text_tex[0] = [device newTextureWithDescriptor:td];
		text_tex[1] = [device newTextureWithDescriptor:td];

		[NSApplication sharedApplication];
		NSApp.activationPolicy = NSApplicationActivationPolicyRegular;
		NSWindow *win = [[NSWindow alloc] initWithContentRect:NSMakeRect(80, 80, 1280, 720)
		                                            styleMask:NSWindowStyleMaskTitled | NSWindowStyleMaskClosable
		                                              backing:NSBackingStoreBuffered
		                                                defer:NO];
		win.title = @"turn smoothing demo";
		win.acceptsMouseMovedEvents = YES;
		GameView *view = [[GameView alloc] initWithFrame:win.contentLayoutRect];
		view.wantsLayer = YES;
		win.contentView = view;
		game_layer = (CAMetalLayer *)view.layer;
		game_layer.drawableSize = [view convertSizeToBacking:view.bounds.size];
		[win makeKeyAndOrderFront:nil];
		[win makeFirstResponder:view];
		[NSApp activateIgnoringOtherApps:YES];

		[NSEvent addLocalMonitorForEventsMatchingMask:NSEventMaskMouseMoved | NSEventMaskLeftMouseDragged
		                                      handler:^NSEvent *(NSEvent *e) {
			                                      apply_mouse(e.deltaX, e.deltaY);
			                                      return e;
		                                      }];

		[NSThread detachNewThreadWithBlock:^{ render_loop(); }];

		[NSTimer scheduledTimerWithTimeInterval:0.5 repeats:YES block:^(NSTimer *t) {
			if (ts_get)
				win.title = [NSString stringWithFormat:@"game %.1f fps | warp %.0f Hz %.2f ms | gain %.4f (true %.4f) | "
				                                       @"hfov %.1f (true %.0f) | lat %.0f ms | crop %.0f%% | hist %d | "
				                                       @"HUD %s, mask %d",
				                                       atomic_load(&fps_milli) / 1000.0, ts_get("warp_hz"),
				                                       ts_get("warp_gpu_ms"), ts_get("gain_x"), opt_gain,
				                                       ts_get("hfov"), opt_hfov, ts_get("latency_ms"),
				                                       ts_get("crop") * 100, (int)ts_get("history"),
				                                       hud_names[atomic_load(&opt_hud)], (int)ts_get("hud_used")];
		}];

		if (opt_auto > 0) {
			Script *s = [Script new];
			s.start = CACurrentMediaTime() + 1.0;
			dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1.0 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
				[NSTimer scheduledTimerWithTimeInterval:1.0 / 250 target:s selector:@selector(step:) userInfo:nil
				                                repeats:YES];
			});
		}
		[NSApp run];
		atomic_store(&running, 0);
	}
	return 0;
}
