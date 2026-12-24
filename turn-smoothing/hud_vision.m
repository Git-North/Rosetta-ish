// HUD mask from Vision, for games where the pre-HUD copy cannot be taken (the HUD shares
// a pass with the scene). No trained model: Apple's optical flow and text recognition only.
// A few times a second, two consecutive game frames are downscaled to 640x360 and handed to
// VNGenerateOpticalFlowRequest. Where the camera turned, each 2x2 cell's flow is compared
// with the flow the turn predicts. A cell that stays put is HUD evidence; one that moves as
// predicted is world evidence; one that moves otherwise, in the same place over and over,
// is HUD that moves on its own (a rotating minimap). Evidence builds up over time and fades
// slowly. While the camera is still, VNRecognizeTextRequest adds HUD text. Vision picks
// the Neural Engine, GPU or CPU itself; ROSETTAISH_TURNSMOOTHING_VISION_BENCH=1 times each.
// [Claude Opus 5.5, 2026-12-22]

#import "turn_smoothing.h"

#import <stdatomic.h>
#import <CoreML/CoreML.h>
#import <CoreVideo/CoreVideo.h>
#import <Vision/Vision.h>
#import <mach/mach.h>
#import <os/lock.h>
#import <sys/resource.h>
#import <time.h>

// Picture size for optical flow (ROSETTAISH_TURNSMOOTHING_VISION_SIZE=WxH, default 640x360)
// and accuracy (ROSETTAISH_TURNSMOOTHING_VISION_ACCURACY=low|medium|high). [Claude Opus 5.5, 2026-12-22]
static int VW = 640, VH = 360;
static VNGenerateOpticalFlowRequestComputationAccuracy accuracy = VNGenerateOpticalFlowRequestComputationAccuracyMedium;
// Compute device: Vision's own pick unless ROSETTAISH_TURNSMOOTHING_VISION_DEVICE names one
// (gpu, cpu, ane) that the request supports. [Claude Opus 5.5, 2026-12-22]
static NSString *device_name;
#define TW 1280
#define TH 720
static double update_interval = 0.25;   // seconds between flow updates (..._VISION_INTERVAL_MS)
#define TEXT_INTERVAL 1.0

static dispatch_queue_t vision_queue;
static CVMetalTextureCacheRef cache;
static CVPixelBufferRef pb[2], text_pb;
static CVMetalTextureRef cvt[2], text_cvt;
static id<MTLComputePipelineState> down_pipe, grid_pipe;
static id<MTLBuffer> grid_buf;
static int ready, failed;

// State machine on the processing queue: 0 idle, 1 take frame A, 2 take frame B, 3 run.
// Atomic because the processing queue and the Vision queue hand over to each other with it.
// last_run needs no more: it is written before vstate becomes 0 and read only after that was
// seen. [Claude Opus 5.6, 2026-12-24]
static atomic_int vstate;
static double game_aspect = 9.0 / 16;   // height / width of the game's picture
static double va_t, vb_t, last_run, last_text;
static int grid_pending, text_due;

// Evidence per grid cell (positive: HUD), the exact mask grid from the pre-HUD copy for
// comparison, and the mask texture the warp samples. [Claude Opus 5.5, 2026-12-22]
static float evidence[TS_GW * TS_GH];
static float exact_grid[TS_GW * TS_GH];
static uint8_t mask_bytes[TS_GW * TS_GH];
static int exact_valid;
static os_unfair_lock grid_lock = OS_UNFAIR_LOCK_INIT;
static id<MTLTexture> mask_tex[2];
static atomic_int mask_index = -1;

// Flow calibration: Vision's vector units and sign, learned against the predicted flow.
static double cal_num, cal_den;
static int cal_n;
static double flow_scale;

static struct {
	int updates, texts, ignored;
	double flow_ms, flow_cpu_ms, flow_proc_ms, flow_gpu_ms;
	double text_ms, text_proc_ms, text_gpu_ms;
	double iou, precision, recall;
	int compared;
} st;

#pragma mark - Measuring

// CPU of this thread, CPU of the whole process, and GPU time. Why all three: Vision runs
// work on its own threads and on the GPU or Neural Engine. GPU time is taken from Vision's
// own command buffers (ts_gpu_measure), because the task GPU counter stays 0 on Apple GPUs;
// Neural Engine time is not counted anywhere here. [Claude Opus 5.5, 2026-12-22]
static double thread_cpu(void)
{
	struct timespec ts;
	clock_gettime(CLOCK_THREAD_CPUTIME_ID, &ts);
	return ts.tv_sec + ts.tv_nsec * 1e-9;
}

static double process_cpu(void)
{
	struct rusage r;
	getrusage(RUSAGE_SELF, &r);
	return r.ru_utime.tv_sec + r.ru_utime.tv_usec * 1e-6 + r.ru_stime.tv_sec + r.ru_stime.tv_usec * 1e-6;
}

uint64_t ts_task_gpu_ns(void)
{
	struct task_power_info_v2 info;
	mach_msg_type_number_t count = TASK_POWER_INFO_V2_COUNT;
	if (task_info(mach_task_self(), TASK_POWER_INFO_V2, (task_info_t)&info, &count) != KERN_SUCCESS)
		return 0;
	return info.gpu_energy.task_gpu_utilisation;
}

typedef struct {
	double wall, thread, proc, gpu;
} cost;

static cost cost_now(void)
{
	return (cost){ts_now(), thread_cpu(), process_cpu(), ts_task_gpu_ns() * 1e-9};
}

static cost cost_since(cost a)
{
	cost b = cost_now();
	return (cost){b.wall - a.wall, b.thread - a.thread, b.proc - a.proc, b.gpu - a.gpu};
}

#pragma mark - Set-up and frame intake

// IOSurface-backed pixel buffer with a Metal texture on the same memory, so the GPU
// downscale feeds Vision without a copy. [Claude Opus 5.5, 2026-12-22]
static int make_buffer(int w, int h, CVPixelBufferRef *out, CVMetalTextureRef *tex)
{
	NSDictionary *attrs = @{
		(id)kCVPixelBufferMetalCompatibilityKey : @YES,
		(id)kCVPixelBufferIOSurfacePropertiesKey : @{},
	};
	if (CVPixelBufferCreate(NULL, w, h, kCVPixelFormatType_32BGRA, (__bridge CFDictionaryRef)attrs, out) != 0)
		return 0;
	NSDictionary *tattrs = @{(id)kCVMetalTextureUsage : @(MTLTextureUsageShaderRead | MTLTextureUsageShaderWrite)};
	return CVMetalTextureCacheCreateTextureFromImage(NULL, cache, *out, (__bridge CFDictionaryRef)tattrs,
	                                                 MTLPixelFormatBGRA8Unorm, w, h, 0, tex) == 0;
}

// Reads the Vision settings and makes the pixel buffers, pipelines, comparison buffer and
// the two mask textures (written in turn, so the warp never samples one being written).
// [Claude Opus 5.5, 2026-12-22]
static int setup(void)
{
	const char *size = getenv("ROSETTAISH_TURNSMOOTHING_VISION_SIZE");
	const char *acc = getenv("ROSETTAISH_TURNSMOOTHING_VISION_ACCURACY");
	if (size)
		sscanf(size, "%dx%d", &VW, &VH);
	VW = VW < 64 ? 64 : VW;
	VH = VH < 36 ? 36 : VH;
	if (acc && !strcmp(acc, "low"))
		accuracy = VNGenerateOpticalFlowRequestComputationAccuracyLow;
	else if (acc && !strcmp(acc, "high"))
		accuracy = VNGenerateOpticalFlowRequestComputationAccuracyHigh;
	const char *interval = getenv("ROSETTAISH_TURNSMOOTHING_VISION_INTERVAL_MS");
	if (interval)
		update_interval = atof(interval) / 1000;
	const char *dev = getenv("ROSETTAISH_TURNSMOOTHING_VISION_DEVICE");
	if (dev && strcmp(dev, "auto"))
		device_name = @(dev);
	ts_log("vision: flow on %dx%d pictures, accuracy %s, device %s", VW, VH, acc ? acc : "medium", dev ? dev : "auto");
	if (CVMetalTextureCacheCreate(NULL, NULL, ts_device, NULL, &cache) != 0)
		return 0;
	if (!make_buffer(VW, VH, &pb[0], &cvt[0]) || !make_buffer(VW, VH, &pb[1], &cvt[1]) ||
	    !make_buffer(TW, TH, &text_pb, &text_cvt))
		return 0;
	NSError *err = nil;
	down_pipe = [ts_device newComputePipelineStateWithFunction:[ts_library newFunctionWithName:@"ts_down"] error:&err];
	grid_pipe = [ts_device newComputePipelineStateWithFunction:[ts_library newFunctionWithName:@"ts_hud_grid"]
	                                                     error:&err];
	grid_buf = [ts_device newBufferWithLength:TS_GW * TS_GH * sizeof(float) options:MTLResourceStorageModeShared];
	MTLTextureDescriptor *d = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatR8Unorm
	                                                                            width:TS_GW
	                                                                           height:TS_GH
	                                                                        mipmapped:NO];
	d.usage = MTLTextureUsageShaderRead;
	d.storageMode = MTLStorageModeShared;
	mask_tex[0] = [ts_device newTextureWithDescriptor:d];
	mask_tex[1] = [ts_device newTextureWithDescriptor:d];
	vision_queue = dispatch_queue_create("turn_smoothing.vision", DISPATCH_QUEUE_SERIAL);
	if (!down_pipe || !grid_pipe || !mask_tex[0]) {
		ts_log("vision set-up failed: %s", err.localizedDescription.UTF8String);
		return 0;
	}
	return 1;
}

// Downscales the game frame into a Vision pixel buffer. [Claude Opus 5.5, 2026-12-22]
static void encode_down(id<MTLComputeCommandEncoder> enc, id<MTLTexture> src, CVMetalTextureRef dst)
{
	id<MTLTexture> t = CVMetalTextureGetTexture(dst);
	[enc setComputePipelineState:down_pipe];
	[enc setTexture:src atIndex:0];
	[enc setTexture:t atIndex:1];
	[enc dispatchThreads:MTLSizeMake(t.width, t.height, 1) threadsPerThreadgroup:MTLSizeMake(16, 16, 1)];
}

// Called for every game frame on the processing queue, inside its command buffer: takes
// frame A, then the next frame B (and its exact mask grid when a pre-HUD copy exists),
// then hands the pair to the Vision queue after the buffer completes. Vision runs only
// where it is needed (no pre-HUD copy) unless comparing. [Claude Opus 5.5, 2026-12-22]
void ts_vision_frame(id<MTLCommandBuffer> cb, id<MTLTexture> final_image, id<MTLTexture> pre_hud, double t)
{
	int mode = atomic_load(&ts_hud_mode);
	if (mode == 0 || failed)
		return;
	if (mode == 1 && ts_passes_armed() && !atomic_load(&ts_vision_compare))
		return;
	if (!ready) {
		ready = setup();
		failed = !ready;
		if (failed)
			return;
	}
	double now = ts_now();
	if (vstate == 0 && now - last_run >= update_interval)
		vstate = 1;
	if (vstate != 1 && vstate != 2)
		return;
	id<MTLComputeCommandEncoder> enc = [cb computeCommandEncoder];
	if (vstate == 1) {
		encode_down(enc, final_image, cvt[0]);
		va_t = t;
		vstate = 2;
	} else {
		encode_down(enc, final_image, cvt[1]);
		vb_t = t;
		game_aspect = (double)final_image.height / final_image.width;
		text_due = now - last_text >= TEXT_INTERVAL;
		if (text_due)
			encode_down(enc, final_image, text_cvt);
		grid_pending = pre_hud != nil;
		if (pre_hud != nil) {
			simd_uint2 gs = {TS_GW, TS_GH};
			[enc setComputePipelineState:grid_pipe];
			[enc setTexture:pre_hud atIndex:0];
			[enc setTexture:final_image atIndex:1];
			[enc setBuffer:grid_buf offset:0 atIndex:0];
			[enc setBytes:&gs length:sizeof gs atIndex:1];
			[enc dispatchThreads:MTLSizeMake(TS_GW, TS_GH, 1) threadsPerThreadgroup:MTLSizeMake(16, 16, 1)];
		}
		vstate = 3;
	}
	[enc endEncoding];
}

static void run_vision(void);

// After the frame's command buffer completed: start the Vision work for a full pair.
// [Claude Opus 5.5, 2026-12-22]
void ts_vision_after_frame(void)
{
	if (vstate != 3)
		return;
	vstate = 4;
	if (grid_pending) {
		os_unfair_lock_lock(&grid_lock);
		memcpy(exact_grid, grid_buf.contents, sizeof exact_grid);
		exact_valid = 1;
		os_unfair_lock_unlock(&grid_lock);
	}
	dispatch_async(vision_queue, ^{ run_vision(); });
}

#pragma mark - Vision work

// IEEE half to float, written out so the x86_64 slice needs no _Float16 support.
// [Claude Opus 5.5, 2026-12-22]
static float half_to_float(uint16_t h)
{
	uint32_t sign = (uint32_t)(h & 0x8000) << 16, exp = (h >> 10) & 0x1f, man = h & 0x3ff;
	if (exp == 0)
		return (sign ? -1.0f : 1.0f) * ldexpf((float)man, -24);
	if (exp == 31)
		return man ? NAN : (sign ? -INFINITY : INFINITY);
	uint32_t bits = sign | ((exp + 112) << 23) | (man << 13);
	float f;
	memcpy(&f, &bits, sizeof f);
	return f;
}

// Where the turn between frames A and B moves the picture at a point of A (pixels of the
// 640x360 frame): ray through A's pixel -> world -> B's camera -> B's pixel.
// [Claude Opus 5.5, 2026-12-22]
static simd_float2 predicted_flow(simd_float3x3 rel, double t, double aspect, double u, double v)
{
	simd_float3 r = {(float)((u - 0.5) * 2 * t), (float)(-(v - 0.5) * 2 * aspect * t), 1};
	simd_float3 q = simd_mul(rel, r);
	if (q.z <= 1e-3)
		return (simd_float2){1e3f, 1e3f};
	double ub = q.x / q.z / t / 2 + 0.5, vb = -q.y / q.z / t / (2 * aspect) + 0.5;
	return (simd_float2){(float)((ub - u) * VW), (float)((vb - v) * VH)};
}

// Times the flow request on each compute device Vision offers, once, when asked by
// ROSETTAISH_TURNSMOOTHING_VISION_BENCH=1. The process's own CPU and GPU use while idle is
// measured first and taken off, since the game keeps running. [Claude Opus 5.5, 2026-12-22]
static void bench(VNSequenceRequestHandler *seq, VNGenerateOpticalFlowRequest *req)
{
	cost idle0 = cost_now();
	usleep(300000);
	cost idle = cost_since(idle0);
	double cpu_rate = idle.proc / idle.wall, gpu_rate = idle.gpu / idle.wall;
	ts_log("vision bench: background use while idle %.0f%% CPU, %.1f%% GPU", cpu_rate * 100, gpu_rate * 100);

	NSError *err = nil;
	NSArray *devices = [req supportedComputeStageDevicesAndReturnError:&err][VNComputeStageMain];
	NSMutableArray *choices = [NSMutableArray arrayWithObject:[NSNull null]];
	[choices addObjectsFromArray:devices ?: @[]];
	for (id dev in choices) {
		VNGenerateOpticalFlowRequest *r = [[VNGenerateOpticalFlowRequest alloc] initWithTargetedCVPixelBuffer:pb[0]
		                                                                                              options:@{}];
		r.revision = req.revision;
		r.computationAccuracy = req.computationAccuracy;
		r.keepNetworkOutput = req.keepNetworkOutput;
		if (dev != [NSNull null])
			[r setComputeDevice:dev forComputeStage:VNComputeStageMain];
		[seq performRequests:@[r] onCVPixelBuffer:pb[1] error:&err];   // warm-up
		ts_gpu_measured_ms();
		ts_gpu_measure(1);
		cost c0 = cost_now();
		int runs = 8;
		for (int i = 0; i < runs; i++)
			[seq performRequests:@[r] onCVPixelBuffer:pb[1] error:&err];
		cost c = cost_since(c0);
		ts_gpu_measure(0);
		usleep(2000);
		c.gpu = ts_gpu_measured_ms() / 1000 + gpu_rate * c.wall;
		NSString *name = dev == [NSNull null] ? @"automatic" : NSStringFromClass([dev class]);
		ts_log("vision bench: optical flow on %s, one sequence handler: %.1f ms wall, %.1f ms CPU (process, less "
		       "idle), %.2f ms GPU per run%s",
		       name.UTF8String, c.wall / runs * 1000, (c.proc - cpu_rate * c.wall) / runs * 1000,
		       (c.gpu - gpu_rate * c.wall) / runs * 1000, err ? " (error)" : "");
		err = nil;
	}
	// a new image handler and request every run, as the first version did
	ts_gpu_measured_ms();
	ts_gpu_measure(1);
	cost n0 = cost_now();
	for (int i = 0; i < 4; i++) {
		VNImageRequestHandler *h = [[VNImageRequestHandler alloc] initWithCVPixelBuffer:pb[1] options:@{}];
		VNGenerateOpticalFlowRequest *r = [[VNGenerateOpticalFlowRequest alloc] initWithTargetedCVPixelBuffer:pb[0]
		                                                                                              options:@{}];
		r.revision = req.revision;
		r.computationAccuracy = req.computationAccuracy;
		r.keepNetworkOutput = req.keepNetworkOutput;
		[h performRequests:@[r] error:&err];
	}
	cost n = cost_since(n0);
	ts_gpu_measure(0);
	usleep(2000);
	n.gpu = ts_gpu_measured_ms() / 1000 + gpu_rate * n.wall;
	ts_log("vision bench: optical flow, new handler and request each run: %.1f ms wall, %.1f ms CPU, %.2f ms GPU per run",
	       n.wall / 4 * 1000, (n.proc - cpu_rate * n.wall) / 4 * 1000, (n.gpu - gpu_rate * n.wall) / 4 * 1000);

	// fresh pictures: change a byte of both before each run, as two new game frames would,
	// so nothing Vision derived from either picture can be reused
	ts_gpu_measured_ms();
	ts_gpu_measure(1);
	cost f0 = cost_now();
	for (int i = 0; i < 4; i++) {
		for (int b = 0; b < 2; b++) {
			CVPixelBufferLockBaseAddress(pb[b], 0);
			((uint8_t *)CVPixelBufferGetBaseAddress(pb[b]))[i] ^= 1;
			CVPixelBufferUnlockBaseAddress(pb[b], 0);
		}
		VNGenerateOpticalFlowRequest *r = [[VNGenerateOpticalFlowRequest alloc] initWithTargetedCVPixelBuffer:pb[0]
		                                                                                              options:@{}];
		r.revision = req.revision;
		r.computationAccuracy = req.computationAccuracy;
		r.keepNetworkOutput = req.keepNetworkOutput;
		[seq performRequests:@[r] onCVPixelBuffer:pb[1] error:&err];
	}
	cost f = cost_since(f0);
	ts_gpu_measure(0);
	usleep(2000);
	f.gpu = ts_gpu_measured_ms() / 1000 + gpu_rate * f.wall;
	ts_log("vision bench: optical flow on two changed pictures each run: %.1f ms wall, %.1f ms CPU, %.2f ms GPU per run",
	       f.wall / 4 * 1000, (f.proc - cpu_rate * f.wall) / 4 * 1000, (f.gpu - gpu_rate * f.wall) / 4 * 1000);

	// text: a new handler each run, because a handler returns cached results for a repeat
	VNRecognizeTextRequest *tr = nil;
	ts_gpu_measured_ms();
	ts_gpu_measure(1);
	cost c0 = cost_now();
	for (int i = 0; i < 4; i++) {
		VNImageRequestHandler *th = [[VNImageRequestHandler alloc] initWithCVPixelBuffer:text_pb options:@{}];
		tr = [VNRecognizeTextRequest new];
		tr.recognitionLevel = VNRequestTextRecognitionLevelFast;
		tr.usesLanguageCorrection = NO;
		if (![th performRequests:@[tr] error:&err])
			ts_log("vision bench: text failed: %s", err.localizedDescription.UTF8String);
	}
	cost c = cost_since(c0);
	ts_gpu_measure(0);
	usleep(2000);
	c.gpu = ts_gpu_measured_ms() / 1000 + gpu_rate * c.wall;
	ts_log("vision bench: text found %lu lines", (unsigned long)tr.results.count);
	ts_log("vision bench: text (fast, 1280x720, automatic): %.1f ms wall, %.1f ms CPU, %.2f ms GPU per run",
	       c.wall / 4 * 1000, (c.proc - cpu_rate * c.wall) / 4 * 1000, (c.gpu - gpu_rate * c.wall) / 4 * 1000);
}

// Turns the evidence into the 8-bit mask the warp samples, and publishes it.
// HUD where evidence > 1.5, fully from 3. [Claude Opus 5.5, 2026-12-22]
static void publish_mask(void)
{
	for (int i = 0; i < TS_GW * TS_GH; i++) {
		double x = fmin(fmax((evidence[i] - 1.5) / 1.5, 0), 1);
		mask_bytes[i] = (uint8_t)(x * x * (3 - 2 * x) * 255);
	}
	int next = (atomic_load(&mask_index) + 1) & 1;
	[mask_tex[next] replaceRegion:MTLRegionMake2D(0, 0, TS_GW, TS_GH) mipmapLevel:0 withBytes:mask_bytes
	                  bytesPerRow:TS_GW];
	atomic_store(&mask_index, next);
}

// Agreement of the Vision mask with the exact mask from the pre-HUD copy: intersection
// over union, precision and recall, over cells. [Claude Opus 5.5, 2026-12-22]
static void compare_with_exact(void)
{
	os_unfair_lock_lock(&grid_lock);
	int valid = exact_valid;
	int both = 0, vis = 0, ex = 0;
	for (int i = 0; valid && i < TS_GW * TS_GH; i++) {
		int a = mask_bytes[i] >= 128, b = exact_grid[i] >= 0.1f;
		both += a && b;
		vis += a;
		ex += b;
	}
	os_unfair_lock_unlock(&grid_lock);
	if (!valid)
		return;
	int uni = vis + ex - both;
	st.iou = uni ? (double)both / uni : 1;
	st.precision = vis ? (double)both / vis : 1;
	st.recall = ex ? (double)both / ex : 1;
	st.compared++;
}

// One Vision update on the Vision queue. [Claude Opus 5.5, 2026-12-22]
static void run_vision(void)
{
	static int benched;
	ts_model m = ts_model_get();
	mouse_sample a = ts_mouse_at(va_t - m.latency), b = ts_mouse_at(vb_t - m.latency);
	double t = tan(m.hfov / 2), aspect = game_aspect;
	// A's camera -> B's camera
	simd_float3x3 rel = simd_mul(simd_transpose(ts_cam_rot(b.yaw, b.pitch)), ts_cam_rot(a.yaw, a.pitch));

	// one sequence handler for all updates: it keeps Vision's set-up between frames
	static VNSequenceRequestHandler *seq;
	if (seq == nil)
		seq = [VNSequenceRequestHandler new];
	VNGenerateOpticalFlowRequest *req = [[VNGenerateOpticalFlowRequest alloc] initWithTargetedCVPixelBuffer:pb[0]
	                                                                                                options:@{}];
	// Revision 2 (a neural network) fails in x86_64 processes under Rosetta ("failed to
	// analyze motion flow"), which is how Wine usually runs; revision 1 (classic flow) is
	// the fallback after the first failure. [Claude Opus 5.5, 2026-12-22]
	static int revision = 2;
	req.revision = revision == 2 ? VNGenerateOpticalFlowRequestRevision2 : VNGenerateOpticalFlowRequestRevision1;
	req.computationAccuracy = accuracy;
	if (device_name != nil) {
		NSString *want = [device_name isEqual:@"gpu"]   ? @"MLGPUComputeDevice"
		                 : [device_name isEqual:@"cpu"] ? @"MLCPUComputeDevice"
		                                                : @"MLNeuralEngineComputeDevice";
		for (id d in [req supportedComputeStageDevicesAndReturnError:nil][VNComputeStageMain])
			if ([NSStringFromClass([d class]) isEqual:want])
				[req setComputeDevice:d forComputeStage:VNComputeStageMain];
	}
	// The network's own output (smaller, half floats). Why: asking for 32-bit float flow at
	// 640x360 made Vision convert and upscale on the CPU, about 20 ms per update.
	// [Claude Opus 5.5, 2026-12-22]
	req.keepNetworkOutput = YES;
	if (!benched && getenv("ROSETTAISH_TURNSMOOTHING_VISION_BENCH")) {
		benched = 1;
		bench(seq, req);
	}

	NSError *err = nil;
	ts_gpu_measured_ms();
	ts_gpu_measure(1);
	cost c0 = cost_now();
	BOOL ok = [seq performRequests:@[req] onCVPixelBuffer:pb[1] error:&err];
	if ((!ok || req.results.count == 0) && revision == 2) {
		ts_log("optical flow revision 2 failed (%s); using revision 1 from now on",
		       err.localizedDescription.UTF8String);
		revision = 1;
		req = [[VNGenerateOpticalFlowRequest alloc] initWithTargetedCVPixelBuffer:pb[0] options:@{}];
		req.revision = VNGenerateOpticalFlowRequestRevision1;
		req.computationAccuracy = accuracy;
		req.outputPixelFormat = kCVPixelFormatType_TwoComponent32Float;
		err = nil;
		ok = [seq performRequests:@[req] onCVPixelBuffer:pb[1] error:&err];
	}
	cost fc = cost_since(c0);
	ts_gpu_measure(0);
	usleep(2000);   // completion handlers of Vision's last command buffers
	fc.gpu = ts_gpu_measured_ms() / 1000;
	VNPixelBufferObservation *obs = req.results.firstObject;
	if (!ok || obs == nil) {
		static int failures;
		if (failures++ < 3)
			ts_log("optical flow failed: %s", err.localizedDescription.UTF8String);
		goto done;
	}

	{
		CVPixelBufferRef flow = obs.pixelBuffer;
		CVPixelBufferLockBaseAddress(flow, kCVPixelBufferLock_ReadOnly);
		size_t fw = CVPixelBufferGetWidth(flow), fh = CVPixelBufferGetHeight(flow);
		size_t row = CVPixelBufferGetBytesPerRow(flow);
		const uint8_t *base = CVPixelBufferGetBaseAddress(flow);
		OSType format = CVPixelBufferGetPixelFormatType(flow);
		static int described;
		if (!described++)
			ts_log("optical flow output %zux%zu, format '%c%c%c%c'", fw, fh, (char)(format >> 24), (char)(format >> 16),
			       (char)(format >> 8), (char)format);
		int half = format == kCVPixelFormatType_TwoComponent16Half;
		// one flow vector, read as half or full floats
		simd_float2 (^vec)(size_t, size_t) = ^simd_float2(size_t x, size_t y) {
			if (half) {
				const uint16_t *f = (const uint16_t *)(base + y * row) + 2 * x;
				return (simd_float2){half_to_float(f[0]), half_to_float(f[1])};
			}
			const float *f = (const float *)(base + y * row) + 2 * x;
			return (simd_float2){f[0], f[1]};
		};

		// predicted and measured flow per cell, in 640x360 pixels
		static simd_float2 pred[TS_GW * TS_GH], meas[TS_GW * TS_GH];
		double pred_sum = 0, num = 0, den = 0;
		for (int j = 0; j < TS_GH; j++)
			for (int i = 0; i < TS_GW; i++) {
				double u = (i + 0.5) / TS_GW, v = (j + 0.5) / TS_GH;
				simd_float2 p = predicted_flow(rel, t, aspect, u, v);
				// bilinear between the four nearest vectors: the network's output is coarse
				// (112x80 for 640x360), and nearest sampling made blocky HUD edges
				double gx = fmin(fmax(u * fw - 0.5, 0), fw - 1.001), gy = fmin(fmax(v * fh - 0.5, 0), fh - 1.001);
				size_t x0 = (size_t)gx, y0 = (size_t)gy;
				float ax = (float)(gx - x0), ay = (float)(gy - y0);
				simd_float2 top = vec(x0, y0) * (1 - ax) + vec(x0 + 1, y0) * ax;
				simd_float2 bottom = vec(x0, y0 + 1) * (1 - ax) + vec(x0 + 1, y0 + 1) * ax;
				simd_float2 mv = top * (1 - ay) + bottom * ay;
				mv.x *= (float)VW / fw;   // network-output pixels -> 640x360 pixels
				mv.y *= (float)VH / fh;
				pred[j * TS_GW + i] = p;
				meas[j * TS_GW + i] = mv;
				pred_sum += simd_length(p);
				num += simd_dot(mv, p);
				den += simd_dot(mv, mv);
			}
		CVPixelBufferUnlockBaseAddress(flow, kCVPixelBufferLock_ReadOnly);
		double mean_pred = pred_sum / (TS_GW * TS_GH);

		// calibrate units and sign on the first turning updates, then keep them
		if (m.active && mean_pred > 3 && cal_n < 8 && den > 0) {
			cal_num += num;
			cal_den += den;
			cal_n++;
			flow_scale = cal_num / cal_den;
			if (cal_n == 8)
				ts_log("vision flow calibrated: scale %.3f (sign %s)", flow_scale, flow_scale < 0 ? "reversed" : "as is");
		}

		// Cells that stayed put while the turn says they should move. Over half of the picture
		// means the picture did not follow the mouse (a menu, a pause): no learning then,
		// or the whole screen becomes "HUD". [Claude Opus 5.5, 2026-12-22]
		int still = 0, moving = 0;
		for (int k = 0; flow_scale != 0 && k < TS_GW * TS_GH; k++)
			if (simd_length(pred[k]) >= 1.0) {
				moving++;
				still += simd_length(meas[k] * (float)flow_scale) < fmin(1.5, 0.25 * simd_length(pred[k]));
			}
		int ignored = ts_holding() || (moving > 0 && still * 2 > moving);
		if (ignored)
			st.ignored++;

		if (m.active && mean_pred > 2 && flow_scale != 0 && !ignored) {
			// a turn: classify every cell
			for (int k = 0; k < TS_GW * TS_GH; k++) {
				simd_float2 p = pred[k], mv = meas[k] * (float)flow_scale;
				double lp = simd_length(p), lm = simd_length(mv), err_px = simd_length(mv - p);
				double e = evidence[k] * 0.97;
				if (lp < 1.0)
					;                                   // this cell barely moves anyway
				else if (lm < fmin(1.5, 0.25 * lp))
					e += 1.0;                           // stayed put: HUD
				else if (err_px < fmax(1.5, 0.3 * lp))
					e -= 1.0;                           // moved like the world
				else
					e += 0.4;                           // moved otherwise: HUD moving on its own, or not
				evidence[k] = (float)fmin(fmax(e, -6), 6);
			}
		} else if (text_due && mean_pred < 0.3) {
			// a still camera: look for HUD text
			VNImageRequestHandler *th = [[VNImageRequestHandler alloc] initWithCVPixelBuffer:text_pb options:@{}];
			VNRecognizeTextRequest *tr = [VNRecognizeTextRequest new];
			tr.recognitionLevel = VNRequestTextRecognitionLevelFast;
			tr.usesLanguageCorrection = NO;
			ts_gpu_measured_ms();
			ts_gpu_measure(1);
			cost t0 = cost_now();
			if (![th performRequests:@[tr] error:&err])
				ts_log("text recognition failed: %s", err.localizedDescription.UTF8String);
			cost tc = cost_since(t0);
			ts_gpu_measure(0);
			usleep(2000);
			tc.gpu = ts_gpu_measured_ms() / 1000;
			last_text = ts_now();
			st.texts++;
			st.text_ms += tc.wall * 1000;
			st.text_proc_ms += tc.proc * 1000;
			st.text_gpu_ms += tc.gpu * 1000;
			for (VNRecognizedTextObservation *o in tr.results) {
				CGRect bb = o.boundingBox;
				int x0 = (int)(bb.origin.x * TS_GW), x1 = (int)ceil((bb.origin.x + bb.size.width) * TS_GW);
				int y0 = (int)((1 - bb.origin.y - bb.size.height) * TS_GH), y1 = (int)ceil((1 - bb.origin.y) * TS_GH);
				for (int y = MAX(y0, 0); y < MIN(y1, TS_GH); y++)
					for (int x = MAX(x0, 0); x < MIN(x1, TS_GW); x++)
						evidence[y * TS_GW + x] = (float)fmin(evidence[y * TS_GW + x] + 1.5, 6);
			}
		}
		publish_mask();
		compare_with_exact();
	}

	st.updates++;
	st.flow_ms += fc.wall * 1000;
	st.flow_cpu_ms += fc.thread * 1000;
	st.flow_proc_ms += fc.proc * 1000;
	st.flow_gpu_ms += fc.gpu * 1000;
	if (st.updates % 20 == 0)
		ts_log("vision: %d updates, flow %.1f ms wall, %.1f ms CPU here, %.1f ms CPU process, %.2f ms GPU process "
		       "(averages); %d text runs %.1f ms; mask vs exact: IoU %.2f precision %.2f recall %.2f",
		       st.updates, st.flow_ms / st.updates, st.flow_cpu_ms / st.updates, st.flow_proc_ms / st.updates,
		       st.flow_gpu_ms / st.updates, st.texts, st.texts ? st.text_ms / st.texts : 0, st.iou, st.precision,
		       st.recall);
done:
	last_run = ts_now();
	vstate = 0;
}

#pragma mark - For the warp and the API

// The current Vision mask texture, nil until the first update. [Claude Opus 5.5, 2026-12-22]
id<MTLTexture> ts_vision_mask(void)
{
	int i = atomic_load(&mask_index);
	return i < 0 ? nil : mask_tex[i];
}

// Copies a mask grid (TS_GW x TS_GH bytes): "vision" or "exact" (a cell counts as HUD when
// 10% of it differs from the pre-HUD copy). 0 if there is none yet.
// [Claude Opus 5.5, 2026-12-22]
int ts_vision_grid(const char *which, uint8_t *out)
{
	if (!strcmp(which, "vision")) {
		if (atomic_load(&mask_index) < 0)
			return 0;
		memcpy(out, mask_bytes, sizeof mask_bytes);
		return 1;
	}
	os_unfair_lock_lock(&grid_lock);
	int ok = exact_valid;
	for (int i = 0; ok && i < TS_GW * TS_GH; i++)
		out[i] = exact_grid[i] >= 0.1f ? 255 : 0;
	os_unfair_lock_unlock(&grid_lock);
	return ok;
}

// Averages for turn_smoothing_get. [Claude Opus 5.5, 2026-12-22]
double ts_vision_stat(const char *key)
{
	int n = st.updates ? st.updates : 1, tn = st.texts ? st.texts : 1;
	if (!strcmp(key, "vision_updates"))
		return st.updates;
	if (!strcmp(key, "vision_ignored"))
		return st.ignored;
	if (!strcmp(key, "vision_ms"))
		return st.flow_ms / n;
	if (!strcmp(key, "vision_cpu_ms"))
		return st.flow_cpu_ms / n;
	if (!strcmp(key, "vision_proc_cpu_ms"))
		return st.flow_proc_ms / n;
	if (!strcmp(key, "vision_gpu_ms"))
		return st.flow_gpu_ms / n;
	if (!strcmp(key, "text_runs"))
		return st.texts;
	if (!strcmp(key, "text_ms"))
		return st.text_ms / tn;
	if (!strcmp(key, "text_proc_cpu_ms"))
		return st.text_proc_ms / tn;
	if (!strcmp(key, "text_gpu_ms"))
		return st.text_gpu_ms / tn;
	if (!strcmp(key, "mask_iou"))
		return st.compared ? st.iou : NAN;
	if (!strcmp(key, "mask_precision"))
		return st.compared ? st.precision : NAN;
	if (!strcmp(key, "mask_recall"))
		return st.compared ? st.recall : NAN;
	return NAN;
}
