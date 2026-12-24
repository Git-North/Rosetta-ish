// Checks of the per-game switch and the anti-cheat folder check, without a window, so they
// also run with the display asleep. Stand-in game folders are made in a temporary folder.
// Two layers: the rules themselves (game_policy.c, compiled into this app), and the real
// library loaded into a copy of this app, which draws a few frames and then looks for
// anything the library left behind. [Claude Opus 5.6, 2026-12-23]

#import <AppKit/AppKit.h>
#import <Metal/Metal.h>
#import <QuartzCore/QuartzCore.h>

#import <crt_externs.h>
#import <dlfcn.h>
#import <locale.h>
#import <mach-o/getsect.h>
#import <objc/runtime.h>
#import <spawn.h>
#import <stdatomic.h>
#import <sys/stat.h>
#import <sys/wait.h>

#import "../game_policy.h"
#import "policy_check.h"

static int checks, failures;
static int frames_check(void);
static NSString *temp;

// One check; a failure is printed with what was expected. [Claude Opus 5.6, 2026-12-23]
static void check(int ok, NSString *what)
{
	checks++;
	failures += !ok;
	printf("%s %s\n", ok ? "ok  " : "FAIL", what.UTF8String);
}

#pragma mark - Stand-in game folders

// Makes a game folder from relative paths: "a/b/" is a folder, "a/b" an empty file,
// "a -> b" a link. Returns its path. [Claude Opus 5.6, 2026-12-23]
static NSString *game(NSString *name, NSArray<NSString *> *paths)
{
	NSFileManager *fm = NSFileManager.defaultManager;
	NSString *root = [temp stringByAppendingPathComponent:name];
	[fm createDirectoryAtPath:root withIntermediateDirectories:YES attributes:nil error:nil];
	for (NSString *path in paths) {
		NSArray<NSString *> *link = [path componentsSeparatedByString:@" -> "];
		NSString *full = [root stringByAppendingPathComponent:link[0]];
		BOOL folder = [path hasSuffix:@"/"];
		[fm createDirectoryAtPath:folder ? full : full.stringByDeletingLastPathComponent
		    withIntermediateDirectories:YES attributes:nil error:nil];
		if (link.count == 2)
			[fm createSymbolicLinkAtPath:full withDestinationPath:link[1] error:nil];
		else if (!folder)
			[fm createFileAtPath:full contents:NSData.data attributes:nil];
	}
	return root;
}

static const char *const state_names[] = {"clean", "Easy Anti-Cheat", "BattlEye", "unknown"};

// Runs the folder check and compares the answer; hint must appear in its explanation.
// [Claude Opus 5.6, 2026-12-23]
static void expect_scan(NSString *what, NSString *folder, ts_scan_limits limits, ts_scan_state want, const char *hint)
{
	ts_scan_result r = ts_scan_game_folder(folder.UTF8String, limits);
	check(r.state == want && strstr(r.detail, hint) != NULL,
	      [NSString stringWithFormat:@"folder: %@ = %s (%s)", what, state_names[r.state], r.detail]);
}

// The folder check. If one of the "unknown" cases fails, the warp could run in a game whose
// folder was never fully seen. [Claude Opus 5.6, 2026-12-23]
static void check_folders(void)
{
	ts_scan_limits usual = ts_scan_default_limits;
	expect_scan(@"clean game", game(@"clean", @[@"Game.exe", @"Data/level1.pak", @"Data/Movies/intro.mp4"]), usual,
	            TS_SCAN_CLEAN, "");
	expect_scan(@"names that only look similar", game(@"similar", @[
		            @"img/!battle_ye_inn.png", @"maybe.exe", @"BEServices.txt", @"obeclient.dll", @"easy/anti/cheat.txt"
	            ]), usual, TS_SCAN_CLEAN, "");

	expect_scan(@"EasyAntiCheat folder", game(@"eac1", @[@"Game.exe", @"EasyAntiCheat/"]), usual,
	            TS_SCAN_EASYANTICHEAT, "EasyAntiCheat");
	expect_scan(@"EOS setup, some folders down", game(@"eac2", @[@"Game/Binaries/Win64/EasyAntiCheat_EOS_Setup.exe"]),
	            usual, TS_SCAN_EASYANTICHEAT, "Game/Binaries/Win64/");
	expect_scan(@"protected launcher", game(@"eac3", @[@"Game/start_protected_game.exe"]), usual,
	            TS_SCAN_EASYANTICHEAT, "start_protected_game.exe");
	expect_scan(@"BattlEye folder", game(@"be1", @[@"Game/Binaries/Win64/BattlEye/"]), usual, TS_SCAN_BATTLEYE,
	            "BattlEye");
	expect_scan(@"BattlEye service", game(@"be2", @[@"BEService_x64.exe"]), usual, TS_SCAN_BATTLEYE, "BEService");
	expect_scan(@"BattlEye client", game(@"be3", @[@"BEClient_x64.dll"]), usual, TS_SCAN_BATTLEYE, "BEClient");
	expect_scan(@"BattlEye launcher", game(@"be4", @[@"Game_BE.exe"]), usual, TS_SCAN_BATTLEYE, "Game_BE.exe");

	// Both names hold an I, which Turkish upper and lower case treat differently.
	for (NSString *locale in @[@"C", @"tr_TR.UTF-8"]) {
		char *set = setlocale(LC_ALL, locale.UTF8String);
		check(set != NULL, [@"locale is available: " stringByAppendingString:locale]);
		expect_scan([@"odd case, locale " stringByAppendingString:locale], game(@"case1", @[@"eAsYaNtIcHeAt/"]), usual,
		            TS_SCAN_EASYANTICHEAT, "eAsYaNtIcHeAt");
		expect_scan([@"capitals, locale " stringByAppendingString:locale], game(@"case2", @[@"BIN/BATTLEYE/"]), usual,
		            TS_SCAN_BATTLEYE, "BIN/BATTLEYE");
		expect_scan([@"small service name, locale " stringByAppendingString:locale], game(@"case3", @[@"beservice.EXE"]),
		            usual, TS_SCAN_BATTLEYE, "beservice.EXE");
	}
	setlocale(LC_ALL, "C");

	NSString *locked = game(@"locked", @[@"Game.exe", @"Secret/x"]);
	chmod([locked stringByAppendingPathComponent:@"Secret"].fileSystemRepresentation, 0);
	expect_scan(@"unreadable folder inside", locked, usual, TS_SCAN_UNKNOWN, "Secret");
	game(@"locked", @[@"Zz/BEClient.dll"]);
	expect_scan(@"unreadable folder, BattlEye elsewhere", locked, usual, TS_SCAN_BATTLEYE, "BEClient.dll");
	NSString *shut = game(@"shut", @[@"Game.exe"]);
	chmod(shut.fileSystemRepresentation, 0);
	expect_scan(@"unreadable game folder", shut, usual, TS_SCAN_UNKNOWN, "can't be read");
	expect_scan(@"missing game folder", [temp stringByAppendingPathComponent:@"none"], usual, TS_SCAN_UNKNOWN,
	            "can't be read");
	expect_scan(@"a file instead of a folder", [game(@"file", @[@"x"]) stringByAppendingPathComponent:@"x"], usual,
	            TS_SCAN_UNKNOWN, "can't be read");
	expect_scan(@"no game folder given", nil, usual, TS_SCAN_UNKNOWN, "not known");

	expect_scan(@"link loop", game(@"loop", @[@"a/b/c", @"a/b/up -> ../..", @"self -> self", @"gone -> nowhere"]),
	            usual, TS_SCAN_CLEAN, "");
	expect_scan(@"link out of the folder", game(@"out", @[@"Data -> ../eac1"]), usual, TS_SCAN_UNKNOWN, "Data");
	expect_scan(@"link to a folder with a similar path", game(@"cle", @[@"Data -> ../clean"]), usual, TS_SCAN_UNKNOWN,
	            "Data");
	expect_scan(@"link named BattlEye", game(@"linkname", @[@"BattlEye -> nowhere"]), usual, TS_SCAN_BATTLEYE,
	            "BattlEye");
	expect_scan(@"game folder is itself a link", [game(@"links", @[@"g -> ../clean"]) stringByAppendingPathComponent:@"g"],
	            usual, TS_SCAN_CLEAN, "");

	NSMutableArray *many = [NSMutableArray new];
	for (int i = 0; i < 60; i++)
		[many addObject:[NSString stringWithFormat:@"f%d", i]];
	NSString *big = game(@"many", many);
	expect_scan(@"60 files, limit 60", big, (ts_scan_limits){60, 8, 10, 0}, TS_SCAN_CLEAN, "");
	expect_scan(@"60 files, limit 59", big, (ts_scan_limits){59, 8, 10, 0}, TS_SCAN_UNKNOWN, "too many files");
	NSString *deep = game(@"deep", @[@"1/2/3/4/x"]);
	expect_scan(@"4 folders deep, limit 4", deep, (ts_scan_limits){1000, 4, 10, 0}, TS_SCAN_CLEAN, "");
	expect_scan(@"4 folders deep, limit 3", deep, (ts_scan_limits){1000, 3, 10, 0}, TS_SCAN_UNKNOWN, "too deep");
	expect_scan(@"out of time", big, (ts_scan_limits){1000, 8, -1, 0}, TS_SCAN_UNKNOWN, "too long");
}

#pragma mark - The running program

// A stand-in Wine prefix: C: is drive_c, S: is the temporary folder with the game folders.
// [Claude Opus 5.6, 2026-12-23]
static NSString *stand_in_prefix(void)
{
	return game(@"pfx", @[@"dosdevices/c: -> ../drive_c", @"dosdevices/s: -> ../..", @"drive_c/windows/system32/steam.exe"]);
}

// One command line and the program folder expected from it, below the temporary folder; nil
// when the program must not be found. [Claude Opus 5.6, 2026-12-23]
static void expect_program(NSString *what, NSArray<NSString *> *args, NSString *cwd, NSString *prefix, NSString *want)
{
	const char *argv[args.count];
	for (NSUInteger i = 0; i < args.count; i++)
		argv[i] = args[i].UTF8String;
	ts_process p = {(int)args.count, argv, cwd.UTF8String, prefix.UTF8String, argv[0]};
	char folder[PATH_MAX] = "", drive[PATH_MAX] = "", real[PATH_MAX] = "";
	int found = ts_program_folder(&p, folder, drive);
	int ok = found == (want != nil);
	if (want)
		ok = ok && realpath([temp stringByAppendingPathComponent:want].fileSystemRepresentation, real) && !strcmp(folder, real);
	check(ok, [NSString stringWithFormat:@"program: %@ = %@", what, found ? @(folder).lastPathComponent : @"not found"]);
}

// Both folders together, for a program given as a Windows path. [Claude Opus 5.6, 2026-12-23]
static void expect_game(NSString *what, NSString *folder, NSString *program, ts_scan_state want, const char *hint)
{
	const char *argv[] = {"/engine/bin/wine", program.UTF8String};
	ts_process p = {2, argv, "/", stand_in_prefix().UTF8String, argv[0]};
	ts_scan_result r = ts_scan_game([temp stringByAppendingPathComponent:folder].UTF8String, &p, ts_scan_default_limits);
	check(r.state == want && strstr(r.detail, hint) != NULL,
	      [NSString stringWithFormat:@"both folders: %@ = %s (%s)", what, state_names[r.state], r.detail]);
}

// If one of these fails, a game started through another launcher could count as clean
// although its own folder was never looked at. [Claude Opus 5.6, 2026-12-23]
static void check_programs(void)
{
	NSString *pfx = stand_in_prefix(), *wine = @"/engine/bin/wine", *cwd = [temp stringByAppendingPathComponent:@"other"];
	game(@"other", @[@"Shooter/Binaries/Win64/Shooter.exe", @"Shooter/EasyAntiCheat/", @"Plain/Binaries/Win64/Plain.exe",
	                 @"Neighbour/BattlEye/", @"Two Words/Game One.exe", @"Beside/Game.exe", @"Beside/BEClient_x64.dll"]);
	NSString *win64 = @"other/Shooter/Binaries/Win64";
	expect_program(@"Windows path", @[wine, @"S:\\other\\Shooter\\Binaries\\Win64\\Shooter.exe", @"-dx12"], @"/", pfx, win64);
	expect_program(@"small drive letter, forward slashes", @[wine, @"s:/other/Shooter/Binaries/Win64/Shooter.exe"], @"/", pfx,
	               win64);
	expect_program(@"without .exe", @[wine, @"S:\\other\\Shooter\\Binaries\\Win64\\Shooter"], @"/", pfx, win64);
	expect_program(@"long path form", @[wine, @"\\\\?\\S:\\other\\Shooter\\Binaries\\Win64\\Shooter.exe"], @"/", pfx, win64);
	expect_program(@"with a preloader", @[@"/engine/bin/wine-preloader", wine, @"S:\\other\\Beside\\Game.exe"], @"/", pfx,
	               @"other/Beside");
	expect_program(@"unquoted spaces", @[wine, @"S:\\other\\Two", @"Words\\Game", @"One.exe", @"-x"], @"/", pfx,
	               @"other/Two Words");
	expect_program(@"name in the current folder", @[wine, @"Beside\\Game.exe"], cwd, pfx, @"other/Beside");
	expect_program(@"name that is not in the current folder", @[wine, @"Game.exe"], cwd, pfx, nil);
	expect_program(@"missing file", @[wine, @"S:\\other\\None.exe"], @"/", pfx, nil);
	expect_program(@"unknown drive", @[wine, @"Q:\\Game.exe"], @"/", pfx, nil);
	expect_program(@"no prefix known", @[wine, @"S:\\other\\Beside\\Game.exe"], @"/", nil, nil);
	expect_program(@"network path", @[wine, @"\\\\server\\share\\Game.exe"], cwd, pfx, nil);
	expect_program(@"no program at all", @[wine], cwd, pfx, nil);
	expect_program(@"only loader paths", @[@"/bin/ls", @"/bin/ls", @"/bin/ls"], cwd, pfx, nil);
	expect_program(@"not Wine", @[[temp stringByAppendingPathComponent:@"clean/Game.exe"]], @"/", nil, @"clean");

	expect_game(@"program in the game folder", @"clean", @"S:\\clean\\Game.exe", TS_SCAN_CLEAN, "");
	expect_game(@"other launcher, clean", @"clean", @"S:\\other\\Plain\\Binaries\\Win64\\Plain.exe", TS_SCAN_CLEAN, "");
	expect_game(@"other launcher, anti-cheat two folders up", @"clean",
	            @"S:\\other\\Shooter\\Binaries\\Win64\\Shooter.exe", TS_SCAN_EASYANTICHEAT, "above the running program");
	expect_game(@"other launcher, anti-cheat beside the program", @"clean", @"S:\\other\\Beside\\Game.exe",
	            TS_SCAN_BATTLEYE, "the running program's folder");
	expect_game(@"anti-cheat in Steam's folder only", @"eac1", @"S:\\clean\\Game.exe", TS_SCAN_EASYANTICHEAT, "EasyAntiCheat");
	expect_game(@"program not found", @"clean", @"S:\\none.exe", TS_SCAN_UNKNOWN, "the running program");
	expect_game(@"Steam's folder missing", @"none", @"S:\\clean\\Game.exe", TS_SCAN_UNKNOWN, "can't be read");
	NSString *blind = game(@"blind", @[@"Game.exe"]);
	chmod(blind.fileSystemRepresentation, 0100);
	expect_game(@"program's folder can't be listed", @"clean", @"S:\\blind\\Game.exe", TS_SCAN_UNKNOWN, "can't be read");
	chmod(blind.fileSystemRepresentation, 0700);
	// drive_c/tools/T.exe with BattlEye beside drive_c: above the drive nothing is read
	game(@"pfx", @[@"drive_c/tools/T.exe", @"BattlEye/"]);
	expect_game(@"nothing above the drive is read", @"clean", @"C:\\tools\\T.exe", TS_SCAN_CLEAN, "");
}

#pragma mark - Settings and the answer

static NSDictionary<NSString *, NSString *> *fake_env;

static const char *fake_get(const char *name)
{
	return fake_env[@(name)].UTF8String;
}

// One set of environment variables and the answer expected for each folder state (clean,
// Easy Anti-Cheat, BattlEye, unknown). [Claude Opus 5.6, 2026-12-23]
static void expect_answers(NSString *what, NSDictionary *env, NSArray<NSString *> *codes)
{
	fake_env = env;
	ts_policy_settings s = ts_policy_settings_from(fake_get);
	for (int state = 0; state < 4; state++) {
		ts_scan_result scan = {.state = (ts_scan_state)state, .detail = "stand-in"};
		ts_policy_reason reason = ts_policy_decide(&s, &scan);
		char text[768];
		ts_policy_describe(&s, &scan, text, sizeof text);
		NSString *code = codes[codes.count == 1 ? 0 : (NSUInteger)state];
		int on = [code hasPrefix:@"on"];
		int ok = !strcmp(ts_policy_code(reason), code.UTF8String) && ts_policy_allows(reason) == on;
		// The single-player note belongs to the override, and only to it.
		ok = ok && (strstr(text, "ingle-player") != NULL) == [code isEqual:@"on-override"];
		check(ok, [NSString stringWithFormat:@"answer: %@, folder %s = %s", what, state_names[state],
		                                     ts_policy_code(reason)]);
	}
	// Before the folder check has answered, nothing may be on.
	check(!ts_policy_allows(ts_policy_decide(&s, NULL)),
	      [NSString stringWithFormat:@"answer: %@, folder not checked yet = off", what]);
}

// The rules. If one of these fails, a game could get the warp without being asked for, or
// with anti-cheat files present. [Claude Opus 5.6, 2026-12-23]
static void check_answers(void)
{
	NSString *id = @"STEAM_COMPAT_APP_ID", *on = @"ROSETTAISH_TURNSMOOTHING", *games = @"ROSETTAISH_TURNSMOOTHING_GAMES",
	         *override = @"ROSETTAISH_TURNSMOOTHING_ANTICHEAT_OVERRIDE";
	NSArray *off = @[@"off-default"], *off_game = @[@"off-game"],
	        *wanted = @[@"on", @"off-anticheat", @"off-anticheat", @"off-unknown"],
	        *forced = @[@"on", @"on-override", @"on-override", @"on-override"];
	expect_answers(@"nothing set", @{}, off);
	expect_answers(@"only an app id", @{id: @"730"}, off);
	expect_answers(@"default on", @{id: @"730", on: @"1"}, wanted);
	expect_answers(@"default 0", @{id: @"730", on: @"0"}, off);
	expect_answers(@"default \"yes\" is not 1", @{id: @"730", on: @"yes"}, off);
	expect_answers(@"game on", @{id: @"730", games: @"10=0,730=1"}, wanted);
	expect_answers(@"another game on", @{id: @"730", games: @"7300=1,73=1,1730=1"}, off);
	expect_answers(@"game off beats default on", @{id: @"730", on: @"1", games: @"730=0"}, off_game);
	expect_answers(@"spaces in the list", @{id: @"730", games: @" 10=1 , 730=1 "}, wanted);
	expect_answers(@"last entry wins", @{id: @"730", games: @"730=1,730=0"}, off_game);
	expect_answers(@"unreadable value is off", @{id: @"730", on: @"1", games: @"730=on"}, off_game);
	expect_answers(@"broken entries are skipped", @{id: @"730", games: @",,=1,730,730x=1,x730=1,=,"}, off);
	expect_answers(@"override alone turns nothing on", @{id: @"730", override: @"730"}, off);
	expect_answers(@"override does not lift the game's off", @{id: @"730", games: @"730=0", override: @"730"}, off_game);
	expect_answers(@"game on with override", @{id: @"730", games: @"730=1", override: @"10,730"}, forced);
	expect_answers(@"override for another game", @{id: @"730", games: @"730=1", override: @"73,7300"}, wanted);
	expect_answers(@"override of 1 is app id 1, not \"all\"", @{id: @"730", games: @"730=1", override: @"1"}, wanted);
	expect_answers(@"unknown app id, default on", @{on: @"1", override: @"0"}, wanted);
	expect_answers(@"app id 0 can't be listed", @{id: @"0", games: @"0=1"}, off);
	expect_answers(@"app id from SteamAppId", @{id: @"0", @"SteamAppId": @"730", games: @"730=1"}, wanted);
	expect_answers(@"app id from the prefix folder", @{@"STEAM_COMPAT_DATA_PATH": @"/x/compatdata/730", games: @"730=1"},
	               wanted);
}

#pragma mark - The real library in a second process

// True for an address in the code of turn-smoothing.dylib. Why the range and not dladdr() per
// address: that took 15 s for all methods in a process. [Claude Opus 5.6, 2026-12-23]
static int in_our_library(uintptr_t address)
{
	static uintptr_t code;
	static unsigned long size;
	Dl_info info;
	void *symbol = code ? NULL : dlsym(RTLD_DEFAULT, "turn_smoothing_policy");
	if (symbol && dladdr(symbol, &info))
		code = (uintptr_t)getsegmentdata(info.dli_fbase, "__TEXT", &size);
	return code && address >= code && address < code + size;
}

// Counts the warp's +[NSEvent addLocalMonitorForEventsMatchingMask:handler:] calls, because
// AppKit has no list of monitors to look at. Told apart by where the handler's code is
// (third field of a block): Apple's Metal HUD adds a monitor too. [Claude Opus 5.6, 2026-12-23]
static atomic_int mouse_monitors;
void count_mouse_monitors(void)
{
	SEL sel = @selector(addLocalMonitorForEventsMatchingMask:handler:);
	Method m = class_getClassMethod(NSEvent.class, sel);
	id (*next)(id, SEL, NSEventMask, id) = (void *)method_getImplementation(m);
	method_setImplementation(m, imp_implementationWithBlock(^id(id self, NSEventMask mask, id handler) {
		if (handler && in_our_library(((uintptr_t *)(__bridge void *)handler)[2]))
			atomic_fetch_add(&mouse_monitors, 1);
		return next(self, sel, mask, handler);
	}));
}

// Methods of other libraries' classes that now lead into turn-smoothing.dylib, over every class
// in the process. Why all of them and not a list: a hook nobody thought of would count too.
// [Claude Opus 5.6, 2026-12-23]
static int count_hooks(void)
{
	int hooks = 0;
	unsigned n = 0;
	Class *classes = objc_copyClassList(&n);
	for (unsigned i = 0; i < n * 2; i++) {
		Class cls = i < n ? classes[i] : object_getClass(classes[i - n]);
		const char *image = class_getImageName(classes[i % n]);
		if (image && strstr(image, "turn-smoothing.dylib"))
			continue;
		unsigned count = 0;
		Method *methods = class_copyMethodList(cls, &count);
		for (unsigned k = 0; k < count; k++)
			hooks += in_our_library((uintptr_t)method_getImplementation(methods[k]));
		free(methods);
	}
	free(classes);
	return hooks;
}

static int count_warp_layers(CALayer *layer)
{
	int n = [layer.name isEqual:@"turn_smoothing"];
	for (CALayer *sub in layer.sublayers)
		n += count_warp_layers(sub);
	return n;
}

static CALayer *checked_layer;

// Prints what the library has left in this process and returns whether there is anything.
// [Claude Opus 5.6, 2026-12-23]
static int warp_traces(void)
{
	int hooks = count_hooks(), layers = count_warp_layers(checked_layer), monitors = atomic_load(&mouse_monitors);
	for (NSWindow *window in NSApp.windows)
		layers += count_warp_layers(window.contentView.layer);
	printf("RESULT traces of turn smoothing: %d hooked methods, %d warp layers, %d mouse monitors\n", hooks, layers, monitors);
	return (hooks > 0) | (layers > 0) << 1 | (monitors > 0) << 2;
}

// Without the library there is nothing to look for. [Claude Opus 5.6, 2026-12-23]
int report_warp_traces(void)
{
	return dlsym(RTLD_DEFAULT, "turn_smoothing_policy") ? warp_traces() : 0;
}

typedef struct {
	int (*policy)(char *, size_t);
	double (*get)(const char *);
	void (*set)(const char *, double);
} library;

// The library's functions, looked up so that this app never links what it tests.
// [Claude Opus 5.6, 2026-12-23]
static int find_library(library *l)
{
	l->policy = (int (*)(char *, size_t))dlsym(RTLD_DEFAULT, "turn_smoothing_policy");
	l->get = (double (*)(const char *))dlsym(RTLD_DEFAULT, "turn_smoothing_get");
	l->set = (void (*)(const char *, double))dlsym(RTLD_DEFAULT, "turn_smoothing_set");
	if (l->policy && l->get && l->set)
		return 1;
	printf("RESULT the turn smoothing library is not loaded\n");
	return 0;
}

static CAMetalLayer *bare_layer(id<MTLDevice> device)
{
	CAMetalLayer *layer = [CAMetalLayer layer];
	layer.device = device;
	layer.frame = CGRectMake(0, 0, 640, 360);
	layer.drawableSize = CGSizeMake(640, 360);
	return layer;
}

// One stand-in game frame: a scene pass, and with hud a second pass that loads the picture,
// which is what the library takes for a HUD. [Claude Opus 5.6, 2026-12-23]
static int draw_frame(CAMetalLayer *layer, id<MTLCommandQueue> queue, int hud)
{
	@autoreleasepool {
		id<CAMetalDrawable> drawable = [layer nextDrawable];
		if (!drawable)
			return 0;
		id<MTLCommandBuffer> cb = [queue commandBuffer];
		for (int i = 0; i <= hud; i++) {
			MTLRenderPassDescriptor *pass = [MTLRenderPassDescriptor renderPassDescriptor];
			pass.colorAttachments[0].texture = drawable.texture;
			pass.colorAttachments[0].loadAction = i ? MTLLoadActionLoad : MTLLoadActionClear;
			pass.colorAttachments[0].storeAction = MTLStoreActionStore;
			[[cb renderCommandEncoderWithDescriptor:pass] endEncoding];
		}
		[cb presentDrawable:drawable];
		[cb commit];
		return 1;
	}
}

static void run_main_loop(double seconds)
{
	@autoreleasepool {
		[NSRunLoop.mainRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:seconds]];
	}
}

static CALayer *warp_layer_of(CALayer *layer)
{
	for (CALayer *sub in layer.sublayers)
		if ([sub.name isEqual:@"turn_smoothing"])
			return sub;
	return nil;
}

// Drives the running library through what a game can do to it, without a window. Refreshes
// are asked for by hand, so it also works with the display asleep.
// 1. Processing slower than the game: at most one frame may wait, the rest are skipped.
// 2. The size changes while refreshes read the HUD mask: a crash here is the texture being
//    freed under the reader.
// 3. The game stops presenting: our layer must hide, and come back with the next frames.
// 4. Layers are thrown away and made again, also at the same address: each must get ours.
// [Claude Opus 5.6, 2026-12-23]
static int frames_check(void)
{
	library lib;
	if (!find_library(&lib))
		return 1;
	id<MTLDevice> device = MTLCreateSystemDefaultDevice();
	id<MTLCommandQueue> queue = [device newCommandQueue];
	__block CAMetalLayer *layer = bare_layer(device);
	double start = CACurrentMediaTime();
	while ((lib.get("boundary") != 1 || !warp_layer_of(layer)) && CACurrentMediaTime() - start < 15) {
		draw_frame(layer, queue, 1);
		run_main_loop(0.01);
	}
	check(lib.get("boundary") == 1 && warp_layer_of(layer), @"frames: the library is attached and copies the picture before the HUD");

	lib.set("test_slow_ms", 60);
	double skipped = lib.get("skipped");
	start = CACurrentMediaTime();
	int frames = 0;
	for (; CACurrentMediaTime() - start < 1.5; frames++) {
		draw_frame(layer, queue, 1);
		run_main_loop(0.001);
	}
	lib.set("test_slow_ms", 0);
	skipped = lib.get("skipped") - skipped;
	check(lib.get("waiting_max") == 1 && skipped > frames / 2,
	      [NSString stringWithFormat:@"frames: slow processing, %d drawn, %.0f skipped, at most %.0f waiting", frames, skipped,
	                                 lib.get("waiting_max")]);

	__block atomic_int drawing = 1;
	CAMetalLayer *resized = layer;
	dispatch_semaphore_t done = dispatch_semaphore_create(0);
	[NSThread detachNewThreadWithBlock:^{
		for (int i = 0; i < 600; i++) {
			if (i % 8 == 0)
				resized.drawableSize = i % 16 ? CGSizeMake(640, 360) : CGSizeMake(800, 450);
			draw_frame(resized, queue, 1);
			usleep(1000);
		}
		atomic_store(&drawing, 0);
		dispatch_semaphore_signal(done);
	}];
	int ticks = 0;
	for (start = CACurrentMediaTime(); atomic_load(&drawing) && CACurrentMediaTime() - start < 20; ticks++) {
		lib.set("test_tick", 1);
		run_main_loop(0.0005);
	}
	check(dispatch_semaphore_wait(done, dispatch_time(DISPATCH_TIME_NOW, 5 * NSEC_PER_SEC)) == 0,
	      [NSString stringWithFormat:@"frames: 75 size changes during %d refreshes", ticks]);

	for (int round = 0; round < 2; round++) {
		for (int i = 0; i < 6; i++) {
			draw_frame(layer, queue, 1);
			run_main_loop(0.03);
			lib.set("test_tick", 1);
		}
		check(!warp_layer_of(layer).hidden, @"frames: our picture is shown while the game draws");
		run_main_loop(0.7);
		lib.set("test_tick", 1);
		check(warp_layer_of(layer).hidden, @"frames: our picture is hidden 0.7 s after the last game frame");
	}

	int attached = 0, reused = 0;
	for (int i = 0; i < 20; i++) {
		uintptr_t old = (uintptr_t)(__bridge void *)layer;
		@autoreleasepool {
			layer = nil;
			run_main_loop(0.02);
			layer = bare_layer(device);
		}
		reused += (uintptr_t)(__bridge void *)layer == old;
		for (int k = 0; k < 10 && !warp_layer_of(layer); k++) {
			draw_frame(layer, queue, 1);
			run_main_loop(0.02);
		}
		attached += warp_layer_of(layer) != nil;
	}
	check(attached == 20, [NSString stringWithFormat:@"frames: %d of 20 new layers got our picture, %d at a reused address",
	                                                  attached, reused]);
	fflush(stdout);
	return failures != 0;
}

// Waits until the policy has said yes, then runs crosshair_check.m in this process.
// [Claude Opus 5.6, 2026-12-24]
static int crosshair_process(void)
{
	library lib;
	void *read = dlsym(RTLD_DEFAULT, "turn_smoothing_test_read");
	if (!find_library(&lib) || !read)
		return 1;
	for (int i = 0; i < 500 && lib.get("policy") == TS_POLICY_CHECKING; i++)
		run_main_loop(0.01);
	id<MTLDevice> device = MTLCreateSystemDefaultDevice();
	int failed = crosshair_check(check, device, bare_layer(device), (void *)lib.set, (void *)lib.get, read);
	fflush(stdout);
	return failed || failures != 0;
}

// Draws frames into a layer without a window, waits for the policy's answer, draws some
// more, then looks for traces. expect: "off" (no trace at all), "on" (hooks, layer and
// mouse, which proves the search finds them), "log" (hooks only) or "frames" (see
// frames_check). [Claude Opus 5.6, 2026-12-23]
int hooks_check(const char *expect)
{
	if (!strcmp(expect, "frames"))
		return frames_check();
	if (!strcmp(expect, "crosshair"))
		return crosshair_process();
	double start = CACurrentMediaTime(), first_frame = 0;
	count_mouse_monitors();
	library lib;
	if (!find_library(&lib))
		return 1;
	id<MTLDevice> device = MTLCreateSystemDefaultDevice();
	id<MTLCommandQueue> queue = [device newCommandQueue];
	CAMetalLayer *layer = bare_layer(device);
	checked_layer = layer;
	int after = 0, frames = 0;
	while (after < 30 && CACurrentMediaTime() - start < 15) {
		if (draw_frame(layer, queue, 0)) {
			first_frame = first_frame ?: CACurrentMediaTime() - start;
			frames++;
		}
		after += lib.get("policy") != TS_POLICY_CHECKING;
		run_main_loop(0.016);
	}
	char text[768];
	int allowed = lib.policy(text, sizeof text);
#if defined(__x86_64__)
	const char *arch = "x86_64";
#else
	const char *arch = "arm64";
#endif
	printf("RESULT policy: %s\nRESULT %s, %d frames, the first after %.0f ms\n", text, arch, frames, first_frame * 1000);
	int traces = warp_traces();
	int want = !strcmp(expect, "on") ? 7 : !strcmp(expect, "log") ? 1 : 0;
	int ok = frames > 0 && traces == want && allowed == (want != 0);
	fflush(stdout);
	return !ok;
}

// Starts this app again with the library loaded and only the given settings, and expects
// its hooks check to pass. program is the Windows program the process seems to run, given the
// way Wine does it. The throwaway HOME keeps the run away from real settings.
// [Claude Opus 5.6, 2026-12-23]
static void expect_process(const char *app, const char *dylib, NSString *what, const char *expect, NSString *program,
                           NSDictionary *env)
{
	NSMutableArray<NSString *> *lines = [NSMutableArray new];
	for (NSString *name in NSProcessInfo.processInfo.environment)
		if (![name hasPrefix:@"ROSETTAISH_"] && ![name hasPrefix:@"STEAM"] && ![name hasPrefix:@"Steam"] &&
		    ![name hasPrefix:@"DYLD_"] && ![name isEqual:@"HOME"] && ![name hasPrefix:@"WINE"])
			[lines addObject:[NSString stringWithFormat:@"%@=%@", name, NSProcessInfo.processInfo.environment[name]]];
	[lines addObject:[NSString stringWithFormat:@"DYLD_INSERT_LIBRARIES=%s", dylib]];
	[lines addObject:[@"HOME=" stringByAppendingString:game(@"home", @[])]];
	[lines addObject:[@"WINEPREFIX=" stringByAppendingString:stand_in_prefix()]];
	for (NSString *name in env)
		[lines addObject:[NSString stringWithFormat:@"%@=%@", name, env[name]]];
	char *envp[lines.count + 1];
	for (NSUInteger i = 0; i < lines.count; i++)
		envp[i] = strdup(lines[i].UTF8String);
	envp[lines.count] = NULL;
	char *argv[] = {(char *)app, (char *)program.UTF8String, "--check-hooks", (char *)expect, NULL};
	printf("---- %s\n", what.UTF8String);
	fflush(stdout);
	// The same architecture as this process, so an x86_64 run checks the x86_64 library.
	posix_spawnattr_t attr;
	posix_spawnattr_init(&attr);
#if defined(__x86_64__)
	cpu_type_t cpu = CPU_TYPE_X86_64;
#else
	cpu_type_t cpu = CPU_TYPE_ARM64;
#endif
	posix_spawnattr_setbinpref_np(&attr, 1, &cpu, NULL);
	pid_t pid = 0;
	int status = -1;
	if (posix_spawn(&pid, app, NULL, &attr, argv, envp) == 0)
		waitpid(pid, &status, 0);
	posix_spawnattr_destroy(&attr);
	for (NSUInteger i = 0; i < lines.count; i++)
		free(envp[i]);
	check(status == 0, [NSString stringWithFormat:@"process: %@ = %s", what, expect]);
}

// If an "off" case fails here, the library touched a game it was told to leave alone.
// [Claude Opus 5.6, 2026-12-23]
static void check_processes(const char *app, const char *dylib)
{
	NSString *id = @"STEAM_COMPAT_APP_ID", *path = @"STEAM_COMPAT_INSTALL_PATH", *on = @"ROSETTAISH_TURNSMOOTHING",
	         *games = @"ROSETTAISH_TURNSMOOTHING_GAMES", *override = @"ROSETTAISH_TURNSMOOTHING_ANTICHEAT_OVERRIDE",
	         *log = @"ROSETTAISH_TURNSMOOTHING_LOG_PASSES";
	NSString *clean = [temp stringByAppendingPathComponent:@"clean"], *eac = [temp stringByAppendingPathComponent:@"eac1"],
	         *shut = [temp stringByAppendingPathComponent:@"shut"];
	NSString *plain = @"S:\\clean\\Game.exe";
	expect_process(app, dylib, @"nothing set", "off", plain, @{id: @"730", path: clean});
	expect_process(app, dylib, @"game turned off", "off", plain, @{id: @"730", path: clean, on: @"1", games: @"730=0"});
	expect_process(app, dylib, @"game on, clean folder", "on", plain, @{id: @"730", path: clean, games: @"730=1"});
	expect_process(app, dylib, @"game on, Easy Anti-Cheat", "off", plain, @{id: @"730", path: eac, games: @"730=1"});
	expect_process(app, dylib, @"game on, unreadable folder", "off", plain, @{id: @"730", path: shut, games: @"730=1"});
	expect_process(app, dylib, @"game on, no folder known", "off", plain, @{id: @"730", games: @"730=1"});
	expect_process(app, dylib, @"game on, Easy Anti-Cheat, override", "on", plain,
	               @{id: @"730", path: eac, games: @"730=1", override: @"730"});
	expect_process(app, dylib, @"pass log only, clean folder", "log", plain,
	               @{id: @"730", path: clean, games: @"730=1", log: @"only"});
	expect_process(app, dylib, @"pass log asked for, game off", "off", plain, @{id: @"730", path: clean, log: @"1"});
	expect_process(app, dylib, @"game on, program with anti-cheat elsewhere", "off", @"S:\\other\\Beside\\Game.exe",
	               @{id: @"730", path: clean, games: @"730=1"});
	expect_process(app, dylib, @"game on, program can't be found", "off", @"S:\\none.exe",
	               @{id: @"730", path: clean, games: @"730=1"});
	expect_process(app, dylib, @"frames, sizes and layers", "frames", plain, @{id: @"730", path: clean, games: @"730=1"});
	expect_process(app, dylib, @"the crosshair stays still", "crosshair", plain, @{id: @"730", path: clean, games: @"730=1"});
	expect_process(app, dylib, @"pass log only, Easy Anti-Cheat", "off", plain,
	               @{id: @"730", path: eac, games: @"730=1", log: @"only"});
}

// Runs every check and returns the exit code. dylib may be NULL to check only the rules.
// [Claude Opus 5.6, 2026-12-23]
int policy_check(const char *app, const char *dylib)
{
	char dir[PATH_MAX];
	snprintf(dir, sizeof dir, "%s/turn-smoothing-check.XXXXXX", NSTemporaryDirectory().fileSystemRepresentation);
	if (!mkdtemp(dir)) {
		perror("mkdtemp");
		return 1;
	}
	temp = @(dir);
	check_folders();
	check_programs();
	check_answers();
	if (dylib)
		check_processes(app, dylib);
	// The unreadable folders must be opened again before they can be removed.
	chmod([temp stringByAppendingPathComponent:@"locked/Secret"].fileSystemRepresentation, 0700);
	chmod([temp stringByAppendingPathComponent:@"shut"].fileSystemRepresentation, 0700);
	NSError *error = nil;
	if (![NSFileManager.defaultManager removeItemAtPath:temp error:&error])
		printf("could not remove %s: %s\n", dir, error.localizedDescription.UTF8String);
	printf("RESULT %d checks, %d failed\n", checks, failures);
	return failures != 0;
}
