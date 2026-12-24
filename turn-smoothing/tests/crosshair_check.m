// Checks that the crosshair stays still, without a window. A stand-in game draws a world and
// a crosshair in one pass, through the real library, and turns its camera with the same
// mouse counts the library gets. The library's mask and its turned picture are then read
// back and compared with what they must be. [Claude Opus 5.6, 2026-12-24]

#import <Metal/Metal.h>
#import <QuartzCore/QuartzCore.h>
#import <simd/simd.h>

#import <mach/mach.h>
#import <math.h>

#import "policy_check.h"

#define W 2560
#define H 1440
#define GAIN 0.06          // degrees per mouse count
#define FOV 90.0

enum { NONE, THIN1, THIN2, CROSS3, DOT, OUTLINE, GLASS, CIRCLE, SOFT, SIGHT, WEAPON, TEE };
enum { SMOOTH, FLAT, BUSY };
#define NO_WEAPON 1000
enum { DETAILED, PLAIN };

static NSString *const source = @R"MSL(
#include <metal_stdlib>
using namespace metal;
struct U { float3x3 cam; float2 size; float focal; float grow; float4 colour; int kind; int world; int part; float grain; float seed; float tip; int skin; };
struct V { float4 pos [[position]]; };
vertex V cv(uint i [[vertex_id]])
{
	V o; o.pos = float4(float2((i << 1) & 2, i & 2) * 2.0 - 1.0, 0.0, 1.0); return o;
}
static float hash(float2 p) { return fract(sin(dot(p, float2(127.1, 311.7))) * 43758.5453); }
static float noise(float2 p)
{
	float2 i = floor(p), f = fract(p); f = f * f * (3.0 - 2.0 * f);
	return mix(mix(hash(i), hash(i + float2(1, 0)), f.x), mix(hash(i + float2(0, 1)), hash(i + float2(1, 1)), f.x), f.y);
}
// Detailed: coloured cells with coarse and fine noise, white pillars, a dark horizon (a
// horizon stays in place on a level turn, like a crosshair). Plain: a sky that only gets
// a little darker upwards.
static float3 world(float3 d, int kind)
{
	float2 a = float2(atan2(d.x, d.z), asin(clamp(d.y, -1.0, 1.0))) * 57.29578;
	if (kind == 1) return float3(0.35, 0.5, 0.75) - 0.001 * a.y;
	float h = hash(floor(a / 10.0));
	float3 c = (0.45 + 0.35 * float3(h, fract(h * 7.0), fract(h * 13.0))) * (0.55 + 0.5 * noise(a / 1.2) + 0.3 * noise(a * 4.0));
	if (abs(fract(a.x / 45.0 + 0.5) - 0.5) * 45.0 < 0.6) c = float3(1.0, 1.0, 0.9);
	if (abs(a.y) < 0.12) c = float3(0.1);
	return c;
}
// Colour and cover of the crosshair at q pixels from the middle. A pixel is in or out:
// its centre decides, so the truth is exact.
static float4 crosshair(float2 q, constant U &u)
{
	if (u.kind == 1 || u.kind == 3 || u.kind == 5) q += 0.5;   // an odd width has a middle pixel
	float2 a = abs(q);
	float along = max(a.x, a.y), across = min(a.x, a.y), g = u.grow;
	bool on = false;
	float4 c = u.colour;
	if (u.kind == 1) on = across < 0.5 && along > 6.0 + g && along < 20.0 + g;
	if (u.kind == 2) on = across < 1.1 && along > 6.0 + g && along < 20.0 + g;
	if (u.kind == 3) on = across < 1.5 && along > 5.0 + g && along < 26.0 + g;
	if (u.kind == 4) on = length(q) < 2.6;
	if (u.kind == 5) {
		on = across < 3.1 && along > 5.0 + g && along < 24.0 + g;
		if (!(across < 1.6 && along > 6.5 + g && along < 22.5 + g)) c.rgb = float3(0.0);
	}
	if (u.kind == 6) { on = across < 2.1 && along < 22.0; c.a = 0.5; }
	if (u.kind == 7) on = abs(length(q) - 30.0) < 1.1 || length(q) < 1.6;
	if (u.kind == 8) {   // smooth edges: partly covered pixels all around
		c.a = clamp(2.0 - across, 0.0, 1.0) * clamp(min(along - 5.3, 24.6 - along), 0.0, 1.0);
		on = c.a > 0.0;
	}
	if (u.kind == 9) on = (abs(q.x) < 4.0 && q.y > 3.0 && q.y < 60.0) || (abs(abs(q.x) - 28.0) < 6.0 && q.y > 10.0 && q.y < 60.0) || (abs(q.y - 60.0) < 8.0 && a.x < 34.0);
	if (u.kind == 10) { on = q.y > 40.0 + 0.4 * abs(q.x) && q.x > -60.0; c.rgb = float3(0.2, 0.2, 0.22) + 0.1 * noise(q / 9.0); }
	if (u.kind == 11) on = across < 1.5 && along > 5.0 && along < 26.0 && !(a.y > a.x && q.y < 0.0);
	return on ? c : float4(0.0);
}
// A weapon that comes up to the crosshair from below, its tip u.tip px under the middle, and
// goes on past the window's edge. Alpha says whether it covers q. Busy is the worst case for
// telling its details from a crosshair. [Claude Opus 5.6, 2026-12-24]
static float4 weapon(float2 q, constant U &u)
{
	if (u.tip > 900.0 || q.y <= u.tip + 0.4 * abs(q.x) || q.x < -60.0) return float4(0.0);
	float3 c = float3(0.2, 0.2, 0.22);
	if (u.skin == 0) c += 0.1 * noise(q / 9.0);
	if (u.skin == 2) c = float3(0.1 + 0.6 * hash(floor(q / 3.0)));
	return float4(c, 1.0);
}
fragment float4 cf(V in [[stage_in]], constant U &u [[buffer(0)]])
{
	float2 q = in.pos.xy - u.size * 0.5;
	float4 x = crosshair(q, u);
	if (u.part == 2) { if (x.a == 0.0) discard_fragment(); return x; }
	float4 gun = weapon(q, u);
	if (u.part == 3) return float4(0.0, gun.a, x.a > 0.3 ? 1.0 : 0.0, 1.0);   // blue: crosshair, green: weapon
	float3 d = normalize(u.cam * float3(q.x, -q.y, u.focal));
	float3 c = world(d, u.world);
	if (u.part == 0) c = mix(mix(c, gun.rgb, gun.a), x.rgb, x.a);
	c += u.grain * (hash(floor(in.pos.xy) + u.seed) - 0.5);
	return float4(c, 1.0);
}
)MSL";

typedef struct {
	simd_float3x3 cam;
	simd_float2 size;
	float focal, grow;
	simd_float4 colour;
	int kind, world, part;     // part: 0 both, 1 world only, 2 crosshair only, 3 truth mask
	float grain, seed, tip;
	int skin;
} uniforms;

static id<MTLDevice> device;
static id<MTLCommandQueue> queue;
static id<MTLRenderPipelineState> pipe_solid, pipe_blend;
static CAMetalLayer *layer;
static void (*set)(const char *, double);
static double (*get)(const char *);
static int (*test_read)(const char *, uint8_t *, size_t, int[3]);
static void (*report)(int, NSString *);

static double yaw, pitch;          // the true camera, radians
static int kind, world;
static int own_pass;               // 0 scene's pass, 1 its own, 2 scene's pass and a HUD pass that adds nothing
static double grow, grain, tip = NO_WEAPON;
static int skin;
static int frame_n, turn_n;
static simd_float4 colour;
static double gpu_sum, cpu_sum;
static int gpu_n;

// Same convention as turn_smoothing.m. Why a copy: the test must not link what it tests. [Claude Opus 5.6, 2026-12-24]
static simd_float3x3 rotation(double y, double p)
{
	float cy = (float)cos(y), sy = (float)sin(y), cp = (float)cos(p), sp = (float)sin(p);
	return simd_mul(simd_matrix(simd_make_float3(cy, 0, -sy), simd_make_float3(0, 1, 0), simd_make_float3(sy, 0, cy)),
	                simd_matrix(simd_make_float3(1, 0, 0), simd_make_float3(0, cp, -sp), simd_make_float3(0, sp, cp)));
}

// One pass with the current camera and crosshair; load keeps what is there already. [Claude Opus 5.6, 2026-12-24]
static void encode(id<MTLCommandBuffer> cb, id<MTLTexture> target, int part, int load)
{
	MTLRenderPassDescriptor *pass = [MTLRenderPassDescriptor renderPassDescriptor];
	pass.colorAttachments[0].texture = target;
	pass.colorAttachments[0].loadAction = load ? MTLLoadActionLoad : MTLLoadActionClear;
	pass.colorAttachments[0].storeAction = MTLStoreActionStore;
	id<MTLRenderCommandEncoder> enc = [cb renderCommandEncoderWithDescriptor:pass];
	uniforms u = {rotation(yaw, pitch), {W, H}, (float)(W / 2.0 / tan(FOV * M_PI / 360)), (float)grow, colour, kind, world, part, (float)grain, (float)(frame_n % 97), (float)tip, skin};
	[enc setRenderPipelineState:part == 2 ? pipe_blend : pipe_solid];
	[enc setFragmentBytes:&u length:sizeof u atIndex:0];
	[enc drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:3];
	[enc endEncoding];
}

// The library attaches and resizes its layer on the main thread, so that must run. [Claude Opus 5.6, 2026-12-24]
static void loop(double seconds)
{
	@autoreleasepool {
		[NSRunLoop.mainRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:seconds]];
	}
}

// One game frame through the library, then waits until the library has worked on it, so
// every run sees the same frames. [Claude Opus 5.6, 2026-12-24]
static void frame(void)
{
	double before = get("processed");
	frame_n++;
	@autoreleasepool {
		id<CAMetalDrawable> drawable = [layer nextDrawable];
		if (!drawable)
			return;
		id<MTLCommandBuffer> cb = [queue commandBuffer];
		encode(cb, drawable.texture, own_pass == 1 ? 1 : 0, 0);
		if (own_pass)
			encode(cb, drawable.texture, 2, 1);
		[cb presentDrawable:drawable];
		[cb commit];
	}
	for (double start = CACurrentMediaTime(); get("processed") == before && CACurrentMediaTime() - start < 0.5;)
		loop(0.001);
	gpu_sum += get("last_gpu_ms");
	cpu_sum += get("last_cpu_ms");
	gpu_n++;
}

// Turns the true camera and tells the library the same mouse counts. Why not real mouse
// events: they need a window. [Claude Opus 5.6, 2026-12-24]
static void mouse(int x, int y)
{
	yaw += x * GAIN * M_PI / 180;
	pitch -= y * GAIN * M_PI / 180;
	if (x)
		set("test_mouse_x", x);
	if (y)
		set("test_mouse_y", y);
}

// A picture drawn by the test itself: what the game shows, the world alone, or the truth
// mask. [Claude Opus 5.6, 2026-12-24]
static NSData *own_picture(int part)
{
	MTLTextureDescriptor *d = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatBGRA8Unorm
	                                                                            width:W height:H mipmapped:NO];
	d.usage = MTLTextureUsageRenderTarget;
	d.storageMode = MTLStorageModePrivate;
	id<MTLTexture> tex = [device newTextureWithDescriptor:d];
	id<MTLBuffer> buf = [device newBufferWithLength:W * H * 4 options:MTLResourceStorageModeShared];
	id<MTLCommandBuffer> cb = [queue commandBuffer];
	encode(cb, tex, part, 0);
	id<MTLBlitCommandEncoder> blit = [cb blitCommandEncoder];
	[blit copyFromTexture:tex sourceSlice:0 sourceLevel:0 sourceOrigin:MTLOriginMake(0, 0, 0)
	           sourceSize:MTLSizeMake(W, H, 1) toBuffer:buf destinationOffset:0
	  destinationBytesPerRow:W * 4 destinationBytesPerImage:W * H * 4];
	[blit endEncoding];
	[cb commit];
	[cb waitUntilCompleted];
	return [NSData dataWithBytes:buf.contents length:W * H * 4];
}

// Largest difference of the three colours, 0 to 255. [Claude Opus 5.6, 2026-12-24]
static int apart(const uint8_t *a, const uint8_t *b)
{
	int m = 0;
	for (int i = 0; i < 3; i++)
		m = MAX(m, abs(a[i] - b[i]));
	return m;
}

typedef struct {
	int truth, found, wrong, area;   // mask pixels: real, found of them, world held still, window
	int turned;                      // the picture was turned at all
	int changed;                     // crosshair pixels not shown exactly as the game drew them
	int moved_x, moved_y;            // where the crosshair is now, relative to where it was drawn
	int second, carried;             // pixels of a second crosshair, out of those that could be
	int gun, gun_turned;             // weapon pixels near the middle, and those that went with the world
	double beside;                   // error of the world within 12 px of the crosshair, 0 to 255
} score;

// Reads the mask, then turns the mouse by (x, y) without a new game frame and scores the
// library's picture. The place of the crosshair is searched within 90 px: the shift where
// the crosshair's own pixels fit best. [Claude Opus 5.6, 2026-12-24]
static score measure_inner(int x, int y)
{
	score s = {0};
	NSData *game = own_picture(0), *truth = own_picture(3), *old_world = own_picture(1);
	const uint8_t *g = game.bytes, *t = truth.bytes;
	int at[3] = {0}, side = MAX(128, MIN(640, H / 4)) & ~1;
	NSMutableData *mask = [NSMutableData dataWithLength:(NSUInteger)(side * side * 2)];
	uint8_t *m = mask.mutableBytes;
	int have = test_read("crosshair", m, mask.length, at) && get("crosshair") > 0;
	s.area = side * side;
	int wx = (W - side) / 2, wy = (H - side) / 2;
	for (int j = 0; j < side; j++)
		for (int i = 0; i < side; i++) {
			int real = t[((wy + j) * W + wx + i) * 4] > 127, got = have && m[(j * side + i) * 2] > 127;
			s.truth += real;
			s.found += real && got;
			s.wrong += !real && got;
		}

	double y0 = yaw, p0 = pitch;
	mouse(x, y);
	NSData *now = own_picture(1);
	const uint8_t *n = now.bytes, *w = old_world.bytes;
	double focal = W / 2.0 / tan(FOV * M_PI / 360);
	int sx = (int)lround(-tan(yaw - y0) * focal), sy = (int)lround(tan(pitch - p0) * focal);
	NSMutableData *shown = [NSMutableData dataWithLength:W * H * 4];
	uint8_t *o = shown.mutableBytes;
	if (!test_read("output", o, shown.length, at))
		return s;
	#define AT(p, i, j) ((p) + ((j) * W + (i)) * 4)
	long near_now = 0, near_old = 0, near_n = 0;
	double best = INFINITY;
	for (int dy = -90; dy <= 90; dy++)
		for (int dx = -90; dx <= 90; dx++) {
			if (!s.truth || (dx | dy) == 0 ? 0 : (dx % 2 || dy % 2) && (abs(dx - sx) > 3 || abs(dy - sy) > 3))
				continue;
			long sum = 0;
			for (int j = H / 2 - 48; j < H / 2 + 48; j++)
				for (int i = W / 2 - 48; i < W / 2 + 48; i++)
					if (AT(t, i, j)[0] > 127)
						sum += apart(AT(o, i + dx, j + dy), AT(g, i, j));
			if (s.truth && (sum < best || (sum == best && abs(dx) + abs(dy) < abs(s.moved_x) + abs(s.moved_y)))) {
				best = sum;
				s.moved_x = dx;
				s.moved_y = dy;
			}
		}
	for (int j = H / 2 - 100; j < H / 2 + 100; j++)
		for (int i = W / 2 - 100; i < W / 2 + 100; i++) {
			if (AT(t, i, j)[0] > 127) {
				s.changed += apart(AT(o, i, j), AT(g, i, j)) > 2;
				// where the turn would carry this pixel, if that place is not crosshair itself
				if (AT(t, i, j)[1] > 127) {   // on the weapon: its own colour must not arrive there
					s.carried++;
					s.second += AT(t, i + sx, j + sy)[0] < 128 && apart(AT(o, i + sx, j + sy), AT(g, i, j)) < 40;
				} else if (AT(t, i + sx, j + sy)[0] < 128 && apart(AT(g, i, j), AT(n, i + sx, j + sy)) > 40) {
					s.carried++;
					s.second += apart(AT(o, i + sx, j + sy), AT(g, i, j)) < 40 && apart(AT(o, i + sx, j + sy), AT(g, i, j)) < apart(AT(o, i + sx, j + sy), AT(n, i + sx, j + sy));
				}
				continue;
			}
			if (AT(t, i, j)[1] > 127 && AT(t, i + sx, j + sy)[0] < 128) {
				s.gun++;
				s.gun_turned += apart(AT(o, i + sx, j + sy), AT(g, i, j)) <= (skin == BUSY ? 90 : 12);
			}
			if (AT(t, i, j)[1] > 127 || AT(t, i - sx, j - sy)[1] > 127)
				continue;
			int beside = 0;
			for (int b = -12; b <= 12 && !beside; b += 3)
				for (int a = -12; a <= 12 && !beside; a += 3)
					beside = AT(t, i + a, j + b)[0] > 127;
			if (beside || !s.truth) {
				near_now += apart(AT(o, i, j), AT(n, i, j));
				near_old += apart(AT(o, i, j), AT(w, i, j));
				near_n++;
			}
		}
	s.beside = near_n ? (double)near_now / near_n : 0;
	s.turned = near_now < near_old / 2;
	return s;
}

// Ends the check when this process uses more than 2 GB, and notes the most it used. Why: test
// pictures that were not given back once filled the memory and the disk, and the Mac
// restarted. [Claude Opus 5.6, 2026-12-24]
static double peak_mb;
static void memory_limit(void)
{
	task_vm_info_data_t info;
	mach_msg_type_number_t n = TASK_VM_INFO_COUNT;
	if (task_info(mach_task_self(), TASK_VM_INFO, (task_info_t)&info, &n) != KERN_SUCCESS)
		return;
	peak_mb = fmax(peak_mb, info.phys_footprint / 1048576.0);
	if (peak_mb > 2048) {
		printf("FAIL crosshair: the check itself uses %.0f MB, stopped\n", peak_mb);
		exit(1);
	}
}

// measure_inner() with its pictures given back each time. Why: without a pool they all stay
// until the whole check ends, 7 GB after 14 seconds, and that crashed the Mac.
// [Claude Opus 5.6, 2026-12-24]
static score measure(int x, int y)
{
	score s;
	@autoreleasepool {
		s = measure_inner(x, y);
		memory_limit();
	}
	return s;
}

// Everything a still crosshair must meet. The limits: a tenth of the crosshair may be missed
// (edge pixels of a see-through one), and 0.1% of the window wrongly held.
// [Claude Opus 5.6, 2026-12-24]
static int good(score s, int plain)
{
	return s.found >= 0.9 * s.truth && s.wrong <= 0.001 * s.area && s.changed <= 0.1 * s.truth && !s.moved_x &&
	       !s.moved_y && s.second <= 0.1 * s.carried && (plain || s.turned);
}

// The numbers behind a check, printed also when it passes. [Claude Opus 5.6, 2026-12-24]
static NSString *text(score s)
{
	return [NSString stringWithFormat:@"found %.0f%% of %d px, world held %.3f%%, moved %d,%d px, %d px changed, second one %d of %d px, "
	                                  @"world beside it off by %.1f",
	                                  s.truth ? 100.0 * s.found / s.truth : 100, s.truth, 100.0 * s.wrong / s.area, s.moved_x,
	                                  s.moved_y, s.changed, s.second, s.carried, s.beside];
}

// A fresh start. A plain world can't teach the camera model, so there it is learned in the
// detailed one first, as in a game where you look up at the sky; the detector then forgets
// everything and works from the mouse alone. [Claude Opus 5.6, 2026-12-24]
static void play(int frames);
static void begin(int k, int in_world, int detector, int hud, int pass)
{
	kind = in_world == PLAIN ? NONE : k;
	world = DETAILED;
	own_pass = pass;
	grow = grain = 0;
	tip = NO_WEAPON;
	yaw = 0.3;
	pitch = 0;
	turn_n = 0;
	colour = simd_make_float4(0.1f, 1, 0.3f, 1);
	set("crosshair", detector);
	set("hud", hud);
	set("test_reset", 1);
	if (in_world == PLAIN) {
		play(50);
		kind = k;
		world = PLAIN;
		set("test_reset", 2);
	}
}

// Turns like a player: both ways, faster and slower, sometimes up and down.
// [Claude Opus 5.6, 2026-12-24]
static void play(int frames)
{
	for (int i = 0; i < frames; i++) {
		double a = turn_n++ * 0.13;
		mouse((int)lround(22 * cos(a) + 8 * cos(a * 2.7)), (int)lround(9 * sin(a * 1.6)));
		frame();
	}
}

// All crosshair checks, in the process that has the library loaded. If one fails, players
// see their crosshair jump or double while turning. [Claude Opus 5.6, 2026-12-24]
int crosshair_check(void (*check)(int, NSString *), id<MTLDevice> d, CAMetalLayer *l, void *s, void *g, void *r)
{
	device = d;
	layer = l;
	set = (void (*)(const char *, double))s;
	get = (double (*)(const char *))g;
	test_read = (int (*)(const char *, uint8_t *, size_t, int[3]))r;
	report = check;
	queue = [device newCommandQueue];
	layer.drawableSize = CGSizeMake(W, H);
	NSError *err = nil;
	id<MTLLibrary> lib = [device newLibraryWithSource:source options:nil error:&err];
	MTLRenderPipelineDescriptor *p = [MTLRenderPipelineDescriptor new];
	p.vertexFunction = [lib newFunctionWithName:@"cv"];
	p.fragmentFunction = [lib newFunctionWithName:@"cf"];
	MTLRenderPipelineColorAttachmentDescriptor *c = p.colorAttachments[0];
	c.pixelFormat = MTLPixelFormatBGRA8Unorm;
	pipe_solid = [device newRenderPipelineStateWithDescriptor:p error:&err];
	c.blendingEnabled = YES;
	c.sourceRGBBlendFactor = MTLBlendFactorSourceAlpha;
	c.destinationRGBBlendFactor = MTLBlendFactorOneMinusSourceAlpha;
	pipe_blend = [device newRenderPipelineStateWithDescriptor:p error:&err];
	if (!pipe_solid || !pipe_blend) {
		printf("crosshair check: %s\n", err.localizedDescription.UTF8String);
		return 1;
	}
	set("crop", 0);
	set("log", 0);
	kind = NONE;
	for (int i = 0; i < 40 && !get("processed"); i++)   // until the library is attached
		frame();

	static const char *const kinds[] = {"no crosshair", "1 px lines", "2 px lines", "3 px lines", "dot", "outline",
	                                    "see-through", "circle and dot", "smooth edges", "iron sight", "weapon",
	                                    "T shape"};
	static const char *const worlds[] = {"detailed", "plain"};
	for (int in = DETAILED; in <= PLAIN; in++)
		for (int k = NONE; k <= SOFT; k++) {
			begin(k, in, 1, 0, 0);
			// Every picture until the detector is ready must be right as well: not turned yet.
			int n = 0, early = 0;
			score first = {0};
			for (int ready = 0; n < 120 && !ready; n++) {
				play(1);
				if (get("gain_x") == 0)
					continue;
				ready = get("crosshair_ready") != 0;
				first = measure(20, 0);
				mouse(-20, 0);
				early += !ready && (first.changed || first.moved_x || first.moved_y);
			}
			play(30);
			score later = measure(-25, 5);
			mouse(25, -5);
			check(get("active") && !early && good(first, in), [NSString stringWithFormat:@"crosshair: %s, %s world, first turned picture (frame %d): %@",
			                                     kinds[k], worlds[in], n, text(first)]);
			check(good(later, in), [NSString stringWithFormat:@"crosshair: %s, %s world, 30 frames later: %@", kinds[k], worlds[in], text(later)]);
		}

	// The same measurement must fail without the detector, or it would prove nothing.
	for (int k = THIN1; k <= SOFT; k++) {
		begin(k, DETAILED, 0, 0, 0);
		play(40);
		score off = measure(20, 5);
		check(!good(off, 0) && off.moved_x < -15, [NSString stringWithFormat:@"crosshair: %s, detector off, the check notices: %@", kinds[k], text(off)]);
	}

	// Each HUD mode, with the crosshair in the scene's pass and in a pass of its own.
	static const char *const huds[] = {"no HUD mask", "automatic HUD mask", "Vision mask"};
	for (int hud = 0; hud <= 2; hud++)
		for (int pass = 0; pass <= 2; pass++) {
			begin(CROSS3, DETAILED, 1, hud, pass);
			for (double start = CACurrentMediaTime(), n = get("vision_updates"); CACurrentMediaTime() - start < 15;) {
				play(10);
				if (hud == 0 || (hud == 1 && pass) || get("vision_updates") > n + 2)
					break;
			}
			play(30);
			score s = measure(-25, 5);
			if (hud == 1 && pass == 1) // the exact mask has it, there is nothing left to find
				s.found = s.truth;
			check(good(s, 0) && (hud != 1 || !pass || get("hud_used") == 1) && (hud != 2 || get("hud_used") == 2),
			      [NSString stringWithFormat:@"crosshair: %s (used %.0f), drawn in %s: %@", huds[hud], get("hud_used"),
			                                 pass == 1 ? "its own pass" : pass ? "the scene's pass before a HUD pass" : "the scene's pass", text(s)]);
		}

	// The history: green from the crosshair must not get into it. The world is a blue sky.
	for (int on = 0; on < 2; on++) {
		begin(CROSS3, PLAIN, on, 0, 0);
		play(30);
		NSMutableData *history = [NSMutableData dataWithLength:2160 * 1080 * 8];
		int ok = test_read("history", history.mutableBytes, history.length, (int[3]){0}), green = 0, seen = 0;
		const __fp16 *px = history.bytes;
		for (int i = 0; i < 2160 * 1080; i++) {
			seen += px[i * 4 + 3] > 0;
			green += px[i * 4 + 3] > 0 && px[i * 4 + 1] > px[i * 4 + 2] - 0.2;
		}
		check(ok && seen > 100000 && (on ? green == 0 : green > 0),
		      [NSString stringWithFormat:@"crosshair: detector %s, %d of %d history texels carry its colour", on ? "on" : "off", green, seen]);
	}

	// Changes: how many frames until the mask fits again. Up to 8, because a line along the turn
	// can't be told from the world before the turn is longer than the line. [Claude Opus 5.6, 2026-12-24]
	for (int in = DETAILED; in <= PLAIN; in++)
		for (int change = 0; change < 4; change++) {
			static const char *const names[] = {"grows by 12 px", "shrinks back", "turns red", "disappears"};
			begin(CROSS3, in, 1, 0, 0);
			grow = change == 1 ? 12 : 0;
			play(45);
			if (change <= 1)
				grow = change ? 0 : 12;
			else if (change == 2)
				colour = simd_make_float4(1, 0.1f, 0.1f, 1);
			else
				kind = NONE;
			int n = 0;
			score s = {0};
			while (n < 12) {
				play(1);
				n++;
				s = measure(-20, 0);
				mouse(20, 0);
				if (good(s, in) && (kind || get("crosshair") == 0))
					break;
			}
			check(n <= 8, [NSString stringWithFormat:@"crosshair: %s, %s world, right again after %d frames: %@", names[change], worlds[in], n, text(s)]);
		}

	// Harder pictures: film grain, a view up a slope, slow turning. On a flat background a slow
	// turn is where a detector that looks only one way leaves a trail beside the crosshair.
	for (int hard = 0; hard < 4; hard++) {
		static const char *const names[] = {"film grain", "looking 40 degrees up", "slow turning", "slow turning, plain world"};
		begin(CROSS3, hard == 3 ? PLAIN : DETAILED, 1, 0, 0);
		if (hard == 0)
			grain = 0.05;
		play(50);
		if (hard == 1)
			for (int i = 0; i < 20; i++) {
				mouse(4, -34);
				frame();
			}
		for (int i = 0; i < 60; i++) {
			mouse(hard >= 2 ? 3 : 18, hard == 2 ? 1 : 0);
			frame();
		}
		score s = measure(-25, 5);
		check(good(s, hard == 3) && (hard != 3 || s.wrong <= 4), [NSString stringWithFormat:@"crosshair: %s: %@", names[hard], text(s)]);
	}

	// A weapon close to the crosshair. If one fails, the crosshair moves with the world, or
	// parts of the weapon stay behind, whenever the weapon comes near the middle. end is where
	// the crosshair's lower arm ends, so end + gap is the weapon's tip. [Claude Opus 5.6, 2026-12-24]
	static const struct { int kind, end, gap, skin, world; } near[] = {
		{THIN1, 20, 1, SMOOTH, DETAILED}, {THIN2, 20, 1, SMOOTH, DETAILED}, {DOT, 3, 1, SMOOTH, DETAILED},
		{OUTLINE, 24, 1, SMOOTH, DETAILED}, {GLASS, 22, 1, SMOOTH, DETAILED}, {CIRCLE, 31, 1, SMOOTH, DETAILED},
		{SOFT, 25, 1, SMOOTH, DETAILED}, {TEE, 26, 1, SMOOTH, DETAILED}, {CROSS3, 26, 1, SMOOTH, DETAILED},
		{CROSS3, 26, 2, SMOOTH, DETAILED}, {CROSS3, 26, 5, SMOOTH, DETAILED}, {CROSS3, 26, 1, FLAT, DETAILED},
		{CROSS3, 26, 1, BUSY, DETAILED}, {CROSS3, 26, 1, SMOOTH, PLAIN}, {CROSS3, 26, -13, SMOOTH, DETAILED},
		{NONE, 27, 0, SMOOTH, DETAILED}, {NONE, 27, 0, FLAT, DETAILED},
		{NONE, 27, 0, BUSY, DETAILED},
		// from here on only the numbers: crosshairs in front of a weapon that covers the middle,
		// or a very busy one over an arm; gap is the weapon's tip, from the middle down
		{CROSS3, 0, 13, BUSY, DETAILED},
		{CROSS3, 0, -10, SMOOTH, DETAILED}, {CROSS3, 0, -70, SMOOTH, DETAILED}, {CROSS3, 0, -70, BUSY, DETAILED},
		{DOT, 0, -10, SMOOTH, DETAILED}, {DOT, 0, -70, SMOOTH, DETAILED}, {DOT, 0, -70, BUSY, DETAILED}};
	static const char *const skins[] = {"smooth", "flat", "busy"};
	for (size_t i = 0; i < sizeof near / sizeof *near; i++) {
		begin(near[i].kind, DETAILED, 1, 0, 0);
		tip = near[i].end + near[i].gap;
		skin = near[i].skin;
		play(45);
		world = near[i].world;
		score worst = {0};
		int all = 1, held = 0;
		for (int n = 0; n < 6; n++) {   // slower and faster moments of the turn
			play(7);
			score now = measure(-25, 5);
			mouse(25, -5);
			int ok = good(now, world) && now.wrong <= 0.0005 * now.area && (world == PLAIN || now.gun_turned >= (skin == BUSY ? 0.9 : 0.95) * now.gun);
			held = MAX(held, now.wrong);
			if (n == 0 || (all && !ok))
				worst = now;
			all &= ok;
		}
		NSString *line = [NSString stringWithFormat:@"%s, %s weapon, its tip %d px %s, %s world: %@, %d of %d weapon px turned, at most %d px held wrongly",
		                                            kinds[near[i].kind], skins[skin], abs(near[i].gap),
		                                            !near[i].end ? near[i].gap < 0 ? "above the middle" : "below the middle" : near[i].gap < 0 ? "over its arm" : "away",
		                                            worlds[world], text(worst), worst.gun_turned, worst.gun, held];
		if (near[i].end)
			check(all, [@"crosshair: " stringByAppendingString:line]);
		else
			printf("RESULT weapon behind it (%s): %s\n", all ? "fits" : "does not fit", line.UTF8String);
	}

	// What it does with other things that stay put. Not requirements, only the numbers.
	for (int k = SIGHT; k <= WEAPON; k++) {
		begin(k, DETAILED, 1, 0, 0);
		play(130);
		score s = measure(-25, 5);
		printf("RESULT %s: %s\n", kinds[k], text(s).UTF8String);
	}

	double ms[2], cpu[2], warp[2];
	for (int on = 0; on < 2; on++) {
		begin(CROSS3, DETAILED, on, 0, 0);
		play(40);
		gpu_sum = cpu_sum = gpu_n = 0;
		play(120);
		ms[on] = gpu_sum / gpu_n;
		cpu[on] = cpu_sum / gpu_n;
		warp[on] = 0;
		for (int i = 0; i < 60; i++) {
			set("test_tick", 1);
			usleep(4000);
			warp[on] += get("last_warp_ms") / 60;
		}
	}
	printf("RESULT most memory used by the check: %.0f MB\n", peak_mb);
	printf("RESULT CPU per game frame: %.2f ms without the detector, %.2f ms with it; GPU per refresh: %.3f and %.3f ms\n",
	       cpu[0], cpu[1], warp[0], warp[1]);
	printf("RESULT GPU per game frame at %dx%d: %.3f ms without the detector, %.3f ms with it\n", W, H, ms[0], ms[1]);
	return 0;
}
