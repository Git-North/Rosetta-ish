// Finds the crosshair, so that the turned world never takes it along. Why its own detector:
// the pre-HUD copy misses a crosshair drawn in the scene's pass, and optical flow (the
// Vision mask) smooths over lines a few pixels wide. [Claude Opus 5.6, 2026-12-24]
//
// How: a window around the middle of the picture is compared at full resolution with up to
// eight earlier ones, between which the world moved. What was seen at a pixel then is
// either still there (part of the screen) or where the turn has carried it (part of the
// world). A pixel counts as crosshair only when "still there" fits and "carried along"
// does not. Flat areas and lines along the turn, such as a horizon, fit both, so they are
// left to the world. The turn is measured from the picture, so this works while the camera
// model is still being learned. [Claude Opus 5.6, 2026-12-24]

#import <Metal/Metal.h>
#import <math.h>
#import <os/lock.h>
#import <stdatomic.h>
#import <string.h>

#import "turn_smoothing.h"

// Why these numbers: eight pictures at least 8 px apart (at 1440 lines) span more than the
// arms of usual crosshairs, so a line along the turn is still told from the world. The
// window is a quarter of the height. 64x64 cells are enough to tell separate shapes apart
// and cost microseconds on the CPU. [Claude Opus 5.6, 2026-12-24]
#define XH_N 8
#define XH_CELLS 64
#define XH_STEP 8.0
#define XH_MAX_SHARE 0.15
#define XH_REMEMBER 600   // frames, some seconds
#define XH_SETTLE 60
// For take_back(): its square is half the window, at most 640 / 2. Lines and dots up to 16 px
// thick at 1440 lines, colours up to 30 of 255 apart count as the same, and four outlined arms
// with soft edges and a dot are about 24 pieces. [Claude Opus 5.6, 2026-12-24]
#define XH_BOX 320
#define XH_THICK 16
#define XH_SAME 30
#define XH_PIECES 24

static NSString *const cross_source = @R"MSL(
#include <metal_stdlib>
using namespace metal;
constexpr sampler lin(filter::linear, address::clamp_to_edge);

struct Past { float3x3 fwd; float2 fix; float layer; float pad; };
struct CrossU {
	float2 srcSize;
	float2 origin;
	float side;
	float focal;
	uint count;
	uint cells;
};

static float apart(float3 a, float3 b) { float3 d = abs(a - b); return max(d.r, max(d.g, d.b)); }

constant float2 near[9] = {float2(0, 0), float2(-1.5, 0), float2(1.5, 0), float2(0, -1.5), float2(0, 1.5),
                           float2(-1.5, -1.5), float2(1.5, -1.5), float2(-1.5, 1.5), float2(1.5, 1.5)};

// One step per pixel of the window: rgb is the crosshair's colour when last confirmed, a is
// 1 when confirmed and falls by a third per frame once it no longer fits. "carried" looks
// both ways: where the old pixel's content is now, and where this pixel's content was then.
// Only one way would leave a trail beside the crosshair on a flat background. The nine
// samples allow for 2 px of error in the measured turn. The three newest pictures are enough
// when they agree, so a crosshair that grows or changes is followed quickly; otherwise
// "still there" needs 3 of 5 answers, for lines along a slow turn.
kernel void ts_cross(constant CrossU &u [[buffer(0)]], constant Past *past [[buffer(1)]],
                     texture2d<float> src [[texture(0)]], texture2d_array<float> old [[texture(1)]],
                     texture2d<float> before [[texture(2)]], texture2d<float, access::write> after [[texture(3)]],
                     uint2 gid [[thread_position_in_grid]])
{
	if (any(gid >= uint2(u.side)))
		return;
	float2 p = u.origin + float2(gid) + 0.5;
	float3 now = src.read(uint2(p)).rgb;
	float2 c = p - u.srcSize * 0.5;
	float3 ray = float3(c.x, -c.y, u.focal);
	int still = 0, carriedN = 0, newest = 0;
	float4 s = before.read(gid);
	for (uint k = 0; k < u.count; k++) {
		float3 then = old.read(gid, uint(past[k].layer)).rgb;
		float stay = apart(now, then);
		float3 f = past[k].fwd * ray, b = ray * past[k].fwd;
		if (f.z <= 1e-3 || b.z <= 1e-3)
			continue;
		float2 to = float2(f.x, -f.y) / f.z * u.focal + u.srcSize * 0.5 + past[k].fix;
		float2 from = float2(b.x, -b.y) / b.z * u.focal + u.srcSize * 0.5 - past[k].fix - u.origin;
		if (any(to < 0.0) || any(to >= u.srcSize))
			continue;
		bool seen = all(from >= 2.0) && all(from < u.side - 2.0);
		float carried = 1e3;
		for (int i = 0; i < 9 && carried >= 0.05; i++) {
			carried = min(carried, apart(then, src.sample(lin, (to + near[i]) / u.srcSize).rgb));
			if (seen)
				carried = min(carried, apart(now, old.sample(lin, (from + near[i]) / u.side, uint(past[k].layer)).rgb));
		}
		if (carried < 0.05)
			carriedN++;
		else if (stay < 0.5 * carried && carried > stay + 0.05)
			still++;
		if (still + carriedN <= 3)
			newest = still;
		// clearly world, which is nearly every pixel: no need to look further back
		if (s.a <= 0.0 && carriedN >= 4 && newest < 3)
			break;
	}
	if (newest >= 3 || (still >= 3 && 2 * still >= 3 * carriedN))
		s = float4(now, 1.0);
	else if (s.a > 0.0 && (apart(now, s.rgb) > 0.12 || (still == 0 && carriedN >= 5)))
		s.a = s.a > 0.4 ? s.a - 0.334 : 0.0;
	if (s.a <= 0.0)
		s.rgb = now;
	after.write(s, gid);
}

// The mask for the warp: r is what is shown at its own place, g (one pixel wider, because
// the warp reads between pixels) is what is cut out of the world. keep is the CPU's answer
// for each cell from the frame before, hold the pixels it takes back out of dropped cells;
// cells receives the pixel counts for the next one, and seen every pixel's colour (a: found).
kernel void ts_cross_out(constant CrossU &u [[buffer(0)]], device atomic_uint *cells [[buffer(1)]],
                         constant uint8_t *keep [[buffer(2)]], device uint *seen [[buffer(3)]],
                         constant uint8_t *hold [[buffer(4)]], texture2d<float> state [[texture(0)]],
                         texture2d<float, access::write> out [[texture(1)]], uint2 gid [[thread_position_in_grid]])
{
	int side = int(u.side);
	if (any(int2(gid) >= side))
		return;
	float4 own = state.read(gid);
	seen[gid.y * uint(side) + gid.x] = pack_float_to_unorm4x8(float4(own.rgb, own.a > 0.0 ? 1.0 : 0.0));
	float shown = 0.0, cut = 0.0;
	for (int j = -1; j <= 1; j++)
		for (int i = -1; i <= 1; i++) {
			int2 q = int2(gid) + int2(i, j);
			if (any(q < 0) || any(q >= side) || state.read(uint2(q)).a <= 0.0)
				continue;
			uint2 cell = uint2(q) * u.cells / uint(side);
			uint n = cell.y * u.cells + cell.x;
			if (i == 0 && j == 0)
				atomic_fetch_add_explicit(&cells[n], 1, memory_order_relaxed);
			if (keep[n] == 0 && hold[q.y * side + q.x] == 0)
				continue;
			cut = 1.0;
			if (i == 0 && j == 0)
				shown = 1.0;
		}
	out.write(float4(shown, cut, 0.0, 0.0), gid);
}
)MSL";

typedef struct {
	simd_float3x3 fwd;
	simd_float2 fix;
	float layer, pad;
} past_uniforms;

typedef struct {
	simd_float2 src_size, origin;
	float side, focal;
	uint32_t count, cells;
} cross_uniforms;

// One earlier picture: how far the world has moved since, in luminance pixels, the mouse's
// camera then, and its small picture for measuring. [Claude Opus 5.6, 2026-12-24]
typedef struct {
	int layer;
	double dx, dy;
	mouse_sample cam;
	float lum[TS_LW * TS_LH];
} past_picture;

atomic_int ts_cross_on = 1;
static id<MTLComputePipelineState> find_pipe, out_pipe;
static id<MTLTexture> old_tex, state_tex[2], out_tex;
static id<MTLBuffer> cell_buf, keep_buf, seen_buf, hold_buf;
static int side, state_cur, past_count, weapon_known;
static NSUInteger src_w, src_h;
static past_picture past[XH_N], *order[XH_N];   // order[0] is the newest
static mouse_sample last_cam;

// What the display tick reads, under its own lock because the processing queue replaces it
// when the size changes. [Claude Opus 5.6, 2026-12-24]
static os_unfair_lock out_lock = OS_UNFAIR_LOCK_INIT;
static ts_cross_mask shared;
static int shared_ready;

// The newest mask, as one consistent copy: the size and the texture belong together. [Claude Opus 5.6, 2026-12-24]
ts_cross_mask ts_cross_get(void)
{
	os_unfair_lock_lock(&out_lock);
	ts_cross_mask m = shared;
	os_unfair_lock_unlock(&out_lock);
	return m;
}

// Whether the detector has seen enough turning to answer. Until then nothing is turned, so
// the first turned picture already has its crosshair still. [Claude Opus 5.6, 2026-12-24]
int ts_cross_ready(void)
{
	os_unfair_lock_lock(&out_lock);
	int ready = shared_ready;
	os_unfair_lock_unlock(&out_lock);
	return ready || !atomic_load(&ts_cross_on);
}

// Hands the mask to the display tick; any is how many pixels it holds. Under the lock, see
// above. [Claude Opus 5.6, 2026-12-24]
static void publish(int any, int ready)
{
	os_unfair_lock_lock(&out_lock);
	shared = (ts_cross_mask){.tex = out_tex, .side = side, .pixels = any,
	                         .x = (int)(src_w - (NSUInteger)side) / 2, .y = (int)(src_h - (NSUInteger)side) / 2};
	shared_ready = ready;
	os_unfair_lock_unlock(&out_lock);
}

// Forgets everything, for the tests; on the processing queue. [Claude Opus 5.6, 2026-12-24]
void ts_cross_reset(void)
{
	publish(0, 0);
	src_w = src_h = 0;
}

// A window-sized texture; with layers an array that only the GPU copies into. [Claude Opus 5.6, 2026-12-24]
static id<MTLTexture> make_texture(MTLPixelFormat format, int layers)
{
	MTLTextureDescriptor *d = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:format
	                                                                            width:(NSUInteger)side
	                                                                           height:(NSUInteger)side
	                                                                        mipmapped:NO];
	if (layers) {
		d.textureType = MTLTextureType2DArray;
		d.arrayLength = (NSUInteger)layers;
	}
	d.usage = layers ? MTLTextureUsageShaderRead : MTLTextureUsageShaderRead | MTLTextureUsageShaderWrite;
	d.storageMode = MTLStorageModePrivate;
	return [ts_device newTextureWithDescriptor:d];
}

// Pipelines once, textures per picture size. New textures are zero, which means "no
// crosshair". Returns 0 when the detector can't run. [Claude Opus 5.6, 2026-12-24]
static int prepare(id<MTLTexture> world)
{
	static int state;
	if (state == 0) {
		NSError *err = nil;
		id<MTLLibrary> lib = [ts_device newLibraryWithSource:cross_source options:nil error:&err];
		if (lib) {
			find_pipe = [ts_device newComputePipelineStateWithFunction:[lib newFunctionWithName:@"ts_cross"] error:&err];
			out_pipe = [ts_device newComputePipelineStateWithFunction:[lib newFunctionWithName:@"ts_cross_out"] error:&err];
		}
		cell_buf = [ts_device newBufferWithLength:XH_CELLS * XH_CELLS * 4 options:MTLResourceStorageModeShared];
		keep_buf = [ts_device newBufferWithLength:XH_CELLS * XH_CELLS options:MTLResourceStorageModeShared];
		state = find_pipe && out_pipe && cell_buf && keep_buf ? 1 : -1;
		if (state < 0) {
			ts_log("crosshair detector failed: %s", err.localizedDescription.UTF8String);
			atomic_store(&ts_cross_on, 0);
		}
	}
	if (state < 0)
		return 0;
	if (world.width == src_w && world.height == src_h && old_tex.pixelFormat == world.pixelFormat)
		return 1;
	src_w = world.width;
	src_h = world.height;
	side = (int)fmin(fmin(fmax(src_h / 4.0, 128), 640), fmin(src_w, src_h)) & ~1;
	old_tex = make_texture(world.pixelFormat, XH_N);
	state_tex[0] = make_texture(MTLPixelFormatRGBA16Float, 0);
	state_tex[1] = make_texture(MTLPixelFormatRGBA16Float, 0);
	out_tex = make_texture(MTLPixelFormatRG8Unorm, 0);
	seen_buf = [ts_device newBufferWithLength:(NSUInteger)(side * side) * 4 options:MTLResourceStorageModeShared];
	hold_buf = [ts_device newBufferWithLength:(NSUInteger)(side * side) options:MTLResourceStorageModeShared];
	memset(keep_buf.contents, 0, XH_CELLS * XH_CELLS);
	memset(hold_buf.contents, 0, hold_buf.length);
	weapon_known = 0;
	past_count = 0;
	publish(0, 0);
	return old_tex && state_tex[0] && state_tex[1] && out_tex && seen_buf && hold_buf;
}

// The turn since an earlier picture as a rotation plus what it leaves over at the centre.
// From the picture's own motion when there is one, else from the mouse. Why a rotation and
// not a plain shift: with the camera pitched, a yaw also rolls the picture, several pixels
// at the window's corners. [Claude Opus 5.6, 2026-12-24]
static past_uniforms turn_since(const past_picture *p, mouse_sample cam, ts_model m, int measured)
{
	double t = tan(m.hfov / 2), focal = src_w / 2.0 / t;
	double sx = p->dx * src_w / TS_LW, sy = p->dy * src_h / TS_LH;
	double dyaw = measured ? atan(-sx / focal) / cos(cam.pitch) : cam.yaw - p->cam.yaw;
	double dpitch = measured ? atan(sy / focal) : cam.pitch - p->cam.pitch;
	past_uniforms u = {.layer = (float)p->layer};
	u.fwd = simd_mul(simd_transpose(ts_cam_rot(dyaw, cam.pitch)), ts_cam_rot(0, cam.pitch - dpitch));
	simd_float3 c = simd_mul(u.fwd, simd_make_float3(0, 0, 1));
	if (measured && c.z > 1e-3f)
		u.fix = simd_make_float2((float)(sx - c.x / c.z * focal), (float)(sy + c.y / c.z * focal));
	return u;
}

// Decides which shapes are kept, from the pixel counts per cell: a shape that reaches the
// window's edge or fills too much of it is a weapon, a character or a cockpit. Holding only
// the part inside the window would tear it, so it stays with the world, as before. In a slow
// turn a weapon is found only in pieces, and some don't reach the edge, so its place is
// remembered: a shape that lies mostly there belongs to it as well. Until a weapon has been
// seen whole, its pieces are told from a crosshair by the mirror image through the middle; a
// shape without one is kept only after it has been there for a second. The answer is used for the
// next picture, so cells that were empty count as world until there is one, except right
// beside a kept shape, which may grow. Returns the pixels kept.
// [Claude Opus 5.6, 2026-12-24]
static int choose_shapes(void)
{
	const uint32_t *count = cell_buf.contents;
	uint8_t *keep = keep_buf.contents;
	static uint8_t seen[XH_CELLS * XH_CELLS];
	static int stack[XH_CELLS * XH_CELLS];
	static uint16_t weapon[XH_CELLS * XH_CELLS];   // frames left to remember it
	static uint8_t age[XH_CELLS * XH_CELLS];        // frames something was found there
	int kept = 0;
	if (!weapon_known) {
		memset(weapon, 0, sizeof weapon);
		memset(age, 0, sizeof age);
	}
	weapon_known = 1;
	for (int i = 0; i < XH_CELLS * XH_CELLS; i++) {
		weapon[i] -= weapon[i] > 0;
		age[i] = count[i] ? age[i] + (age[i] < XH_SETTLE) : 0;
	}
	memset(seen, 0, sizeof seen);
	memset(keep, 0, sizeof seen);
	for (int start = 0; start < XH_CELLS * XH_CELLS; start++) {
		if (!count[start] || seen[start])
			continue;
		int n = 1, edge = 0, pixels = 0, there = 0, sure = 0;
		stack[0] = start;
		seen[start] = 1;
		for (int i = 0; i < n; i++) {
			int x = stack[i] % XH_CELLS, y = stack[i] / XH_CELLS, near = 0, mirrored = 0;
			pixels += (int)count[stack[i]];
			edge |= x == 0 || y == 0 || x == XH_CELLS - 1 || y == XH_CELLS - 1;
			for (int j = -1; j <= 1; j++)
				for (int k = -1; k <= 1; k++) {
					int qx = x + k, qy = y + j, q = qy * XH_CELLS + qx;
					if (qx < 0 || qy < 0 || qx >= XH_CELLS || qy >= XH_CELLS)
						continue;
					near |= weapon[q] > 0;
					mirrored |= count[XH_CELLS * XH_CELLS - 1 - q] > 0;
					if (seen[q] || !count[q])
						continue;
					seen[q] = 1;
					stack[n++] = q;
				}
			there += near ? (int)count[stack[i]] : 0;
			sure += mirrored || age[stack[i]] == XH_SETTLE ? (int)count[stack[i]] : 0;
		}
		int whole = edge || pixels > XH_MAX_SHARE * side * side;
		if (whole || 2 * there > pixels || 5 * sure < 3 * pixels)
			for (int i = 0; i < n; i++) {
				keep[stack[i]] = 0;
				if (whole)
					weapon[stack[i]] = XH_REMEMBER;
			}
		else {
			kept += pixels;
			for (int i = 0; i < n; i++) {
				int x = stack[i] % XH_CELLS, y = stack[i] / XH_CELLS;   // never at the edge
				for (int q = 0; q < 9; q++) {
					int next = (y + q / 3 - 1) * XH_CELLS + x + q % 3 - 1;
					keep[next] |= next == stack[i] || !count[next];
				}
			}
		}
	}
	return kept;
}

// Largest difference of the three colours of two packed pixels, 0 to 255. [Claude Opus 5.6, 2026-12-24]
static inline int colour_gap(uint32_t a, uint32_t b)
{
	int m = 0;
	for (int i = 0; i < 24; i += 8) {
		int d = abs((int)(a >> i & 255) - (int)(b >> i & 255));
		m = d > m ? d : m;
	}
	return m;
}

// Which pixel of a mirrored pair take_back() looks for: opposite through the middle, or
// left against right. [Claude Opus 5.6, 2026-12-24]
enum { THROUGH, THROUGH_COLOUR, SIDEWAYS_COLOUR };

// The middle square of the window, n by n pixels, for take_back(): every pixel's colour with
// 255 on top when something was found there, which of those choose_shapes() left to the
// world, and which are taken back, now and in the picture before. [Claude Opus 5.6, 2026-12-24]
typedef struct {
	int n;
	uint32_t now[XH_BOX * XH_BOX];
	uint8_t dropped[XH_BOX * XH_BOX], hold[XH_BOX * XH_BOX], before[XH_BOX * XH_BOX];
} middle_square;

#define FOUND(p) ((p) >> 24)

// Whether a colour is already part of what is held still. [Claude Opus 5.6, 2026-12-24]
static int known_colour(const middle_square *m, uint32_t c)
{
	for (int i = 0; i < m->n * m->n; i++)
		if (FOUND(m->now[i]) && (!m->dropped[i] || m->hold[i]) && colour_gap(c, m->now[i]) <= XH_SAME)
			return 1;
	return 0;
}

// One look for mirrored shapes; (mx, my) is the sum of a pixel's place and its mirror image's.
// A shape is taken only when it
// - lies within the square, and most of it is part of a line or dot, not of an area;
// - ends where the picture shows an edge. A part of a weapon whose mirror image happens to
//   be weapon as well goes on beyond the mirrored part in the same colour. A shape that was
//   held before needn't: the world behind it may have its colour for a moment.
// With colour, a shape ends where its colour does; that finds a crosshair in front of a
// weapon, but not a see-through one, which takes on the colours behind it.
// Returns the pixels taken, 0 when there are more pieces than a crosshair has.
// [Claude Opus 5.6, 2026-12-24]
static int take_mirrored(middle_square *m, int mx, int my, int how)
{
	static uint8_t pair[XH_BOX * XH_BOX];
	static int list[XH_BOX * XH_BOX];
	const uint32_t *now = m->now;
	int n = m->n, colour = how != THROUGH, taken = 0, pieces = 0, thick = (int)fmax(6, src_h * XH_THICK / 1440.0);
	for (int y = 0; y < n; y++)
		for (int x = 0; x < n; x++) {
			int i = y * n + x, qx = mx - x, qy = how == SIDEWAYS_COLOUR ? y : my - y;
			pair[i] = 0;
			if (!m->dropped[i] || m->hold[i] || qx < 0 || qy < 0 || qx >= n || qy >= n)
				continue;
			uint32_t other = now[qy * n + qx];
			pair[i] = FOUND(other) && (!colour || colour_gap(now[i], other) <= XH_SAME);
		}
	for (int start = 0; start < n * n; start++) {
		if (pair[start] != 1)
			continue;
		int count = 1, rim = 0, open = 0, wide = 0, out = 0, old = 0;
		list[0] = start;
		pair[start] = 2;
		for (int k = 0; k < count; k++) {
			int i = list[k], x = i % n, y = i / n, at_rim = 0, at_open = 0;
			old += m->before[i];
			if (x == 0 || y == 0 || x == n - 1 || y == n - 1) {
				out = 1;
				continue;
			}
			for (int b = -1; b <= 1; b++)
				for (int a = -1; a <= 1; a++) {
					int q = i + b * n + a, like = colour_gap(now[i], now[q]) <= XH_SAME;
					if (pair[q] && (!colour || like)) {
						if (pair[q] == 1) {
							pair[q] = 2;
							list[count++] = q;
						}
					} else if (!a || !b) {
						at_rim = 1;
						at_open |= like && !m->hold[q];
					}
				}
			rim += at_rim;
			open += at_open;
			int row = 1, column = 1;
			for (int q = i - 1; q >= y * n && pair[q] && row <= thick; q--) row++;
			for (int q = i + 1; q < (y + 1) * n && pair[q] && row <= thick; q++) row++;
			for (int q = i - n; q >= 0 && pair[q] && column <= thick; q -= n) column++;
			for (int q = i + n; q < n * n && pair[q] && column <= thick; q += n) column++;
			wide += row > thick && column > thick;
		}
		if (out || 2 * wide > count || (5 * open > rim && 2 * old < count))
			continue;
		// Left against right alone also fits a weapon held in the middle, so there the colour
		// must be one that is held already.
		if (how == SIDEWAYS_COLOUR && !known_colour(m, now[start]))
			continue;
		pieces++;
		taken += count;
		for (int k = 0; k < count; k++)
			pair[list[k]] = 3;
	}
	if (pieces > XH_PIECES)
		return 0;
	for (int i = 0; i < n * n; i++)
		if (pair[i] == 3)
			m->hold[i] = 1;
	return taken;
}

// Takes a crosshair back out of the shapes that choose_shapes() dropped. Why: a weapon that
// comes close to the crosshair, or lies behind it, becomes one shape with it. What tells
// them apart is that a crosshair is the same on both sides of the picture's middle, and a
// weapon isn't. Why not finer cells or pixels: a weapon is found in pieces, and the pieces
// that don't reach the edge would then be held while the rest of it turns. Only the middle
// half of the window is searched. Returns the pixels taken. [Claude Opus 5.6, 2026-12-24]
static int take_back(void)
{
	static middle_square m, other;
	static int was, middle, next;
	const uint32_t *seen = seen_buf.contents;
	const uint8_t *keep = keep_buf.contents;
	uint8_t *out = hold_buf.contents;
	int n = side / 2 & ~1, at = (side - n) / 2, any = 0;
	m.n = n;
	for (int y = 0; y < n; y++)
		for (int x = 0; x < n; x++) {
			int i = y * n + x, px = x + at, py = y + at;
			m.now[i] = seen[py * side + px];
			m.dropped[i] = FOUND(m.now[i]) && !keep[py * XH_CELLS / side * XH_CELLS + px * XH_CELLS / side];
			any += m.dropped[i];
			m.before[i] = out[py * side + px];
		}
	if (!any && !was)
		return 0;
	was = any;
	memset(m.hold, 0, sizeof m.hold);
	int taken = 0;
	if (any) {
		// The middle is between two pixels, or on one when the lines have an odd width, so
		// there are nine places. Trying them all in every picture costs too much: the best so
		// far competes with one other each time.
		next = (next + 1) % 9;
		other = m;
		for (int how = THROUGH; how <= SIDEWAYS_COLOUR; how++)
			taken += take_mirrored(&m, n - 2 + (middle + 1) % 3, n - 2 + (middle / 3 + 1) % 3, how);
		if (next != middle) {
			int more = 0;
			for (int how = THROUGH; how <= SIDEWAYS_COLOUR; how++)
				more += take_mirrored(&other, n - 2 + (next + 1) % 3, n - 2 + (next / 3 + 1) % 3, how);
			if (more > taken) {
				taken = more;
				middle = next;
				memcpy(m.hold, other.hold, sizeof m.hold);
			}
		}
	}
	for (int y = 0; y < n; y++)
		memcpy(&out[(y + at) * side + at], &m.hold[y * n], (size_t)n);
	return taken;
}

// One processed frame: updates how far the world moved since each earlier picture, runs the
// detector in cb, and keeps this picture as well once the world has moved far enough. moved
// is the measured motion since the last frame; when it is not ok the learned mouse turn is
// used, and without that either the earlier pictures are useless and dropped.
// [Claude Opus 5.6, 2026-12-24]
void ts_cross_frame(id<MTLCommandBuffer> cb, id<MTLTexture> world, const float *lum, ts_shift moved, double t)
{
	if (!prepare(world))
		return;
	ts_model m = ts_model_get();
	mouse_sample cam = ts_mouse_at(t - m.latency);
	double lx = (double)src_w / TS_LW, ly = (double)src_h / TS_LH;
	double step = fmax(4, XH_STEP * src_h / 1440.0);
	if (!moved.ok && m.active) {
		moved.dx = -tan(remainder(cam.yaw - last_cam.yaw, 2 * M_PI) * cos(cam.pitch)) / tan(m.hfov / 2) * TS_LW / 2;
		moved.dy = tan(cam.pitch - last_cam.pitch) / tan(m.hfov / 2) * (src_w / 2.0) / ly;
	} else if (!moved.ok) {
		past_count = 0;
	}
	last_cam = cam;

	past_uniforms u[XH_N];
	int used = 0;
	for (int k = 0; k < past_count; k++) {
		past_picture *p = order[k];
		p->dx += moved.dx;
		p->dy += moved.dy;
		int measured = ts_lum_refine(p->lum, lum, &p->dx, &p->dy);
		if (hypot(p->dx * lx, p->dy * ly) >= fmax(3, step / 2))
			u[used++] = turn_since(p, cam, m, measured || !m.active);
	}
	cross_uniforms cu = {
		.src_size = {(float)src_w, (float)src_h},
		.origin = {(float)((src_w - (NSUInteger)side) / 2), (float)((src_h - (NSUInteger)side) / 2)},
		.side = (float)side,
		.focal = (float)(src_w / 2.0 / tan(m.hfov / 2)),
		.count = (uint32_t)used,
		.cells = XH_CELLS,
	};
	memset(cell_buf.contents, 0, cell_buf.length);
	MTLSize grid = MTLSizeMake((NSUInteger)side, (NSUInteger)side, 1), group = MTLSizeMake(16, 16, 1);
	id<MTLComputeCommandEncoder> enc = [cb computeCommandEncoder];
	[enc setComputePipelineState:find_pipe];
	[enc setBytes:&cu length:sizeof cu atIndex:0];
	[enc setBytes:u length:sizeof u atIndex:1];
	[enc setTexture:world atIndex:0];
	[enc setTexture:old_tex atIndex:1];
	[enc setTexture:state_tex[state_cur] atIndex:2];
	[enc setTexture:state_tex[state_cur ^ 1] atIndex:3];
	[enc dispatchThreads:grid threadsPerThreadgroup:group];
	state_cur ^= 1;
	[enc setComputePipelineState:out_pipe];
	[enc setBuffer:cell_buf offset:0 atIndex:1];
	[enc setBuffer:keep_buf offset:0 atIndex:2];
	[enc setBuffer:seen_buf offset:0 atIndex:3];
	[enc setBuffer:hold_buf offset:0 atIndex:4];
	[enc setTexture:state_tex[state_cur] atIndex:0];
	[enc setTexture:out_tex atIndex:1];
	[enc dispatchThreads:grid threadsPerThreadgroup:group];
	[enc endEncoding];

	if (past_count > 0 && hypot(order[0]->dx * lx, order[0]->dy * ly) < step)
		return;
	past_picture *p = past_count < XH_N ? &past[past_count] : order[XH_N - 1];
	p->layer = (int)(p - past);
	memmove(&order[1], &order[0], sizeof order[0] * (size_t)(past_count < XH_N ? past_count : XH_N - 1));
	order[0] = p;
	past_count += past_count < XH_N;
	p->dx = p->dy = 0;
	p->cam = cam;
	memcpy(p->lum, lum, sizeof p->lum);
	id<MTLBlitCommandEncoder> blit = [cb blitCommandEncoder];
	[blit copyFromTexture:world sourceSlice:0 sourceLevel:0
	         sourceOrigin:MTLOriginMake((NSUInteger)cu.origin.x, (NSUInteger)cu.origin.y, 0) sourceSize:grid
	            toTexture:old_tex destinationSlice:(NSUInteger)p->layer destinationLevel:0
	    destinationOrigin:MTLOriginMake(0, 0, 0)];
	[blit endEncoding];
}

// After that command buffer has finished. [Claude Opus 5.6, 2026-12-24]
void ts_cross_after_frame(void)
{
	int ready;
	os_unfair_lock_lock(&out_lock);
	ready = shared_ready;
	os_unfair_lock_unlock(&out_lock);
	publish(choose_shapes() + take_back(), ready || past_count == XH_N);
}
