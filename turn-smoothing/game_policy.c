// Per-game switch and anti-cheat folder check for turn smoothing, see game_policy.h.
// The settings come from environment variables, the way the launch script already hands
// settings to a game; the format is written down in README.md. [Claude Opus 5.6, 2026-12-23]

#include "game_policy.h"

#include <dirent.h>
#include <errno.h>
#include <fcntl.h>
#include <limits.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include <time.h>
#include <unistd.h>

#pragma mark - Settings

// Reads a whole string of digits as an app id; 0 for anything else. Why strict: "730abc"
// must not switch game 730. [Claude Opus 5.6, 2026-12-23]
static uint64_t parse_app_id(const char *s, size_t n)
{
	uint64_t id = 0;
	if (n == 0 || n > 19)
		return 0;
	for (size_t i = 0; i < n; i++) {
		if (s[i] < '0' || s[i] > '9')
			return 0;
		id = id * 10 + (uint64_t)(s[i] - '0');
	}
	return id;
}

// Finds one game in a comma-separated list. Entries are "id=value", or just "id" when
// values is 0. Returns -1 when the game is not listed, else 1 for "1" (or a bare id) and 0
// for any other value. Why 0 for a value it can't read: a typo must not switch turn smoothing on.
// The last entry for a game wins, as with repeated launch options. [Claude Opus 5.6, 2026-12-23]
static int find_game(const char *list, uint64_t app_id, int values)
{
	int found = -1;
	while (list && *list && app_id) {
		size_t n = strcspn(list, ",");
		const char *s = list, *end = list + n;
		while (s < end && *s == ' ')
			s++;
		while (end > s && end[-1] == ' ')
			end--;
		const char *eq = values ? memchr(s, '=', (size_t)(end - s)) : NULL;
		const char *id_end = eq ? eq : end;
		if ((eq != NULL) == (values != 0) && parse_app_id(s, (size_t)(id_end - s)) == app_id)
			found = values ? end - eq == 2 && eq[1] == '1' : 1;
		list += n;
		if (*list == ',')
			list++;
	}
	return found;
}

// Collects the settings for the running game. The app id is looked for in the same places
// and order as in compat_run.sh. Why the override takes app ids and not "1": it stays per
// game even when someone sets it for everything. [Claude Opus 5.6, 2026-12-23]
ts_policy_settings ts_policy_settings_from(const char *(*get)(const char *name))
{
	ts_policy_settings s = {.game = -1};
	const char *v = get("STEAM_COMPAT_APP_ID");
	if (v)
		s.app_id = parse_app_id(v, strlen(v));
	if (!s.app_id && (v = get("SteamAppId")))
		s.app_id = parse_app_id(v, strlen(v));
	if (!s.app_id && (v = get("STEAM_COMPAT_DATA_PATH"))) {
		const char *slash = strrchr(v, '/');
		const char *base = slash ? slash + 1 : v;
		s.app_id = parse_app_id(base, strlen(base));
	}
	v = get("ROSETTAISH_TURNSMOOTHING");
	s.default_on = v && !strcmp(v, "1");
	s.game = find_game(get("ROSETTAISH_TURNSMOOTHING_GAMES"), s.app_id, 1);
	s.anticheat_override = find_game(get("ROSETTAISH_TURNSMOOTHING_ANTICHEAT_OVERRIDE"), s.app_id, 0) == 1;
	v = get("STEAM_COMPAT_INSTALL_PATH");
	s.folder = v && *v ? v : NULL;
	return s;
}

#pragma mark - Folder check

// Bounds for a real game folder. Why these: they are far above the games they were measured
// on (see README.md), so ordinary games get an answer, while a wrong path such as a whole
// disk still stops. [Claude Opus 5.6, 2026-12-23]
const ts_scan_limits ts_scan_default_limits = {.entries = 200000, .depth = 24, .seconds = 20};

// Lower case for A to Z only. Why not tolower(): it follows the locale, and Turkish has its
// own rules for the letter I, which both names could contain. [Claude Opus 5.6, 2026-12-23]
static char lower(char c)
{
	return c >= 'A' && c <= 'Z' ? (char)(c + 32) : c;
}

static int starts(const char *s, const char *prefix)
{
	return strncmp(s, prefix, strlen(prefix)) == 0;
}

static int ends(const char *s, const char *suffix)
{
	size_t n = strlen(s), m = strlen(suffix);
	return n >= m && strcmp(s + n - m, suffix) == 0;
}

// Says which anti-cheat a file or folder name belongs to, or CLEAN. The setup, service and
// eac_server64.dll names are also in SteamDB's FileDetectionRuleSets; the others are from
// memory of shipped games. Why "contains" for the two full names: games add their own
// prefixes and suffixes, and a wrong match only leaves turn smoothing off, which the override
// can undo. Spaces and underscores are not skipped: one real
// game has a picture with "battle_ye" in its name. [Claude Opus 5.6, 2026-12-23]
static ts_scan_state classify(const char *name)
{
	char s[NAME_MAX * 4 + 1];
	size_t n = 0;
	for (; name[n] && n < sizeof s - 1; n++)
		s[n] = lower(name[n]);
	s[n] = 0;
	if (strstr(s, "easyanticheat") || !strcmp(s, "start_protected_game.exe") ||
	    !strcmp(s, "eac_server64.dll") || !strcmp(s, "eaclauncher.exe") || ends(s, "_eac.exe") ||
	    ends(s, "_eac_eos.exe"))
		return TS_SCAN_EASYANTICHEAT;
	if (strstr(s, "battleye") || (starts(s, "beservice") && ends(s, ".exe")) ||
	    (starts(s, "beclient") && ends(s, ".dll")) || starts(s, "belauncher.") || !strcmp(s, "bedaisy.sys") ||
	    ends(s, "_be.exe"))
		return TS_SCAN_BATTLEYE;
	return TS_SCAN_CLEAN;
}

static double seconds_now(void)
{
	return clock_gettime_nsec_np(CLOCK_UPTIME_RAW) * 1e-9;
}

// One folder waiting to be read, as a path below the game folder. [Claude Opus 5.6, 2026-12-23]
typedef struct pending {
	struct pending *next;
	int depth;
	char path[];
} pending;

// Notes why the folder was not fully seen; the first reason is kept. [Claude Opus 5.6, 2026-12-23]
static void note_unknown(ts_scan_result *r, const char *why, const char *path)
{
	if (r->state != TS_SCAN_CLEAN)
		return;
	r->state = TS_SCAN_UNKNOWN;
	snprintf(r->detail, sizeof r->detail, "%s%s%s", why, *path ? ": " : "", path);
}

// True when a link leads to a folder outside the game folder, whose files are then unseen.
// Why links to the inside don't count: the folder they lead to is read on its own.
// Broken and circular links lead nowhere and hide nothing. [Claude Opus 5.6, 2026-12-23]
static int link_leads_out(int root_fd, const char *root, const char *path)
{
	struct stat st;
	char full[PATH_MAX], real[PATH_MAX];
	if (fstatat(root_fd, path, &st, 0) != 0)
		return errno != ENOENT && errno != ELOOP && errno != ENOTDIR;
	if (!S_ISDIR(st.st_mode))
		return 0;
	if (snprintf(full, sizeof full, "%s/%s", root, path) >= (int)sizeof full || !realpath(full, real))
		return 1;
	size_t n = strlen(root);
	return strncmp(real, root, n) != 0 || (real[n] != '/' && real[n] != 0);
}

// Looks for anti-cheat files, folder by folder from the top, and stops at the first one.
// Why breadth first: they sit near the top, so games that have them are answered quickly.
// Folders are opened relative to the game folder without following any link, so the check
// can't be led elsewhere. A part it can't read makes the answer "unknown", but it goes on,
// since a real find says more. [Claude Opus 5.6, 2026-12-23]
ts_scan_result ts_scan_game_folder(const char *path, ts_scan_limits limits)
{
	ts_scan_result r = {.state = TS_SCAN_CLEAN};
	double start = seconds_now();
	char root[PATH_MAX];
	int root_fd = path && *path && realpath(path, root) ? open(root, O_RDONLY | O_DIRECTORY | O_CLOEXEC) : -1;
	if (root_fd < 0) {
		note_unknown(&r, path && *path ? "the folder can't be read" : "the game folder is not known", "");
		return r;
	}
	pending *first = calloc(1, sizeof *first + 2), *last = first;
	int stop = first == NULL;
	if (first)
		strcpy(first->path, ".");
	else
		note_unknown(&r, "out of memory", "");
	while (first) {
		pending *dir = first;
		int fd = stop ? -1 : openat(root_fd, dir->path, O_RDONLY | O_DIRECTORY | O_CLOEXEC | O_NOFOLLOW_ANY);
		DIR *d = fd < 0 ? NULL : fdopendir(fd);
		if (!d && !stop)
			note_unknown(&r, "a folder can't be read", dir->path);
		if (!d && fd >= 0)
			close(fd);
		while (d && !stop) {
			errno = 0;
			struct dirent *e = readdir(d);
			if (!e) {
				if (errno)
					note_unknown(&r, "a folder can't be read", dir->path);
				break;
			}
			if (!strcmp(e->d_name, ".") || !strcmp(e->d_name, ".."))
				continue;
			if (r.entries >= limits.entries || ((r.entries & 255) == 0 && seconds_now() - start > limits.seconds)) {
				note_unknown(&r, r.entries >= limits.entries ? "too many files" : "the check took too long", "");
				stop = 1;
				break;
			}
			r.entries++;
			const char *parent = strcmp(dir->path, ".") ? dir->path : "";
			size_t size = strlen(parent) + strlen(e->d_name) + 2;
			pending *item = calloc(1, sizeof *item + size);
			if (!item) {
				note_unknown(&r, "out of memory", "");
				stop = 1;
				break;
			}
			snprintf(item->path, size, "%s%s%s", parent, *parent ? "/" : "", e->d_name);
			item->depth = dir->depth + 1;
			ts_scan_state found = classify(e->d_name);
			if (found != TS_SCAN_CLEAN) {
				r.state = found;
				snprintf(r.detail, sizeof r.detail, "%s", item->path);
				free(item);
				stop = 1;
				break;
			}
			// Some file systems leave the type out of the listing.
			int type = e->d_type;
			struct stat st;
			if (type == DT_UNKNOWN) {
				if (fstatat(root_fd, item->path, &st, AT_SYMLINK_NOFOLLOW) == 0)
					type = S_ISDIR(st.st_mode) ? DT_DIR : S_ISLNK(st.st_mode) ? DT_LNK : DT_REG;
				else
					note_unknown(&r, "a file can't be read", item->path);
			}
			if (limits.names_only)
				type = DT_REG;
			if (type == DT_LNK && link_leads_out(root_fd, root, item->path))
				note_unknown(&r, "a link leads out of the game folder", item->path);
			if (type == DT_DIR && item->depth > limits.depth)
				note_unknown(&r, "folders are nested too deep", item->path);
			else if (type == DT_DIR) {
				last->next = item;
				last = item;
				continue;
			}
			free(item);
		}
		if (d)
			closedir(d);
		first = dir->next;
		free(dir);
	}
	close(root_fd);
	r.seconds = seconds_now() - start;
	return r;
}

#pragma mark - The running program

static int is_file(const char *path)
{
	struct stat st;
	return stat(path, &st) == 0 && S_ISREG(st.st_mode);
}

static int is_exe(const char *path)
{
	size_t n = strlen(path);
	return n > 4 && strcasecmp(path + n - 4, ".exe") == 0;
}

// Turns a program name from Wine's command line into a Mac path, through the prefix's drive
// links. drive gets the Mac folder the drive letter stands for, "/" for other paths. 0 when
// it can't be told, such as "C:game.exe" or a network path. [Claude Opus 5.6, 2026-12-23]
static int unix_path(const ts_process *p, const char *name, char *out, char *drive)
{
	char base[PATH_MAX];
	int n;
	strcpy(drive, "/");
	if (!strncmp(name, "\\\\?\\", 4) || !strncmp(name, "\\??\\", 4))
		name += 4;
	if (lower(name[0]) >= 'a' && lower(name[0]) <= 'z' && name[1] == ':') {
		if ((name[2] != '\\' && name[2] != '/') || !p->prefix)
			return 0;
		n = snprintf(base, sizeof base, "%s/dosdevices/%c:", p->prefix, lower(name[0]));
		if (n >= (int)sizeof base || !realpath(base, drive))
			return 0;
		n = snprintf(out, PATH_MAX, "%s/%s", drive, name + 3);
	} else if (name[0] == '/') {
		n = snprintf(out, PATH_MAX, "%s", name);
	} else if (name[0] == '\\' || !p->cwd) {
		return 0;
	} else {
		n = snprintf(out, PATH_MAX, "%s/%s", p->cwd, name);
	}
	if (n < 0 || n >= PATH_MAX)
		return 0;
	for (char *c = out; *c; c++)
		if (*c == '\\')
			*c = '/';
	return 1;
}

// Finds the folder of the running program; both results are PATH_MAX buffers with resolved
// paths. Under Wine the native executable is only the loader, so the program is taken from
// the arguments: Wine starts a process as "loader program arguments", with one more loader
// path in front when it uses a preloader (ntdll/unix/loader.c in Wine 11.15). A path with
// spaces that was not quoted arrives in pieces, so the pieces are joined until a file is
// found, as Windows does. Only an .exe counts: the loader itself would lead to Wine's own
// folder, which is always clean. Returns 0 when the program can't be found.
// [Claude Opus 5.6, 2026-12-23]
int ts_program_folder(const ts_process *p, char *folder, char *drive)
{
	char name[PATH_MAX] = "", path[PATH_MAX], real[PATH_MAX];
	const char *slash = p->executable ? strrchr(p->executable, '/') : NULL;
	int wine = p->prefix != NULL || (slash && strstr(slash, "wine"));
	int first = p->argc > 2 && p->argv[1][0] == '/' && !is_exe(p->argv[1]) ? 2 : 1;
	int found = 0;
	if (!wine) {
		strcpy(drive, "/");
		found = p->executable && realpath(p->executable, real) != NULL;
	}
	for (int i = first; wine && !found && i < p->argc; i++) {
		size_t n = strlen(name);
		if (snprintf(name + n, sizeof name - n, "%s%s", n ? " " : "", p->argv[i]) >= (int)(sizeof name - n) ||
		    !unix_path(p, name, path, drive))
			return 0;
		if (!is_exe(path))
			strlcat(path, ".exe", sizeof path);
		found = is_file(path) && realpath(path, real) != NULL;
	}
	if (!found)
		return 0;
	*strrchr(real, '/') = 0;
	strcpy(folder, *real ? real : "/");
	return 1;
}

static int is_inside(const char *path, const char *folder)
{
	size_t n = strlen(folder);
	return !strncmp(path, folder, n) && (path[n] == '/' || path[n] == 0);
}

// Adds a second folder's result: a find beats "unknown", and "unknown" beats clean. where
// says which folder it was, without naming its path. [Claude Opus 5.6, 2026-12-23]
static void add_result(ts_scan_result *r, const ts_scan_result *more, const char *where)
{
	int first_unknown = r->state == TS_SCAN_CLEAN && more->state == TS_SCAN_UNKNOWN;
	if (first_unknown || more->state == TS_SCAN_EASYANTICHEAT || more->state == TS_SCAN_BATTLEYE) {
		r->state = more->state;
		snprintf(r->detail, sizeof r->detail, "%s: %s", where, more->detail);
	}
	r->entries += more->entries;
	r->seconds += more->seconds;
}

// Searches the game folder from Steam and, when the running program is somewhere else, its
// folder too. Why: a game started through another launcher lives outside Steam's folder,
// which then looks clean. Of the folders above the program only the names are read, 4
// levels up at most and never above its drive: Unreal games keep the program 3 folders
// below EasyAntiCheat, and a full search up there would run through other games.
// [Claude Opus 5.6, 2026-12-23]
ts_scan_result ts_scan_game(const char *game, const ts_process *process, ts_scan_limits limits)
{
	char folder[PATH_MAX], drive[PATH_MAX], root[PATH_MAX];
	ts_scan_result r = ts_scan_game_folder(game, limits), more = {.state = TS_SCAN_UNKNOWN};
	if (r.state == TS_SCAN_EASYANTICHEAT || r.state == TS_SCAN_BATTLEYE)
		return r;
	if (!ts_program_folder(process, folder, drive)) {
		snprintf(more.detail, sizeof more.detail, "its folder can't be told");
		add_result(&r, &more, "the running program");
		return r;
	}
	if (game && realpath(game, root) && is_inside(folder, root))
		return r;
	more = ts_scan_game_folder(folder, limits);
	add_result(&r, &more, "the running program's folder");
	limits.names_only = 1;
	for (int up = 0; up < 4 && strcmp(folder, drive) && strcmp(folder, "/"); up++) {
		if (r.state == TS_SCAN_EASYANTICHEAT || r.state == TS_SCAN_BATTLEYE)
			break;
		char *slash = strrchr(folder, '/');
		slash[slash == folder] = 0;
		more = ts_scan_game_folder(folder, limits);
		add_result(&r, &more, "above the running program");
	}
	return r;
}

#pragma mark - The answer

// The rules, in one place and without side effects. scan is NULL while the folder check has
// not run: a game that is off needs none. The override only lifts the folder check; it
// never switches turn smoothing on by itself. [Claude Opus 5.6, 2026-12-23]
ts_policy_reason ts_policy_decide(const ts_policy_settings *s, const ts_scan_result *scan)
{
	if (s->game == 0)
		return TS_POLICY_OFF_GAME;
	if (s->game < 0 && !s->default_on)
		return TS_POLICY_OFF_DEFAULT;
	if (!scan)
		return TS_POLICY_CHECKING;
	if (scan->state == TS_SCAN_CLEAN)
		return TS_POLICY_ON_CLEAN;
	if (s->anticheat_override)
		return TS_POLICY_ON_OVERRIDE;
	return scan->state == TS_SCAN_UNKNOWN ? TS_POLICY_OFF_UNKNOWN : TS_POLICY_OFF_ANTICHEAT;
}

int ts_policy_allows(ts_policy_reason reason)
{
	return reason == TS_POLICY_ON_CLEAN || reason == TS_POLICY_ON_OVERRIDE;
}

// Stable names for logs and a later settings page. [Claude Opus 5.6, 2026-12-23]
const char *ts_policy_code(ts_policy_reason reason)
{
	switch (reason) {
	case TS_POLICY_OFF_DEFAULT: return "off-default";
	case TS_POLICY_OFF_GAME: return "off-game";
	case TS_POLICY_CHECKING: return "checking";
	case TS_POLICY_OFF_ANTICHEAT: return "off-anticheat";
	case TS_POLICY_OFF_UNKNOWN: return "off-unknown";
	case TS_POLICY_ON_CLEAN: return "on";
	case TS_POLICY_ON_OVERRIDE: return "on-override";
	}
	return "off-default";
}

// One line for the log. Only paths inside the game folder are named, because logs get
// shared and the full path holds the account name. [Claude Opus 5.6, 2026-12-23]
void ts_policy_describe(const ts_policy_settings *s, const ts_scan_result *scan, char *out, size_t size)
{
	ts_policy_reason reason = ts_policy_decide(s, scan);
	const char *what = scan && scan->state == TS_SCAN_BATTLEYE ? "BattlEye" : "Easy Anti-Cheat";
	char why[400] = "";
	switch (reason) {
	case TS_POLICY_OFF_DEFAULT:
		snprintf(why, sizeof why, "not turned on for this game");
		break;
	case TS_POLICY_OFF_GAME:
		snprintf(why, sizeof why, "turned off for this game");
		break;
	case TS_POLICY_CHECKING:
		snprintf(why, sizeof why, "checking the game folder for anti-cheat files");
		break;
	case TS_POLICY_OFF_ANTICHEAT:
		snprintf(why, sizeof why, "%s found (%s)", what, scan->detail);
		break;
	case TS_POLICY_OFF_UNKNOWN:
		snprintf(why, sizeof why, "could not rule out anti-cheat, %s", scan->detail);
		break;
	case TS_POLICY_ON_CLEAN:
		snprintf(why, sizeof why, "no Easy Anti-Cheat or BattlEye files among %u entries (%.0f ms)", scan->entries,
		         scan->seconds * 1000);
		break;
	case TS_POLICY_ON_OVERRIDE:
		if (scan->state == TS_SCAN_UNKNOWN)
			snprintf(why, sizeof why, "the folder check is overridden (%s). Single-player only: online games may ban "
			         "for tools like this", scan->detail);
		else
			snprintf(why, sizeof why, "%s found (%s), but overridden. Single-player only: online games may ban for "
			         "tools like this", what, scan->detail);
		break;
	}
	snprintf(out, size, "app %llu: %s [%s] %s", (unsigned long long)s->app_id, ts_policy_allows(reason) ? "on" : "off",
	         ts_policy_code(reason), why);
}
