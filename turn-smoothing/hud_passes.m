// Follows the game's Metal render passes and blits from one present to the next, to find
// where the HUD is drawn, and copies the picture just before it (the "pre-HUD copy").
// Why: when a game draws its HUD in its own final pass(es) over the finished scene, that
// copy is the world without the HUD. The warp then turns the copy and puts the newest
// frame's HUD on top, unmoved. The HUD mask is exactly where the final frame differs from
// the copy. A HUD drawn in the same pass as the last scene step has no boundary; render
// passes are not split in this round, so those games fall back to the Vision mask.
// ROSETTAISH_TURNSMOOTHING_LOG_PASSES=1 logs each frame's passes (also without the warp on).
// [Claude Opus 5.5, 2026-12-22]

#import "turn_smoothing.h"

#import <objc/runtime.h>
#import <os/lock.h>
#import <string.h>

#define MAX_PASSES 1024
#define MAX_INPUTS 6

// One render pass or blit copy. Texture identities are kept as raw pointers: they are
// only compared, never used. [Claude Opus 5.5, 2026-12-22]
typedef struct {
	char kind;              // 'R' render pass, 'B' blit copy
	void *target;           // colour attachment 0, or the blit's destination
	void *source;           // blit source
	int w, h;
	unsigned fmt;
	int load;               // MTLLoadAction of colour attachment 0
	int draws;
	int drawable;           // target is a game drawable's texture
	int ninputs;
	void *inputs[MAX_INPUTS];
	int copied;             // the pre-HUD copy was taken just before this pass
} pass_rec;

// The structure seen in recent frames, used to place the copy in the next frame.
typedef struct {
	int valid, usable;      // a boundary was found; it can feed the warp
	int final_drawable;     // the final image is the drawable itself
	void *final_tex;        // ... else this texture (copied to the drawable by a blit)
	int k;                  // index of the first HUD pass among passes writing it
	int w, h;
	unsigned fmt;
} hud_plan;

static os_unfair_lock pass_lock = OS_UNFAIR_LOCK_INIT;
static pass_rec passes[MAX_PASSES], analysed[MAX_PASSES];
static int npasses, ncompute, overflow;
static uint64_t frame_count;
static void *drawables[8];
static int drawable_next;
static hud_plan plan, last_candidate;
static int stable, armed;
static int writers_seen, pre_taken, pre_slot;
static char last_signature[512];
static id<MTLTexture> pre_slots[TS_SLOTS];

static __thread pass_rec *tls_pass;
static __thread void *tls_encoder;
__thread int ts_own_encoding;

#pragma mark - Hooked methods

typedef id (*render_enc_fn)(id, SEL, MTLRenderPassDescriptor *);
typedef id (*plain_enc_fn)(id, SEL);
typedef id (*dispatch_enc_fn)(id, SEL, NSUInteger);
typedef void (*end_fn)(id, SEL);
typedef void (*draw3_fn)(id, SEL, NSUInteger, NSUInteger, NSUInteger);
typedef void (*draw4_fn)(id, SEL, NSUInteger, NSUInteger, NSUInteger, NSUInteger);
typedef void (*draw5_fn)(id, SEL, NSUInteger, NSUInteger, NSUInteger, NSUInteger, NSUInteger);
typedef void (*draw_ind_fn)(id, SEL, NSUInteger, id, NSUInteger);
typedef void (*idx5_fn)(id, SEL, NSUInteger, NSUInteger, NSUInteger, id, NSUInteger);
typedef void (*idx6_fn)(id, SEL, NSUInteger, NSUInteger, NSUInteger, id, NSUInteger, NSUInteger);
typedef void (*idx8_fn)(id, SEL, NSUInteger, NSUInteger, NSUInteger, id, NSUInteger, NSUInteger, NSInteger,
                        NSUInteger);
typedef void (*idx_ind_fn)(id, SEL, NSUInteger, NSUInteger, id, NSUInteger, id, NSUInteger);
typedef void (*icb_fn)(id, SEL, id, NSRange);
typedef void (*set_tex_fn)(id, SEL, id, NSUInteger);
typedef void (*set_texs_fn)(id, SEL, __unsafe_unretained id const *, NSRange);
typedef void (*blit2_fn)(id, SEL, id, id);
typedef void (*blit9_fn)(id, SEL, id, NSUInteger, NSUInteger, MTLOrigin, MTLSize, id, NSUInteger, NSUInteger,
                         MTLOrigin);

static render_enc_fn next_render_enc;
static plain_enc_fn next_compute_enc;
static dispatch_enc_fn next_compute_enc_dispatch;
static end_fn next_end;
static draw3_fn next_draw3;
static draw4_fn next_draw4;
static draw5_fn next_draw5;
static draw_ind_fn next_draw_ind;
static idx5_fn next_idx5;
static idx6_fn next_idx6;
static idx8_fn next_idx8;
static idx_ind_fn next_idx_ind;
static icb_fn next_icb;
static set_tex_fn next_set_tex;
static set_texs_fn next_set_texs;
static blit2_fn next_blit2;
static blit9_fn next_blit9;

// Is t one of the last 8 drawable textures? Called with pass_lock held. [Claude Opus 5.5, 2026-12-22]
static int is_drawable(void *t)
{
	for (int i = 0; i < 8; i++)
		if (t != NULL && drawables[i] == t)
			return 1;
	return 0;
}

// Remembers the textures of drawables the game asked for; a pass drawing into one of
// them draws to the screen. [Claude Opus 5.5, 2026-12-22]
void ts_passes_note_drawable(id<MTLTexture> texture)
{
	void *t = (__bridge void *)texture;
	os_unfair_lock_lock(&pass_lock);
	if (!is_drawable(t)) {
		drawables[drawable_next] = t;
		drawable_next = (drawable_next + 1) % 8;
	}
	os_unfair_lock_unlock(&pass_lock);
}

// Does this pass write the image the plan copies from? Called with pass_lock held.
static int writes_final(const pass_rec *r)
{
	if (r->w != plan.w || r->h != plan.h || r->fmt != plan.fmt)
		return 0;
	return plan.final_drawable ? r->drawable : r->target == plan.final_tex;
}

// Copies the final image as it is before the first HUD pass, into the pre-HUD slot that
// the coming present will use. Encoded in the game's command buffer, so it is ordered
// after the scene and before the HUD. [Claude Opus 5.5, 2026-12-22]
static void take_pre_hud(id<MTLCommandBuffer> buffer, id<MTLTexture> tex)
{
	int slot = ts_peek_slot();
	if (slot < 0)
		return;
	os_unfair_lock_lock(&pass_lock);
	id<MTLTexture> dst = pre_slots[slot];
	os_unfair_lock_unlock(&pass_lock);
	if (dst == nil || dst.width != tex.width || dst.height != tex.height || dst.pixelFormat != tex.pixelFormat ||
	    dst.device != buffer.device) {
		MTLTextureDescriptor *d = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:tex.pixelFormat
		                                                                            width:tex.width
		                                                                           height:tex.height
		                                                                        mipmapped:NO];
		d.usage = MTLTextureUsageShaderRead;
		d.storageMode = MTLStorageModePrivate;
		dst = [buffer.device newTextureWithDescriptor:d];
		// Under the lock: another game thread may be reading the slot in ts_passes_pre_texture().
		// [Claude Opus 5.6, 2026-12-23]
		os_unfair_lock_lock(&pass_lock);
		pre_slots[slot] = dst;
		os_unfair_lock_unlock(&pass_lock);
	}
	if (dst == nil)
		return;
	ts_own_encoding = 1;
	id<MTLBlitCommandEncoder> blit = [buffer blitCommandEncoder];
	[blit copyFromTexture:tex toTexture:dst];
	[blit endEncoding];
	ts_own_encoding = 0;
	os_unfair_lock_lock(&pass_lock);
	pre_taken = 1;
	pre_slot = slot;
	os_unfair_lock_unlock(&pass_lock);
}

// A new render pass: record its target, and take the pre-HUD copy if the plan says the
// HUD starts here. Only the queue that presents the game's drawable is recorded, once it
// is known (Vision and other libraries have their own queues); our own encoders are not.
// Not seen: render passes the game encodes on a second queue.
// [Claude Opus 5.5, 2026-12-22]
static id hook_render_enc(id buffer, SEL sel, MTLRenderPassDescriptor *d)
{
	void *q = (__bridge void *)[(id<MTLCommandBuffer>)buffer commandQueue];
	if (!atomic_load(&ts_tracking) || ts_own_encoding || q == (__bridge void *)ts_queue ||
	    (ts_game_queue != NULL && q != ts_game_queue))
		return next_render_enc(buffer, sel, d);

	id<MTLTexture> t = d.colorAttachments[0].texture;
	pass_rec *rec = NULL;
	int copy = 0;
	os_unfair_lock_lock(&pass_lock);
	if (npasses < MAX_PASSES) {
		rec = &passes[npasses++];
		memset(rec, 0, sizeof *rec);
		rec->kind = 'R';
		rec->target = (__bridge void *)t;
		if (t != nil) {
			rec->w = (int)t.width;
			rec->h = (int)t.height;
			rec->fmt = (unsigned)t.pixelFormat;
		}
		rec->load = (int)d.colorAttachments[0].loadAction;
		rec->drawable = is_drawable(rec->target);
		if (armed && plan.usable && atomic_load(&ts_enabled) && atomic_load(&ts_hud_mode) == 1 && t != nil &&
		    writes_final(rec) && writers_seen++ == plan.k && !pre_taken)
			copy = 1;
	} else {
		overflow++;
	}
	os_unfair_lock_unlock(&pass_lock);

	if (copy && !t.framebufferOnly && t.storageMode != MTLStorageModeMemoryless) {
		take_pre_hud(buffer, t);
		rec->copied = 1;
	}
	id enc = next_render_enc(buffer, sel, d);
	tls_encoder = (__bridge void *)enc;
	tls_pass = rec;
	return enc;
}

// Compute passes are only counted: their outputs are not followed in this round. [Claude Opus 5.5, 2026-12-22]
static id hook_compute_enc(id buffer, SEL sel)
{
	if (atomic_load(&ts_tracking) && !ts_own_encoding &&
	    (ts_game_queue == NULL || (__bridge void *)[(id<MTLCommandBuffer>)buffer commandQueue] == ts_game_queue))
		__atomic_fetch_add(&ncompute, 1, __ATOMIC_RELAXED);
	return next_compute_enc(buffer, sel);
}

static id hook_compute_enc_dispatch(id buffer, SEL sel, NSUInteger type)
{
	if (atomic_load(&ts_tracking) && !ts_own_encoding &&
	    (ts_game_queue == NULL || (__bridge void *)[(id<MTLCommandBuffer>)buffer commandQueue] == ts_game_queue))
		__atomic_fetch_add(&ncompute, 1, __ATOMIC_RELAXED);
	return next_compute_enc_dispatch(buffer, sel, type);
}

// Draw calls, counted on the pass opened by this thread. Why thread-local: a lookup per
// draw must be cheap, and an encoder is used by one thread at a time in practice.
// [Claude Opus 5.5, 2026-12-22]
#define COUNT_DRAW(enc)                                                       \
	do {                                                                      \
		if ((__bridge void *)(enc) == tls_encoder && tls_pass != NULL)        \
			tls_pass->draws++;                                                \
	} while (0)

// One wrapper per draw method signature; each counts and calls the original. [Claude Opus 5.5, 2026-12-22]
static void hook_draw3(id e, SEL s, NSUInteger a, NSUInteger b, NSUInteger c)
{
	COUNT_DRAW(e);
	next_draw3(e, s, a, b, c);
}

static void hook_draw4(id e, SEL s, NSUInteger a, NSUInteger b, NSUInteger c, NSUInteger d)
{
	COUNT_DRAW(e);
	next_draw4(e, s, a, b, c, d);
}

static void hook_draw5(id e, SEL s, NSUInteger a, NSUInteger b, NSUInteger c, NSUInteger d, NSUInteger f)
{
	COUNT_DRAW(e);
	next_draw5(e, s, a, b, c, d, f);
}

static void hook_draw_ind(id e, SEL s, NSUInteger a, id b, NSUInteger c)
{
	COUNT_DRAW(e);
	next_draw_ind(e, s, a, b, c);
}

static void hook_idx5(id e, SEL s, NSUInteger a, NSUInteger b, NSUInteger c, id d, NSUInteger f)
{
	COUNT_DRAW(e);
	next_idx5(e, s, a, b, c, d, f);
}

static void hook_idx6(id e, SEL s, NSUInteger a, NSUInteger b, NSUInteger c, id d, NSUInteger f, NSUInteger g)
{
	COUNT_DRAW(e);
	next_idx6(e, s, a, b, c, d, f, g);
}

static void hook_idx8(id e, SEL s, NSUInteger a, NSUInteger b, NSUInteger c, id d, NSUInteger f, NSUInteger g,
                      NSInteger h, NSUInteger i)
{
	COUNT_DRAW(e);
	next_idx8(e, s, a, b, c, d, f, g, h, i);
}

static void hook_idx_ind(id e, SEL s, NSUInteger a, NSUInteger b, id c, NSUInteger d, id f, NSUInteger g)
{
	COUNT_DRAW(e);
	next_idx_ind(e, s, a, b, c, d, f, g);
}

// Indirect command buffers: counted as one draw per command in the range. [Claude Opus 5.5, 2026-12-22]
static void hook_icb(id e, SEL s, id buffer, NSRange range)
{
	if ((__bridge void *)e == tls_encoder && tls_pass != NULL)
		tls_pass->draws += (int)range.length;
	next_icb(e, s, buffer, range);
}

// Fragment textures are the pass's inputs, used to follow a final copy back to the image
// it copies. Textures reached only through argument buffers are not seen.
// [Claude Opus 5.5, 2026-12-22]
static void add_input(id e, id tex)
{
	if ((__bridge void *)e != tls_encoder || tls_pass == NULL || tex == nil)
		return;
	void *t = (__bridge void *)tex;
	for (int i = 0; i < tls_pass->ninputs; i++)
		if (tls_pass->inputs[i] == t)
			return;
	if (tls_pass->ninputs < MAX_INPUTS)
		tls_pass->inputs[tls_pass->ninputs++] = t;
}

// The two ways to bind fragment textures. [Claude Opus 5.5, 2026-12-22]
static void hook_set_tex(id e, SEL s, id tex, NSUInteger index)
{
	add_input(e, tex);
	next_set_tex(e, s, tex, index);
}

static void hook_set_texs(id e, SEL s, __unsafe_unretained id const *texs, NSRange range)
{
	for (NSUInteger i = 0; texs != NULL && i < range.length; i++)
		add_input(e, texs[i]);
	next_set_texs(e, s, texs, range);
}

// The pass ends: draws on this encoder no longer count. [Claude Opus 5.5, 2026-12-22]
static void hook_end(id e, SEL s)
{
	if ((__bridge void *)e == tls_encoder) {
		tls_encoder = NULL;
		tls_pass = NULL;
	}
	next_end(e, s);
}

// A blit copy between textures: recorded as a pass, so a final "copy to the drawable" is
// seen. Our own copies are skipped. [Claude Opus 5.5, 2026-12-22]
static void record_blit(id src, id dst)
{
	if (!atomic_load(&ts_tracking) || ts_own_encoding || dst == nil)
		return;
	id<MTLTexture> t = dst;
	os_unfair_lock_lock(&pass_lock);
	if (npasses < MAX_PASSES) {
		pass_rec *rec = &passes[npasses++];
		memset(rec, 0, sizeof *rec);
		rec->kind = 'B';
		rec->target = (__bridge void *)dst;
		rec->source = (__bridge void *)src;
		rec->w = (int)t.width;
		rec->h = (int)t.height;
		rec->fmt = (unsigned)t.pixelFormat;
		rec->drawable = is_drawable(rec->target);
		if (armed && plan.usable && writes_final(rec))
			writers_seen++;
	} else {
		overflow++;
	}
	os_unfair_lock_unlock(&pass_lock);
}

// The two texture-to-texture copy methods. [Claude Opus 5.5, 2026-12-22]
static void hook_blit2(id e, SEL s, id src, id dst)
{
	record_blit(src, dst);
	next_blit2(e, s, src, dst);
}

static void hook_blit9(id e, SEL s, id src, NSUInteger ss, NSUInteger sl, MTLOrigin so, MTLSize sz, id dst,
                       NSUInteger ds, NSUInteger dl, MTLOrigin dor)
{
	record_blit(src, dst);
	next_blit9(e, s, src, ss, sl, so, sz, dst, ds, dl, dor);
}

// Hooks one method and counts it. [Claude Opus 5.5, 2026-12-22]
#define HOOK(cls, name, fn, prev) n += ts_interpose(cls, name, (IMP)(fn), (IMP *)&(prev))

// Finds the encoder classes this device uses from probe encoders on our own queue, then
// hooks them. Same probe approach as the command buffer hooks in turn_smoothing.m.
// [Claude Opus 5.5, 2026-12-22]
void ts_passes_install(id<MTLDevice> device, Class buffer_class)
{
	MTLTextureDescriptor *td = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatBGRA8Unorm
	                                                                             width:4
	                                                                            height:4
	                                                                         mipmapped:NO];
	td.usage = MTLTextureUsageRenderTarget;
	td.storageMode = MTLStorageModePrivate;
	id<MTLTexture> probe_tex = [device newTextureWithDescriptor:td];
	MTLRenderPassDescriptor *pd = [MTLRenderPassDescriptor renderPassDescriptor];
	pd.colorAttachments[0].texture = probe_tex;
	pd.colorAttachments[0].loadAction = MTLLoadActionClear;
	id<MTLCommandBuffer> cb = [ts_queue commandBuffer];
	id<MTLRenderCommandEncoder> re = [cb renderCommandEncoderWithDescriptor:pd];
	Class render_class = object_getClass(re);
	[re endEncoding];
	id<MTLBlitCommandEncoder> be = [cb blitCommandEncoder];
	Class blit_class = object_getClass(be);
	[be endEncoding];
	[cb commit];

	int n = 0;
	HOOK(buffer_class, "renderCommandEncoderWithDescriptor:", hook_render_enc, next_render_enc);
	HOOK(buffer_class, "computeCommandEncoder", hook_compute_enc, next_compute_enc);
	HOOK(buffer_class, "computeCommandEncoderWithDispatchType:", hook_compute_enc_dispatch, next_compute_enc_dispatch);
	HOOK(render_class, "drawPrimitives:vertexStart:vertexCount:", hook_draw3, next_draw3);
	HOOK(render_class, "drawPrimitives:vertexStart:vertexCount:instanceCount:", hook_draw4, next_draw4);
	HOOK(render_class, "drawPrimitives:vertexStart:vertexCount:instanceCount:baseInstance:", hook_draw5, next_draw5);
	HOOK(render_class, "drawPrimitives:indirectBuffer:indirectBufferOffset:", hook_draw_ind, next_draw_ind);
	HOOK(render_class, "drawIndexedPrimitives:indexCount:indexType:indexBuffer:indexBufferOffset:", hook_idx5,
	     next_idx5);
	HOOK(render_class, "drawIndexedPrimitives:indexCount:indexType:indexBuffer:indexBufferOffset:instanceCount:",
	     hook_idx6, next_idx6);
	HOOK(render_class,
	     "drawIndexedPrimitives:indexCount:indexType:indexBuffer:indexBufferOffset:instanceCount:baseVertex:"
	     "baseInstance:",
	     hook_idx8, next_idx8);
	HOOK(render_class, "drawIndexedPrimitives:indexType:indexBuffer:indexBufferOffset:indirectBuffer:"
	                   "indirectBufferOffset:",
	     hook_idx_ind, next_idx_ind);
	HOOK(render_class, "executeCommandsInBuffer:withRange:", hook_icb, next_icb);
	HOOK(render_class, "setFragmentTexture:atIndex:", hook_set_tex, next_set_tex);
	HOOK(render_class, "setFragmentTextures:withRange:", hook_set_texs, next_set_texs);
	HOOK(render_class, "endEncoding", hook_end, next_end);
	HOOK(blit_class, "copyFromTexture:toTexture:", hook_blit2, next_blit2);
	HOOK(blit_class, "copyFromTexture:sourceSlice:sourceLevel:sourceOrigin:sourceSize:toTexture:"
	                 "destinationSlice:destinationLevel:destinationOrigin:",
	     hook_blit9, next_blit9);
	ts_log("pass tracking: %s, %s, %d of 18 methods hooked", class_getName(render_class),
	       class_getName(blit_class), n);
}

#pragma mark - Per frame analysis

// Load action as a word for the log. [Claude Opus 5.5, 2026-12-22]
static const char *load_name(int load)
{
	return load == MTLLoadActionLoad ? "load" : load == MTLLoadActionClear ? "clear" : "dontcare";
}

// Short names for textures in one frame's log: D for a drawable, T0, T1... in order of
// first appearance. [Claude Opus 5.5, 2026-12-22]
static void tex_name(void *t, void **seen, int *nseen, int drawable, char *out, size_t n)
{
	if (drawable) {
		snprintf(out, n, "D");
		return;
	}
	if (t == NULL) {
		snprintf(out, n, "-");
		return;
	}
	for (int i = 0; i < *nseen; i++)
		if (seen[i] == t) {
			snprintf(out, n, "T%d", i);
			return;
		}
	if (*nseen < 64)
		seen[(*nseen)++] = t;
	snprintf(out, n, "T%d", *nseen - 1);
}

typedef struct {
	hud_plan plan;
	char reason[200];
	int hud_passes, hud_draws, final_index;
	void *final_image;
} analysis;

// Finds the final image and the HUD boundary in one frame's passes.
// Rules: the final image is the drawable, or the texture blitted into it last. Among the
// passes writing that image, the last one that overwrites it (clear/don't-care load, or a
// blit) is the last scene step; passes after it that load and draw over it are the HUD.
// A final copy made by a shader (scaling, tone mapping) is followed for the log but not
// used, because the copy would be in another colour space or size. [Claude Opus 5.5, 2026-12-22]
static analysis analyse(const pass_rec *p, int n, void *presented)
{
	analysis a;
	memset(&a, 0, sizeof a);
	a.final_index = -1;
	int last = -1;
	for (int i = 0; i < n; i++)
		if (p[i].target == presented)
			last = i;
	if (last < 0) {
		snprintf(a.reason, sizeof a.reason, "the drawable is not written by a tracked render pass or blit "
		                                     "(compute or an untracked path)");
		return a;
	}
	void *final = presented;
	int final_drawable = 1, via_shader = 0;
	const pass_rec *lp = &p[last];
	if (lp->kind == 'B' && lp->source != NULL) {
		final = lp->source;
		final_drawable = 0;
	} else if (lp->kind == 'R' && lp->draws <= 2 && lp->load != MTLLoadActionLoad && lp->ninputs > 0) {
		for (int j = last - 1; j >= 0 && final == presented; j--)
			for (int i = 0; i < lp->ninputs; i++)
				if (p[j].target == lp->inputs[i]) {
					final = lp->inputs[i];
					final_drawable = 0;
					via_shader = 1;
				}
	}
	a.final_image = final;

	int w[MAX_PASSES], nw = 0;
	int limit = final_drawable ? n : last;
	for (int i = 0; i < limit; i++)
		if (p[i].target == final)
			w[nw++] = i;
	int j = -1;
	for (int i = 0; i < nw; i++)
		if (p[w[i]].kind == 'B' || p[w[i]].load != MTLLoadActionLoad)
			j = i;
	if (nw == 0) {
		snprintf(a.reason, sizeof a.reason, "no pass writes the final image");
		return a;
	}
	a.final_index = w[nw - 1];
	if (j < 0) {
		snprintf(a.reason, sizeof a.reason, "every pass on the final image loads what was there; no scene step found");
		return a;
	}
	if (j == nw - 1) {
		snprintf(a.reason, sizeof a.reason, "no boundary found: nothing is drawn over the final image after its last "
		                                     "full write (HUD in the same pass, or no HUD)");
		return a;
	}
	const pass_rec *first = &p[w[j + 1]];
	a.plan = (hud_plan){
		.valid = 1,
		.usable = !via_shader,
		.final_drawable = final_drawable,
		.final_tex = final_drawable ? NULL : final,
		.k = j + 1,
		.w = first->w,
		.h = first->h,
		.fmt = first->fmt,
	};
	a.hud_passes = nw - (j + 1);
	for (int i = j + 1; i < nw; i++)
		a.hud_draws += p[w[i]].draws;
	snprintf(a.reason, sizeof a.reason, "HUD boundary before pass %d (%d HUD pass%s, %d draws)%s", w[j + 1],
	         a.hud_passes, a.hud_passes == 1 ? "" : "es", a.hud_draws,
	         via_shader ? ", but the final image reaches the screen through a shader copy: not used"
	                    : ", pre-HUD copy usable");
	return a;
}

// Logs one frame's passes. [Claude Opus 5.5, 2026-12-22]
static void log_frame(const pass_rec *p, int n, int compute, const analysis *a, uint64_t frame, int lost)
{
	void *seen[64];
	int nseen = 0, nr = 0, nb = 0;
	for (int i = 0; i < n; i++) {
		if (p[i].kind == 'R')
			nr++;
		else
			nb++;
	}
	char fname[16];
	int final_is_drawable = a->final_image != NULL && a->final_index >= 0 && p[a->final_index].drawable;
	tex_name(a->final_image, seen, &nseen, final_is_drawable, fname, sizeof fname);
	ts_log("passes frame %llu: %d render, %d blit, %d compute%s; final image %s; %s", (unsigned long long)frame, nr,
	       nb, compute, lost ? " (more not recorded)" : "", a->final_image ? fname : "?", a->reason);
	for (int i = 0; i < n; i++) {
		char t[16], s[16];
		tex_name(p[i].target, seen, &nseen, p[i].drawable, t, sizeof t);
		if (p[i].kind == 'B') {
			tex_name(p[i].source, seen, &nseen, 0, s, sizeof s);
			ts_log("  %3d blit   %s -> %s %dx%d fmt %u", i, s, t, p[i].w, p[i].h, p[i].fmt);
			continue;
		}
		char in[64] = "";
		for (int k = 0; k < p[i].ninputs; k++) {
			char nm[16];
			tex_name(p[i].inputs[k], seen, &nseen, 0, nm, sizeof nm);
			strlcat(in, k ? "," : "", sizeof in);
			strlcat(in, nm, sizeof in);
		}
		ts_log("  %3d render %s %dx%d fmt %u %s draws %d inputs %s%s", i, t, p[i].w, p[i].h, p[i].fmt,
		       load_name(p[i].load), p[i].draws, p[i].ninputs ? in : "-", p[i].copied ? "  [pre-HUD copy here]" : "");
	}
}

// Frame structure as text, to log again only when it changes. [Claude Opus 5.5, 2026-12-22]
static void signature(const pass_rec *p, int n, char *out, size_t size)
{
	void *seen[64];
	int nseen = 0;
	out[0] = 0;
	for (int i = 0; i < n && strlen(out) + 24 < size; i++) {
		char t[16], item[32];
		tex_name(p[i].target, seen, &nseen, p[i].drawable, t, sizeof t);
		snprintf(item, sizeof item, "%c%s%c ", p[i].kind, t, p[i].kind == 'R' ? load_name(p[i].load)[0] : '-');
		strlcat(out, item, size);
	}
}

// End of a frame (the game's present is being committed): analyse, update the plan, log,
// and tell the capture whether a pre-HUD copy was taken. The plan arms after the same
// structure is seen in 3 frames in a row. [Claude Opus 5.5, 2026-12-22]
ts_pre_info ts_passes_frame_end(id<MTLTexture> presented)
{
	ts_pre_info info = {0, 0};
	if (!atomic_load(&ts_tracking))
		return info;
	os_unfair_lock_lock(&pass_lock);
	int n = npasses, compute = ncompute, lost = overflow;
	memcpy(analysed, passes, sizeof(pass_rec) * (size_t)n);
	info.has_pre = pre_taken;
	info.slot = pre_slot;
	npasses = ncompute = overflow = 0;
	writers_seen = pre_taken = 0;
	uint64_t frame = ++frame_count;
	os_unfair_lock_unlock(&pass_lock);

	analysis a = analyse(analysed, n, (__bridge void *)presented);
	int same = a.plan.valid && last_candidate.valid && a.plan.final_drawable == last_candidate.final_drawable &&
	           a.plan.final_tex == last_candidate.final_tex && a.plan.k == last_candidate.k &&
	           a.plan.w == last_candidate.w && a.plan.h == last_candidate.h && a.plan.fmt == last_candidate.fmt;
	stable = a.plan.valid ? (same ? stable + 1 : 1) : 0;
	last_candidate = a.plan;
	os_unfair_lock_lock(&pass_lock);
	int was_armed = armed;
	if (stable >= 3) {
		plan = a.plan;
		armed = 1;
	} else if (!a.plan.valid) {
		armed = 0;
	}
	int now_armed = armed && plan.usable;
	os_unfair_lock_unlock(&pass_lock);
	if (now_armed != was_armed)
		ts_log("pre-HUD copy %s", now_armed ? "armed: the HUD has its own final pass(es)" : "off");

	if (atomic_load(&ts_log_passes)) {
		char sig[512];
		signature(analysed, n, sig, sizeof sig);
		if (frame <= 3 || frame % 300 == 0 || strcmp(sig, last_signature) != 0) {
			log_frame(analysed, n, compute, &a, frame, lost);
			strlcpy(last_signature, sig, sizeof last_signature);
		}
	}
	if (!info.has_pre || !a.plan.valid || !a.plan.usable)
		info.has_pre = 0;
	return info;
}

// The pre-HUD copy in a slot, and whether a usable plan is armed. [Claude Opus 5.5, 2026-12-22]
id<MTLTexture> ts_passes_pre_texture(int slot)
{
	os_unfair_lock_lock(&pass_lock);
	id<MTLTexture> tex = pre_slots[slot];
	os_unfair_lock_unlock(&pass_lock);
	return tex;
}

int ts_passes_armed(void)
{
	os_unfair_lock_lock(&pass_lock);
	int a = armed && plan.usable;
	os_unfair_lock_unlock(&pass_lock);
	return a;
}
