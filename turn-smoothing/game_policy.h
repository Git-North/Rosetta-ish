// Answers one question: may turn smoothing run for this game? Off by default, switched per
// game, and off when the game folder holds Easy Anti-Cheat or BattlEye files.
// Why its own file, in plain C without Metal or AppKit: it is checked without a window, and
// the app can compile the same rules in for a settings page. It only ever turns our own
// feature off; it hides nothing from an anti-cheat and changes no game file.
// [Claude Opus 5.6, 2026-12-23]

#ifndef TS_GAME_POLICY_H
#define TS_GAME_POLICY_H

#include <stddef.h>
#include <stdint.h>

// What the folder check found. UNKNOWN means part of the folder was not seen, so it can
// never be read as "clean". [Claude Opus 5.6, 2026-12-23]
typedef enum {
	TS_SCAN_CLEAN,
	TS_SCAN_EASYANTICHEAT,
	TS_SCAN_BATTLEYE,
	TS_SCAN_UNKNOWN,
} ts_scan_state;

typedef struct {
	ts_scan_state state;
	char detail[256];      // the matching path inside the game folder, or why it is unknown
	unsigned entries;      // files and folders looked at
	double seconds;
} ts_scan_result;

typedef struct {
	unsigned entries;
	int depth;             // folders below the game folder
	double seconds;
	int names_only;        // look at the names in this one folder and nothing below it
} ts_scan_limits;

extern const ts_scan_limits ts_scan_default_limits;

// The settings for one game, already looked up by its Steam app id. [Claude Opus 5.6, 2026-12-23]
typedef struct {
	uint64_t app_id;       // 0 = not known
	int default_on;        // the global default
	int game;              // this game's own setting: -1 none, 0 off, 1 on
	int anticheat_override;
	const char *folder;    // the game folder, NULL when not known
} ts_policy_settings;

// What is known about the running process, to find the folder of the program in it.
// [Claude Opus 5.6, 2026-12-23]
typedef struct {
	int argc;
	const char *const *argv;
	const char *cwd;           // NULL when not known
	const char *prefix;        // WINEPREFIX, NULL when not set
	const char *executable;    // the native executable; under Wine that is Wine's loader
} ts_process;

// Why the answer is what it is. The order is not part of the format; the names from
// ts_policy_code() are. [Claude Opus 5.6, 2026-12-23]
typedef enum {
	TS_POLICY_OFF_DEFAULT,
	TS_POLICY_OFF_GAME,
	TS_POLICY_CHECKING,        // wanted, but the folder check has not answered yet: still off
	TS_POLICY_OFF_ANTICHEAT,
	TS_POLICY_OFF_UNKNOWN,
	TS_POLICY_ON_CLEAN,
	TS_POLICY_ON_OVERRIDE,
} ts_policy_reason;

int ts_policy_allows(ts_policy_reason reason);
const char *ts_policy_code(ts_policy_reason reason);

ts_policy_settings ts_policy_settings_from(const char *(*get)(const char *name));
ts_scan_result ts_scan_game_folder(const char *path, ts_scan_limits limits);
int ts_program_folder(const ts_process *process, char *folder, char *drive);
ts_scan_result ts_scan_game(const char *game, const ts_process *process, ts_scan_limits limits);
ts_policy_reason ts_policy_decide(const ts_policy_settings *settings, const ts_scan_result *scan);
void ts_policy_describe(const ts_policy_settings *settings, const ts_scan_result *scan, char *out, size_t size);

#endif
