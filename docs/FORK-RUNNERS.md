# Adding a runner kind (fork notes)

Notes for adding two Rosetta-free runners to this fork:

- **open-fex**: MetalSharp-Wine, an arm64 Wine with its own FEX for x86 code.
- **aarchx**: Proton-ish's existing x86_64 Highball Wine, started as `ocerz -native <wine> ...` instead of under Rosetta.

Written 2026-12-04 against `main` at `34bd573` (v1.0.74 plus 17 commits). Line numbers are for that commit.
Everything here comes from reading the code and the installed setup. None of it has been run with a new runner yet.

## 1. Words the code uses

Three separate ideas. Keep them apart, because each one is checked somewhere else.

| Idea | Values today | Where it is defined |
|---|---|---|
| **runtime**: which Wine distribution the runner tree came from | `crossover`, `highball` | `RuntimeKind` in `app/Sources/NotProtonApp/Model/WineRuntime.swift:5` |
| **flavor**: how the Wine loader is started (which CPU path) | `fex` (arm64 loader in `aarch64-unix`), `rosetta` (x86_64 loader in `x86_64-unix`) | `CompatTool.Flavor` in `app/Sources/NotProtonApp/Model/SupportedRunner.swift:63` |
| **build**: one pinned runner, by id | `27.0.0.41073-fex`, `x64-crossover26.3-r27`, ... | `SupportedRunners.all` in `SupportedRunner.swift:139` |

One build can serve several tools. CrossOver's FEX build gives `protonish-fex-41073` (flavor `fex`) and
`protonish-fex-rosetta-41073` (flavor `rosetta`), both from `runners/crossover-27.0.0.41073-fex/root`.

### Name rules that a new kind must follow

- **Runtime names may only be lowercase letters.** The run script falls back to `crossover` for anything else
  (`dylib/feats/compat_run.sh:359`, `case "$np_runtime" in ''|*[!a-z]*) np_runtime=crossover`). The runner folder
  is `<runtime>-<build>`, and the app splits it at the first `<runtime>-` prefix (`RuntimeKind.of(runner:)`,
  `WineRuntime.swift:22`; `RunnerStore.clonedBuilds`, `RunnerStore.swift:54`). So `open-fex` **cannot** be a
  runtime name. Use e.g. `metalsharp` or `openfex`.
- Build ids: `[A-Za-z0-9.-]`, at most 63 characters (`np_is_build_id`, `dylib/util/buildid.h:10`), and no `+`
  (variants use `+`, `RunnerStore.swift:42`).
- Tool names must start with `protonish` and use only `[A-Za-z0-9._-]` (`is_tool_name`, `dylib/feats/compat.c:440`;
  `TOOL_DIR_NAME`, `compat.c:26`). Display names must not contain `"`, `\` or control characters (`compat.c:444`).

## 2. Where the `tools` lines and runner folders come from

### The `tools` file (`~/Library/Application Support/rosetta-ish/tools`)

Written by the **app**, read by the **dylib** inside Steam.

- **Written:** `CompatToolList.sync` (`app/Sources/NotProtonApp/Model/RunnerStore.swift:165`). It builds the list with
  `CompatToolList.resolved` (`:126`), which takes the installed builds (`RunnerStore.installedBuilds`, `:95`, i.e. every
  `runners/<runtime>-<build>/root/lib/wine` whose build id is in `SupportedRunners.all`) and expands each build's
  `tools` array with `SupportedRunners.tools(for:)` (`SupportedRunner.swift:114`). Each line is formatted in
  `CompatToolList.contents` (`RunnerStore.swift:112`):
  `name \t build \t flavor \t runtime \t display`. The runtime column comes from
  `SupportPaths.runtime(forBuild:)` (`app/Sources/NotProtonApp/Support/SupportPaths.swift:59`), which looks for an
  existing `runners/<runtime>-<build>` folder for each `RuntimeKind.allCases`.
- `sync` is called after a runner is set up (`RunnerSetup.prepare`, `app/Sources/NotProtonApp/Model/RunnerSetup.swift:93`),
  on install/repair (`SteamInstaller.swift:142`) and when a clone is removed (`RunnerInstaller.swift:122`).
- Tools are ordered by `SupportedRunners.toolPreference` (`SupportedRunner.swift:97`). FEX tools are hidden before
  their own minimum (`MacOSSupport.loads`: FEX 26.4, CrossArchitecture 27, MetalSharp 15). Before 2026-12-23 one gate
  at 26.0 covered all three. [Claude Opus 5.6, 2026-12-23]
- **Read:** `load_tool_list` → `np_compat_load_tool_list` (`dylib/feats/compat.c:619` and `:486`), once per Steam
  start. Each line goes through `parse_tool_line` (`compat.c:458`), which **rejects** any flavor other than
  `fex`/`rosetta` and any runtime other than `crossover`/`highball` (`is_runtime`, `compat.c:452`). A rejected line is
  logged and skipped, so a new kind is invisible to Steam until the dylib is rebuilt **and deployed into Steam.app**.
- For each tool the dylib writes `~/Library/Application Support/Steam/compatibilitytools.d/<tool>/` with
  `compatibilitytool.vdf`, `toolmanifest.vdf`, `run` (the embedded `compat_run.sh`), and one-line files `flavor`,
  `build`, `runtime` (`write_tool`, `compat.c:640`). The run script reads those three files.
- Tool folders not in the list but with `build`/`flavor` files are "adopted" (`np_compat_adopt_tools`, `compat.c:576`);
  also limited to `fex`/`rosetta`.

Installed state on this Mac (for reference):

```
protonish-fex-41073                       27.0.0.41073-fex       fex      crossover  CrossOver 2026 10 15-ARM64 - FEX
protonish-fex-rosetta-41073               27.0.0.41073-fex       rosetta  crossover  CrossOver 2026 10 15-ARM64 - Rosetta
protonish-highball-x64-crossover26.3-r27  x64-crossover26.3-r27  rosetta  highball   Highball Wine 11 (r27)
```

### Runner folders (`~/Library/Application Support/rosetta-ish/runners/<runtime>-<build>/root`)

- Paths: `SupportPaths.runnerRoot(forBuild:)` and `clonedRoot(forBuild:)` (`SupportPaths.swift:67`, `:75`).
- **CrossOver:** `RunnerInstaller.clone(from: CrossOverInstall)` (`app/Sources/NotProtonApp/Model/RunnerInstaller.swift:10`)
  copies `CrossOver.app/Contents/SharedSupport/CrossOver` out of the bundle (`copyRunner`, `:49`). The build is
  recognised by the SHA-256 of its unix loader (`SupportedRunners.build(loaderSHA256:)`, `SupportedRunner.swift:501`).
- **Highball:** `RunnerInstaller.clone(from: HighballEngine)` (`RunnerInstaller.swift:288`) copies
  `<Highball home>/engines/<id>/engine` with `cp -c -R` (`copyPayload`, `:346`), adds `frameworks`, `renderers`,
  `manifest.json`, strips quarantine/provenance xattrs (`scrubDownloadMarkers`, `:371`) and writes `root/runtime.env`
  from the manifest's `baseEnv` (`writeRuntimeEnv`, `:325`). Engines are found by `HighballSource.discover`
  (`app/Sources/NotProtonApp/Model/HighballSource.swift:36`), matched by manifest id **and** launcher hash (`inspect`, `:58`).
- `verifyClone` (`RunnerInstaller.swift:377`) checks the loader hash and the clean ntdll hashes of the copy.

## 3. How a runner is downloaded, set up and patched

### Download

- CrossOver is never downloaded; the user's own install is copied.
- Highball engines are downloaded by the bundled helper `highball-env install --manifest <json> [--accept-d3dmetal]`
  (`app/Sources/highball-env/main.swift`, `HighballEnvCore/EngineInstall.swift:13`), driven by
  `HighballInstaller` (`app/Sources/NotProtonApp/Model/HighballInstaller.swift`) from
  `SystemStatus.downloadHighballEngine` (`app/Sources/NotProtonApp/SystemStatus.swift:505`). The manifests are copied
  into the app payload by `make app-payload` from the pinned Highball package (`HIGHBALL_ENGINES` in the `Makefile`).
  The engine lands in Highball's own home, then `SystemStatus.setUpHighball` (`SystemStatus.swift:450`) clones it.
- There is no generic "download a zip" path. A new kind needs its own downloader, or a manual step (point the app at an
  unpacked folder, as "Add CrossOver…" does).

### Setup pipeline (same for every kind)

`RunnerSetup.run(from:)` (`RunnerSetup.swift:32`/`:46`) → clone → `RunnerSetup.prepare` (`:56`):

1. `accessStatus` of the build's runtime (CrossOver licence check; Highball: none) (`:81`).
2. `verifyClone` (`:86`).
3. **Stage ntdll:** `NtdllPatcher.stage` (`app/Sources/NotProtonApp/Model/NtdllPatcher.swift:892`).
4. **Install into the runner:** `RunnerPatcher.install` (`app/Sources/NotProtonApp/Model/RunnerPatcher.swift:40`).
5. `CompatToolList.sync`, and a first `run` script per new tool in Steam's `compatibilitytools.d` (`:93`-`:107`).

### How `ntdll-patch` is applied

- Patches are **per build, keyed by exact hashes**. `NtdllPatcher.byBuild[build.id]` (`NtdllPatcher.swift:54`) holds one
  `NtdllPatch` per Windows arch: hook RVA and stolen bytes, cave RVA, payload resource name and hash, image base.
  `RunnerBuild.cleanNtdll` / `patchedNtdll` (`SupportedRunner.swift:28`) pin the input and output SHA-256.
- `NtdllPatcher.write` (`:843`) refuses an input that does not hash to `cleanNtdll`, applies the detour (`apply`, `:546`;
  some builds append a `.npdet` section, `placement: .section`), and refuses an output that does not hash to
  `patchedNtdll`. The result is staged at `rosetta-ish/bridge/wine/<build>/<arch>/ntdll.dll` (`stagedCopy`, `:929`).
- `RunnerPatcher.install` then:
  - copies the staged ntdll over `root/lib/wine/<arch>/ntdll.dll`, keeping the original as `ntdll.dll.notproton-orig`
    (`installNtdll`, `:94`; `keepClean`, `:273`);
  - copies the bridge builtins `lsteamclient.dll` (`i386-windows`, `x86_64-windows`) and `lsteamclient.so` for each
    `*-unix` dir that has a loader (`installBuiltins`, `:121`; `builtins(in:)`, `:16`);
  - **re-signs the unix loader** to add `com.apple.security.cs.allow-dyld-environment-variables`
    (`grantLoaderEntitlement`, `:143`): ad-hoc, hardened runtime, old file kept as `wine.notproton-orig`. It **skips**
    a loader that carries `com.apple.developer.cross-architecture-support` (CrossOver's FEX loader) and one that already
    has the dyld entitlement with a valid signature. A loader with no entitlements is only re-signed for Highball
    (`freshEntitlements`, `:192`); any other runtime throws "carries no entitlements to extend".

  > Correction to the shared brief: Highball's x86_64 loader **is** re-signed. On this Mac,
  > `runners/highball-x64-crossover26.3-r27/root/lib/wine/x86_64-unix/wine` is `adhoc,runtime` with the dyld and
  > disable-library-validation entitlements, and `wine.notproton-orig` sits next to it. CrossOver's FEX loader is left alone.
- Making payloads for a new Wine build: run `ntdll-patch/resolve.py <ntdll.dll>` (needs `pip3 install capstone`) to
  derive hook site, cave and export addresses, then `ntdll-patch/build-ntdll.sh <variant>`, which calls `build.sh`
  (x86_64), `build32.sh` (i386) and `build64.sh` (aarch64). x86_64 and i386 use Homebrew `mingw-w64`; aarch64 uses
  Xcode `clang` with target `aarch64-unknown-none-elf`. Add the `.bin` files to
  `app/Sources/NotProtonApp/Resources/`, a `byBuild` entry, and the hashes in a `RunnerBuild`. The
  `.github/workflows/ntdll-payloads.yml` workflow rebuilds payloads for Highball builds.
- The bridge binaries themselves come from `make bridge` (`bridge/setup-wine-tree.sh`, `lsteamclient/build.sh`,
  `steam-shim/build.sh`), compiled against **stock Wine 11.15** (`WINE_TAG`/`WINE_COMMIT` in `setup-wine-tree.sh`).

## 4. How the run script picks fex vs rosetta and builds the Wine command line

The run script is `dylib/feats/compat_run.sh`. It is embedded into the dylib (`dylib/embed_script.py` → `RUN_SCRIPT`)
and rewritten into every tool folder at each Steam start, and also shipped as `payload/run` for first setup.
**Changing it means rebuilding and redeploying the dylib into Steam.**

1. **Identity** (`compat_run.sh:342`-`:362`): reads `flavor`, `build`, `runtime` from the tool folder; display name from
   `compatibilitytool.vdf`.
2. **Runner root** (`:1184`): `CX_ROOT=$np_support/runners/$np_runtime-$np_build/root`, or a runner *variant*
   (`NOTPROTON_RUNNER_VARIANT`, `:1185`-`:1196`; variant folders `runners/<runtime>-<build>+<names>@<hash>`).
3. **Loader and server** (`:1205`-`:1236`):
   - default: `WINELOADER=$CX_ROOT/lib/wine/aarch64-unix/wine.app/Contents/MacOS/wine`,
     `WINESERVER=$CX_ROOT/bin/wineserver-arm64` (CrossOver's FEX layout);
   - if `flavor = rosetta`, or either of those is missing: `lib/wine/x86_64-unix/wine` and `bin/wineserver`
     (or `bin/wineserver-x86`);
   - if `runtime = highball`: always `lib/wine/x86_64-unix/wine` + `bin/wineserver`, then exports every
     `KEY=VALUE` from `root/runtime.env` the user hasn't set, `WINEDLLPATH_PREPEND` for DXMT,
     `CX_FWD_COMPAT_GL_CTX=1`, `WINEUSERNAME=steamuser`.
   - `wine_unix` (the chosen `*-unix` dir) is what later code keys on: `aarch64-unix` means "FEX-like",
     `x86_64-unix` means "needs Rosetta".
4. **Per-runner defaults** (`:1243`-`:1250`): `np_defaults_runner` is `fex` or `rosetta` and selects
   `rosetta-ish/defaults-<runner>` (written by the Steam panel). D3DMetal/AVX options are dropped for `aarch64-unix`.
5. **Rosetta gate** (`refuse_without_rosetta`, `:2282`): exits with an alert when `wine_unix` is `x86_64-unix` and
   `arch -x86_64 /usr/bin/true` fails.
6. **Prefix template** id `runner_id=$np_runtime-$np_build-${wine_unix##*/}` (`:2322`); templates are built with
   `in_template_env` (`:2325`), which runs `$WINELOADER wineboot --init` with a clean env.
7. **Highball environment** (`highball_environment`, `:2914`, called at `:3122` when `runtime = highball`): runs
   `$np_support/highball-env --prefix … --engine $np_build --appid … --db highball-db.json …` with a 10 s limit and
   imports its `KEY=VALUE` lines into `$STEAM_COMPAT_DATA_PATH/protonish-highball.env`. It skips
   `WINEPREFIX|WINELOADER|WINESERVER|WINEDLLPATH|PATH|WINEUSERNAME|CX_ROOT|WINEDEBUG|WINEMSYNC` (`:2986`).
8. **Launch** (from `:3325`):
   - helper verbs (not `waitforexitandrun`): `"$WINELOADER" "$@"` or `"$WINELOADER" c:\windows\system32\steam.exe "$@"`
     (`:3343`-`:3358`);
   - games, non-Highball (`:3398`, `game_runner` set): a per-game `runner/lib/wine/<unix>/wine.app` copy is started
     directly: `exec <game_app>/Contents/MacOS/wine <shim_exe> "$@"` with env exported in a subshell (`:3925`-`:3955`);
   - games, Highball (`game_runner` empty): the loader is hard-linked into a per-game launcher bundle
     (`:3449`), a `launcher` script is written that re-exports `DYLD_FALLBACK_*` from `runtime.env` and the
     highball-env file and ends in `exec "$WINELOADER" "$@"` (`:3453`-`:3491`), and the game starts with
     `open -n -W -a "$loader_app" --env … --args <shim_exe> "$@"` (`:3956`-`:4001`).
   - `NOTPROTON_*` knobs the script reads include `NOTPROTON_RUNNER_VARIANT`, `NOTPROTON_RETINA[_DPI]`,
     `NOTPROTON_RAW_CONTROLLERS`, `NOTPROTON_DISABLE_HIDRAW`, `NOTPROTON_GAME_MODE`, `NOTPROTON_HIDE_LAUNCHER_TILE`,
     `NOTPROTON_ENV_<NAME>` (passes `<NAME>` through), and it sets `NOTPROTON_OVERLAY_SHIM`,
     `NOTPROTON_FEATURE_DYLIBS`, `NOTPROTON_GAME_CWD`, `NOTPROTON_PLUGIN_LIBS` for the child.
   - With an arm64 loader, `DYLD_INSERT_LIBRARIES` (overlay shim, plugin dylibs) is dropped (`:3933`-`:3938`).

## 5. Where the UI lists engines

- **App, Status screen:** `app/Sources/NotProtonApp/Views/StatusView.swift`: CrossOver section (`crossOverSection`,
  `:580`, rows from `SystemStatus.crossOverRows`, `SystemStatus.swift:158`, which filters `runtime == .crossover`) and
  "Highball (free)" section (`:411`-`:416`, `highballSection`, `:634`, rows from `StatusSnapshot.highball`,
  `SystemStatus.swift:28`/`:59`). A new kind needs its own section (or rows) here plus a snapshot field.
- **Default tool:** `DefaultTool.highballTool` (`app/Sources/NotProtonApp/Model/DefaultTool.swift`) and the dylib's
  `np_compat_apply_default_tool` (`compat.c:1293`) prefer a `highball` tool when Steam has no default.
- **Prefixes screen:** `PrefixTools` picks tools by `CompatTool.prefixArch` (`SupportedRunner.swift:82`;
  `fex` → arm64 prefix, else x86_64) and `WineRuntime.layout` (`WineRuntime.swift:42`, `:84`).
- **Steam's compatibility panel** (injected JS): `dylib/feats/webpatch.c`. It gets the tool list and which tools are
  FEX (`np_webpatch_set_fex_tools`, `:183`, fed by `np_compat_fex_tools`, `compat.c:1397`, i.e. `flavor == "fex"`),
  per-runner defaults `{rosetta, fex}` (`np_webpatch_set_defaults`, `:231`), and finds runner folders for variants with
  a hard-coded `{ "crossover", "highball" }` list (`var_runner_dir`, `:706`). The panel's FEX/Rosetta-only options are
  in the JS strings around `:1526`-`:1711`.

## 6. Hook points for `open-fex` (MetalSharp-Wine, arm64)

A different Wine distribution, so a **new runtime** (letters only, say `metalsharp`) with flavor **`fex`**.

| Change | Where |
|---|---|
| `case metalsharp` in `RuntimeKind`, and a `MetalSharpRuntime: WineRuntime` (loader path, `layout`, `baseEnvironment`, `accessStatus` = no licence) | `WineRuntime.swift:5`, `:27` |
| `RunnerBuild`(s) with `runtime: .metalsharp`, `flavor: "fex"` (or nil), loader hash, clean/patched ntdll hashes, one `CompatTool(name: "protonish-metalsharp-<ver>", flavor: .fex, …)` | `SupportedRunner.swift:139`, `toolPreference` `:97` |
| ntdll patches for its `aarch64-windows`, `x86_64-windows`/`arm64ec`, `i386-windows` ntdll (resolve.py + build64/build/build32) | `NtdllPatcher.byBuild` `:54`, resources |
| Getting the runner: download/unpack the release zip with `ditto`, then copy **only** the Wine tree out of the `.app` (don't modify the `.app`), like `RunnerInstaller.clone(from: HighballEngine)` | new `MetalSharpSource` + `RunnerInstaller.clone(from:)` overload, `RunnerSetup.run(from:)` |
| Loader signature: `grantLoaderEntitlement` skips a loader only if it has `com.apple.developer.cross-architecture-support`. If MetalSharp's loader lacks it and lacks the dyld entitlement, the patcher throws. Re-signing drops MetalSharp's cross-arch entitlement (its docs), so make sure the skip applies, or skip re-signing for this runtime | `RunnerPatcher.swift:143` |
| `lsteamclient.so` for `aarch64-unix` is built against Wine 11.15's `ntdll.so`. MetalSharp ships Wine 11.22: check the unix-call ABI still matches, or build the bridge against 11.22 (`WINE_TAG`/`WINE_COMMIT`) | `bridge/setup-wine-tree.sh`, `RunnerPatcher.installBuiltins` |
| dylib: accept `metalsharp` in `is_runtime` and list it in `var_runner_dir` | `compat.c:452`, `webpatch.c:708` |
| run script: a `metalsharp` branch next to the Highball one, setting `WINELOADER`/`WINESERVER` to MetalSharp's layout (the default `aarch64-unix/wine.app/...` + `bin/wineserver-arm64` is CrossOver's and probably doesn't match) and any FEX env it needs | `compat_run.sh:1205`-`:1236` |
| UI: a section/rows in the Status screen, set-up action in `SystemStatus` | `StatusView.swift:411`, `SystemStatus.swift` |
| NOTICE: MetalSharp-Wine is AGPL-3.0; downloaded, not bundled | `NOTICE` |

## 7. Hook points for `aarchx` (Highball x86_64 Wine under `ocerz -native`)

Same Wine tree and the same ntdll patches as Highball; only the way the loader starts differs. So the simplest fit is
**runtime `highball`, new flavor `aarchx`**: no second copy of the engine (disk is tight), the existing
`highballBuild0024`/`0025` patches and `x86_64-unix/lsteamclient.so` apply unchanged.
(A separate runtime `aarchx` would need a second `runners/aarchx-<build>` copy and duplicate patch entries.)

| Change | Where |
|---|---|
| `case aarchx` in `CompatTool.Flavor` (`unixDir` `x86_64-unix`, `name` "AArchX"; `prefixArch` stays x86_64; availability = `ocerz` found) | `SupportedRunner.swift:63`-`:82` |
| Extra tool on each Highball build: `CompatTool(name: "protonish-highball-aarchx-<id>", flavor: .aarchx, display: "Highball Wine 11 (rNN) - AArchX")` | `SupportedRunners.all` (Highball entries), `toolPreference` |
| dylib: accept `aarchx` in `parse_tool_line` and `np_compat_adopt_tools`; decide how the panel treats it (rosetta-like defaults) | `compat.c:471`, `:603`; `compatpage.c:21` |
| run script: after the Highball block, if `np_flavor = aarchx`, point `WINELOADER`/`WINESERVER` at small wrapper scripts that `exec ocerz -native "$CX_ROOT/lib/wine/x86_64-unix/wine" "$@"` / `... bin/wineserver "$@"`; map `np_defaults_runner` | `compat_run.sh:1215`-`:1250` |
| run script: skip `refuse_without_rosetta` for `aarchx` | `compat_run.sh:2282` |
| run script: the Highball launch path hard-links `$WINELOADER` into the per-game bundle (`:3449`); with a wrapper script this becomes a copy of the script, which works only if the script uses absolute paths | `compat_run.sh:3449`-`:3491` |
| Templates: `runner_id` ends in `x86_64-unix`, so `aarchx` and `rosetta` share one prefix template. Probably fine (same Wine), but separate it if AArchX writes anything different | `compat_run.sh:2322` |
| App launches of Wine outside Steam (prefix tools, winetricks, rebuild) use `WineRuntime.layout`/`PrefixTools`; they would still run the x86_64 loader directly (needs Rosetta) unless taught about `aarchx` | `WineRuntime.swift:84`, `PrefixTools.swift:156` |
| NOTICE: AArchX is LGPL-2.1+, installed separately (Homebrew cask) | `NOTICE` |

Open questions for the aarchx prototype (I don't know the answers):
- Does `ocerz -native` follow `exec` of other x86_64 Mach-Os (wine → wine-preloader, wine → wineserver, `start`)?
  If not, every `WINELOADER`/`WINESERVER` path Wine re-executes must be a wrapper.
- `DYLD_INSERT_LIBRARIES` does not reach the translated process (ocerz 1.0.7, 2026-12-23): macOS loads it into the
  arm64 ocerz, where an x86_64-only library stops the launch, and `OCERZ_GUEST_DYLD_INSERT_LIBRARIES` maps nothing in
  native mode. So the launcher gives AArchX no insert list and adds the plugins to `STEAM_DYLD_INSERT_LIBRARIES`,
  which the Steam bridge (`load_overlay_libraries` in `lsteamclient/unixlib.cpp`) opens inside the game. Limits: they
  load when the game starts Steam's API, not at process start; a non-Steam game gets none (the log says so); the
  library Highball itself inserts for audio is left out. Tried with ocerz and x86_64 stand-ins, not in a game.
  [Claude Opus 5.6, 2026-12-23]
- Does a hardened-runtime ad-hoc signature on the re-signed loader matter when ocerz loads it?

## 8. Building this fork (what was done on 2026-12-04)

- Xcode 27.2 at `/Applications/Xcode.app`; `xcode-select` points at the Command Line Tools, so every make step ran with
  `DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer` (no system-wide change).
- Dobby cloned at `5dfc854` into `vendor/dobby` (untracked, per `vendor/README.md`).
- Homebrew: `mingw-w64 bison flex fontforge gpatch`; font tools in `scratch/fontvenv` (`afdko==4.0.3 fonttools==4.66.1`).
- Order: `make dobby all overlay-shim npload iconmaker appinfo`, `PATH=$PWD/scratch/fontvenv/bin:$PATH make fonts`,
  `make bridge`, `make app` (runs `app-payload`). Output: `out/Proton-ish.app`, `out/protonish.dylib`.
- `make bridge` needs `CX_ROOT` set when more than one runner clone exists (it is only used with `--install`);
  it was set to an empty scratch path so the real runners stay untouched.
- Result (2026-12-04): everything builds. `out/Proton-ish.app` (1.0.74, arm64, `codesign --verify --strict` passes),
  `out/protonish.dylib` (arm64 + x86_64 stub), helpers arm64, bridge: lsteamclient.dll (i386, x86_64),
  lsteamclient.so (arm64, x86_64), steam.exe (x86_64).
- Launch check: the app was started from `out/` with `HOME` set to a scratch folder, but it ignored that and read the real support folder (it appended to `protonish/app.log`; nothing was installed). It stayed running and opened a window. The window
  content (Status screen) could not be captured, because this shell has no screen-recording permission, so it was
  not seen. Not installed anywhere; Steam not touched; Swift tests (`make app-tests`) not run.
- Merge (2026-12-04): `feat/open-fex-runner` and `feat/aarchx-runner` merged into `protonish-fork` (`c6f8694`, `4b44df7`).
  Conflicts only in NOTICE and `dylib/feats/compat_run.sh`, where each branch added its own block at the same spot; both kept.
  The merged tree builds (app 1.0.74, dylib arm64 + x86_64 with both the `metalsharp` runtime and the `aarchx` flavor).
  All 13 make checks, `npload-tests` and `overlay-shim-tests` pass; Swift tests 741 with one failure, "Staging reproduces the
  bridge the python patcher produced", which compares with the bridge the installed Proton-ish staged before v1.0.71's
  ntdll patch change (environment, not code). Not tested in Steam; not installed; not pushed.

- Upstream sync (2026-12-11): upstream 1.0.75 to 1.0.80 merged (`1a507e7`). One conflict, in `compat_run.sh`, where
  upstream rewrote the lines before the Highball block; resolved by taking upstream's side and putting the fork block
  back after `fi # highball`. Upstream's new `l10ncheck` wanted the nine MetalSharp strings in `Localizable.xcstrings`;
  they were added with English "new" placeholders (no machine translations). Then the fork code was moved out of
  upstream's files (section 10). Not tested in Steam; not installed; not pushed.

## 9. Tests to keep green when changing these places

`make runcheck runnervariantcheck routecheck envcheck settingscheck bridgecheck launchercheck` (run-script checks in
`dylib/tests/*.sh`), `make compatcheck featcheck panel-behavior`, `make app-tests` (Swift), `make brandcheck`.

Upstream CI runs more checks than the list above: every `make -s <target>` in `.github/workflows/*.yml` (41 of them,
plus `app-tests`). Run them all before pushing; `npload-tests` is now `plugin-host-tests`.

## 10. Keeping upstream merges easy

*Historic: upstream sync stopped on 2026-12-13 (section 11). The `fork:` hooks stay as a map of what differs from
Proton-ish, and the rule "new logic in `Fork/`, one-line hooks in upstream's files" still holds.* [Claude Sonnet 5.5, 2026-12-13]

The fork keeps its code in files upstream does not have, and touches upstream's files only with short hooks, each
marked `fork:` on the same line. `git grep -n 'fork:'` lists every hook; `git diff origin/main --stat` shows the rest.

Fork-only files (upstream never edits them, so they never conflict):
- `app/Sources/NotProtonApp/Fork/ForkRunners.swift`: the MetalSharp `RunnerBuild` (`ForkRunners.builds`),
  `SupportedRunners.all` (upstream's list plus the fork's), `servedTools`, `templateFlavors`, `bringsSteamBridge`,
  `MetalSharpRuntime`, `RunnerInstaller.clone(fromMetalSharp:)`, `RunnerSetup.run(fromMetalSharp:)`.
- `app/Sources/NotProtonApp/Fork/ForkStatus.swift`: `SystemStatus.downloadMetalSharp` and the Status screen's
  `MetalSharpSection`.
- `app/Sources/NotProtonApp/Fork/ForkAddon.swift`: one downloadable add-on (the author's newest GitHub release,
  checked against GitHub's SHA-256, then pinned backups), unpacked and swapped into `addons/<name>/` whole.
- `app/Sources/NotProtonApp/Fork/ForkAddons.swift`: the add-ons and their sources: x87sidecar (athei; backup
  Highball's v1.9.0), MoltenVK (Khronos; backup Procyon @fa0f5055f807), KosmicKrisp (our own Nix build, `packaging/kosmickrisp`; backup Procyon's lone x86_64 driver), upstream DXVK (doitsujin, with Wine's builtin marker stamped into the variant copies).
  The marker is Wine's 17-byte signature with its NUL; the first version wrote 16 bytes, which Wine ignores ("found in WINEDLLPATH but not a builtin") when the DLL's DOS-stub text runs past 0x50, as mingw's does. Seen with Whisky's DXVK; upstream DXVK 3 was not re-tested, so an add-on downloaded before 2026-12-12 should be downloaded again.
- `app/Sources/NotProtonApp/Fork/ForkPlugins.swift`: writes `plugins/80-rosetta-ish.conf` and
  `variants/80-rosetta-ish.conf`, so the per-game switches (x87sidecar, KosmicKrisp, Khronos MoltenVK, Procyon's
  DXVK/MoltenVK settings) show in each game's properties in Steam through upstream's plugin system.
  `ForkAddonsSection` and `SystemStatus.download(_:)` are in `ForkStatus.swift`.
- `app/Sources/NotProtonApp/Fork/WhiskyRunner.swift`, `WhiskyInstaller.swift`: Whisky's WineCX (runtime `whisky`, one
  Rosetta tool `protonish-whisky-4.8.11`): the `RunnerBuild` with its loader and ntdll hashes, the two Steam-bridge
  `NtdllPatch` entries (`WhiskyRunner.ntdllPatches`, reached through `ForkRunners.ntdllPatches`), `WhiskyRuntime`,
  `RunnerInstaller.clone(fromWhisky:)`, `RunnerSetup.run(fromWhisky:)`, `RuntimeKind.shipsUnsignedLoader`, and the
  installer for frankea/Whisky's release v4.8.11 (`Libraries.tar.gz`, pinned by SHA-256, unpacked with tar). Its
  `WhiskySection` and `SystemStatus.downloadWhisky` are in `ForkStatus.swift`.
- `app/Sources/NotProtonApp/Fork/D3DMetalStore.swift`, `D3DMetalWindow.swift`: Apple's D3DMetal, imported once from Apple's
  own Game Porting Toolkit disk image into `addons/d3dmetal` (see "D3DMetal, imported from Apple" below) and cloned into the
  engines. The Status rows (`D3DMetalRows`) are shown by `ForkAddonsSection`, so upstream's StatusView has no extra line.
- `app/Sources/NotProtonApp/Fork/CloneDedup.swift`, `CloneDedupStatus.swift`: Troubleshooting → Disk space, which turns
  identical files in installed Wine engines and add-ons into APFS clones of one copy (see "Sharing identical files" below).
- `app/Sources/NotProtonApp/Fork/MetalSharpInstaller.swift`, this file, the fork's tests.

Hooks in upstream's files (what to re-check after each upstream merge):
- `SupportedRunner.swift`: `case aarchx`, `case crossarch` and their `name`; `unixDir`, `prefixArch` and the Tahoe
  filter in `tools(...)` ask `runsArm64Wine` instead of `== .fex`; the `crossArch:` parameter and its filter;
  `servedTools` in `tools(...)`; upstream's array renamed
  `upstreamBuilds`. When upstream adds a Highball release, it goes into `upstreamBuilds` and nothing conflicts.
- `WineRuntime.swift`: `case metalsharp` and `case whisky`, each with its `runtime` switch case; CrossOver's
  `layout` asks `runsArm64Wine`. `RunnerStore.swift`: `resolved` passes `CrossArch.builds(in: runners)`.
- `SystemStatus.swift`: `runnerOutcome` and `requireInstallableContent` made internal; `templateFlavors` in the
  template size loop. `SupportPaths.swift`: `templateFlavors` in `prefixTemplates`.
- `StatusView.swift`: three lines, `MetalSharpSection(snapshot: snapshot)`, `WhiskySection(snapshot: snapshot)` and
  `ForkAddonsSection()` after the Highball section.
  One more line, `CloneDedupSection()`, after `componentsSection` in the troubleshooting part.
- `compat_run.sh`, per-game `wine.app`: MetalSharp's loader is copied unchanged (`np_whole_loader`). Its signature covers
  Info.plist and its cross-architecture entitlement needs the profile inside; with our Info.plist macOS
  killed it at start (kernel log 2026-12-23: "code signature validation failed fatally", status 137). So its games show MetalSharp's name in the Dock and have no Game Mode key. CrossOver's arm64 loader
  binds no Info.plist and keeps the game's name (`np_sealed_loader`). More limits of the unchanged loader, read in the
  script and not seen in a game: `np_game_running` and `game-tile` look for `com.protonish.launcher.<id>`, which it
  doesn't have, so a running MetalSharp game counts as not running there and its tile is only made at launch, never
  refreshed by `game-tile`; and hiding the launcher tile (`LSUIElement`) has no effect on it.
  [Claude Opus 5.6, 2026-12-23]
- `RunnerPatcher.swift`: the `bringsSteamBridge` guard in `builtins(in:)`, and `shipsUnsignedLoader` where only
  Highball's loader used to get a fresh signature (`grantLoaderEntitlement`).
- `NtdllPatcher.swift`: `patches(for:)` falls back to `ForkRunners.ntdllPatches` (CrossOver Preview 41428, which
  upstream doesn't pin yet). `Package.swift`: the three `detour*-fex-41428.bin` resources. `SupportedRunner.swift`:
  the two 41428 tool names in `toolPreference`. When upstream pins 41428, take upstream's and drop the fork's entry,
  payloads and these three hooks. `Package.swift` also lists the two Whisky payloads (`detour2-whisky-4811.bin`,
  `detour32-whisky-4811.bin`).
- `compat_run.sh`: one fork block right after `fi # highball` (MetalSharp env, AArchX wrappers, `refuse_without_aarchx`)
  x87sidecar (`ROSETTA_X87_PATH` for Highball under Rosetta) and KosmicKrisp (`CX_LIBVULKAN` for Highball and
  Whisky), and a comment on why Whisky needs nothing else, ending at `# end of fork block`, plus
  a two-line hook just before `np_feat_pick_variants` (it exports `NOTPROTON_WHISKY_DXVK=1`, `_DXMT=1` or `_D3DMETAL=1`
  from `CX_GRAPHICS_BACKEND` on the whisky runtime; it has to run before the variant is chosen, so it can't sit in the
  fork block further down), and single-line hooks in `refuse_without_rosetta`, after the Rosetta check, in
  `verify_runner`, in `install_game_runner`, and the `x87:` and `vulkan:` log lines next to `avx:`. The script is embedded into the dylib whole, so the fork block cannot
  live in its own file without changing upstream's build and its tests.
- `compat.c` (`is_runtime`, `is_flavor`, `is_arm64_flavor` where upstream compared with `"fex"`), `webpatch.c`
  (`runtimes[]`), `compatcheck.c` (the aarchx and crossarch tool lines). `compat_run.sh`: the CrossArchitecture
  part of the fork block, `refuse_without_crossarch` after the AArchX check, `np_variant_arch`, `running_name` and
  the `x86 emulator:` log line. `envcheck.sh`: the CrossArchitecture cases.
  `is_runtime` and `runtimes[]` list `whisky`.
- `ForkCredits.swift`'s sentence about Whisky changes the About text, so its catalog key changed with it.
- `Localizable.xcstrings`: the fork's strings; JSON sorted by key, so they merge like any other entries.
- NOTICE and README: the fork's sections are separate paragraphs.

After a merge: build, run every upstream CI check (section 9), and `git grep -n 'fork:'` to confirm the hooks survived.

## 11. The name: Rosetta-ish

The fork shows the name **Rosetta-ish** (chosen 2026-12-11). **Upstream sync stopped on 2026-12-13**: the fork no
longer merges Proton-ish, so `scripts/fork/sync-upstream.sh` is gone. `scripts/fork/rename.py` stays: it still swaps the
name in text (`--check` exits 1 if a line still says Proton-ish, `--undo` reverses it), and a code line ending in
`rename: keep` is left alone. [Claude Sonnet 5.5, 2026-12-13]

- Renamed (2026-12-11 and 2026-12-13): text in Swift, C, shell and JS, the string catalog, the app's `CFBundleName`,
  the built `.app` and `.zip` names, and the bundle id `io.github.git-north.rosetta-ish`.
- Updates (2026-12-23): there is no update feed, so `Info.plist` has no `SUFeedURL` or `SUPublicEDKey` (they named a feed
  that doesn't exist and upstream's key), Sparkle isn't started, and the app menu says "Releases on GitHub" instead of
  "Check for Updates…". To turn updates on: make the fork's own Sparkle key, publish a signed feed, and add both keys.
  Sparkle stays in the bundle for that. [Claude Opus 5.6, 2026-12-23]
- Renamed with automatic migration (2026-12-13, `feat/rename-visible`). Only names the user can see, or that the fork
  itself wrote, changed; each is one constant or path edit, and the logic is in `Fork/RenameMigration.swift`,
  `Fork/LegacyInsert.swift`, `Fork/ForkSigning.swift` and `Fork/PrefixFiles.swift`, called from upstream's files by
  one-line `fork:` hooks:
  - Support folder `Application Support/protonish` -> `rosetta-ish`, and `Library/Caches/protonish` -> `rosetta-ish`:
    copied once at app start (`RenameMigration.run`, an APFS clone), never moved, because an installed Proton-ish
    still uses the old one. A copy that was interrupted is not mistaken for a finished one.
  - Steam's insert `protonish.dylib` -> `rosettaish.dylib`, `Info.plist.before-protonish` ->
    `Info.plist.before-rosettaish` (renamed inside the copy), `protonish-steam-bundles.json` ->
    `rosettaish-steam-bundles.json` (copied). An old `protonish.dylib` in Steam is replaced by Install only when it is a
    Rosetta-ish build (its bytes carry "Rosetta-ish"; kept in `backups/legacy-dylib`, put back if the install fails). If
    it is Proton-ish's, Install stops with a message telling the user to remove it in Proton-ish; it is never deleted.
  - Logs: `protonish-run.log`/`protonish-wine.log` -> `rosettaish-*.log` (a new launch starts a new log; an old one
    still opens from the Prefixes page), `protonish.log` -> `rosettaish.log` and `protonish-native.log` ->
    `rosettaish-native.log` in the support folder.
  - The signing certificate "Proton-ish Local Signing" -> "Rosetta-ish Local Signing": made inside the copied keychain
    (`ForkSigning.swift`); the old certificate stays, because Proton-ish signs with it. Steam is signed again at the
    next Install, so macOS asks for its privacy permissions once more (not tested against a real Steam).
  - The fork's own temporary folders `protonish-<addon>-…`, `protonish-metalsharp`, `protonish-whisky` -> `rosettaish-…`.
- Kept on purpose, with the reason:
  - **Steam tool ids `protonish-*`** (folders in `compatibilitytools.d`, the `tools` file, `TOOL_DIR_NAME` in
    `compat.c`, the saved choices in Steam's `config.vdf`). Renaming them means edits in `SupportedRunner.swift`, the fork's
    runner files, `compat.c`, the run script and many tests, plus a rewrite of `config.vdf` while Steam is closed. The
    comment on `TOOL_DIR_NAME` says the Steam client maps Cloud path roots only for tool names containing "proton", so
    `rosettaish-*` would probably stop AutoCloud for games run with these tools (not tested). The tool's display name,
    which is what the user sees in Steam, already says Rosetta-ish.
  - **`compatdata/notproton-template`** and `.notproton-template.lock`, **`notproton-msync`**,
    **`.notproton-prefix.lock`**, `notproton-build`, `notproton-rebuild`, `protonish-recipe`, the `NOTPROTON_*` settings,
    `Protonish.*` routes, the Game Mode bundle ids `com.protonish.launcher.<id>`/`.game.<id>`, the launch option
    `PROTONISH_RECIPE_OTHER_ENGINES`, `NotProtonApp` (the Swift module). They are not shown to the user, and some are
    shared with Proton-ish or spelled inside other files: linked prefixes hold relative symlinks into
    `notproton-template`, backups hold notes about it, and git `alternates` files name it.
  - Icon file names, links, and every "X is a fork of Y" sentence with its translations. The fork's own credit is
    `Fork/ForkCredits.swift`.
- README's preamble, NOTICE's last section and this file are written by hand.

## KosmicKrisp build (`packaging/kosmickrisp`)

Highball's Wine is an Intel program under Rosetta, so it only loads x86_64 libraries, and Homebrew no longer
builds for Intel. `flake.nix` builds Mesa's KosmicKrisp driver and the Khronos Vulkan loader for
`x86_64-darwin` from nixpkgs 26.05 (the last release that supports it), with targeted overrides only (a global
zlib or libxml2 change would rebuild LLVM): Vulkan SDK pieces at `vulkan-sdk-1.4.363.0`, zlib 1.4, Mesa 26.3.2.
LLVM/Clang 21.1.8, meson and the macOS 26 SDK stay at 26.05. Three 26.05 patches (SPIRV-Headers' backport,
glslang's external-gtest, zlib's export-variable) are already in the newer sources and are dropped, and `vulkanLayers` is empty because
26.3 no longer accepts `anti-lag`; `opencl.patch` still applies (offsets and fuzz only).

```
cd packaging/kosmickrisp
nice -n 10 nix build .#mesa .#vulkan-loader --system x86_64-darwin --out-link result   # needs extra-platforms = x86_64-darwin
./package.sh "$(readlink -f result)" "$(readlink -f result-1)" out/kosmickrisp
tar -C out -cJf kosmickrisp-x86_64.tar.xz kosmickrisp   # asset of the release tagged kosmickrisp-latest
```

`package.sh` copies the loader, `libvulkan_kosmickrisp.dylib` and every non-system dylib they need, rewrites
install names to `@loader_path`, drops store rpaths, signs ad hoc, writes `kosmickrisp_icd.json` with a relative
`library_path`, and fails if a `/nix/store` path or a non-x86_64 slice is left. The driver needs no libLLVM at
run time (only `libgallium`, which is not shipped, links it); it links libxcb and four of its extension libraries.

Tested outside Steam (2026-12-12, Highball r27, a throwaway prefix, native x86_64 check and mingw Windows
checks): the loader finds the driver and reports Vulkan 1.4.363 on the Apple GPU; inside Wine a window, Win32
surface, device and 3-image swapchain work and an image is acquired. Highball's win32u honours `CX_LIBVULKAN`
only with `CX_ACTIVE_GRAPHICS_BACKEND=wined3d`; without it Wine loads its own MoltenVK. Not yet tried: a game,
DXVK on top, presenting frames.

## Whisky Wine (runtime `whisky`, added 2026-12-12)

What it is: frankea/Whisky release `v4.8.11`, asset `Libraries.tar.gz` (479,018,320 bytes, SHA-256
`3eaf9e36…b852`, GitHub's digest, re-checked on this Mac). Wine 11.19 with CrossOver 26.3's changes (WineCX commit
`9f3f644`), x86_64 only, run by Rosetta 2. Downloaded on the Status screen ("Whisky Wine"), never bundled.

Layout of the archive (`Libraries/`): `Wine/{bin,lib,share}`, `DXVK/{x64,x32}` (1.10.3), `DXMT/{x64,x32}` (0.80),
`WhiskyWineVersion.plist` (`gptkCapable`, versions). In `Wine/`: the loader is `lib/wine/x86_64-unix/wine`
(unsigned; `bin/wine`, `bin/wine64`, `bin/wineloader` are symlinks to it), `bin/wineserver` is a real file, there is
**no `i386-unix`** (new-style WoW64: 32-bit programs run through `x86_64-unix` and `i386-windows`), MoltenVK 1.4.2 is
`lib/libMoltenVK.dylib`, GStreamer plug-ins and the libraries Wine links sit in `lib/` and are found through
`@loader_path` rpaths, so no `DYLD_*` variables are needed. wine-mono and wine-gecko are in `share/wine`.
`win32u.so` has `CX_LIBVULKAN` and `CX_ACTIVE_GRAPHICS_BACKEND`; `ntdll.so` has no `ROSETTA_X87_PATH` (so no
x87sidecar) but does have `WINEMSYNC`. D3DMetal is not in the archive (`lib/external/README` says Whisky imports Apple's
GPTK itself).

How Rosetta-ish runs it:
- Runner folder `runners/whisky-4.8.11/root` = the archive's `Wine/` plus `renderers/dxvk/wine/<arch>-windows`,
  `renderers/dxmt/wine/<arch>-windows` (the archive's DXVK 1.10.3 and DXMT 0.80 DLLs, each with Wine's builtin marker
  written by `ForkAddons.markBuiltin`; DXMT's `winemetal.dll` is left out because the runner's own is identical, and its
  unix half `winemetal.so` stays in `lib/wine/x86_64-unix` as Whisky ships it) and `WhiskyWineVersion.plist`
  (`RunnerInstaller.clone(fromWhisky:)`). The loader is recognised by its SHA-256.
- Backends: Whisky's Wine has no `CX_GRAPHICS_BACKEND` handling, so the choice is made by runner variants
  (`rosettaish-whisky-dxvk`, `rosettaish-whisky-dxmt`: `src` = those folders, `dst = lib/wine`, `build = 4.8.11`, written by
  `ForkPlugins`) behind two features (`NOTPROTON_WHISKY_DXVK`, `NOTPROTON_WHISKY_DXMT`, `graphics_backends` = the backend,
  `tools = protonish-whisky-*`). The two-line hook in `compat_run.sh` turns the right one on from the Graphics dropdown's
  `CX_GRAPHICS_BACKEND`, so the launch builds `runners/whisky-4.8.11+rosettaish-whisky-dxvk@<hash>/root` (a clone with the
  DLLs laid over Wine's own `d3d11`, `d3d10core` and, for 32-bit, `dxgi`). The folders are not called `lib/dxvk` or
  `lib/dxmt` on purpose: upstream's `rosettaish-dxvk` variant (DXVK 3 for KosmicKrisp) would then land in them and
  change files nothing loads.
- The launch script's **default Rosetta path** already fits (x86_64-unix loader, `bin/wineserver`, per-game `wine.app`
  clone, prefix user `crossover` linked to `steamuser`), so the fork block only has a comment for it. The Highball
  launcher path is not used (no `highball-env`, no `runtime.env`).
- The loader is unsigned, so `RunnerPatcher` signs it like Highball's (hardened runtime, `allow-dyld-environment-variables`,
  `disable-library-validation`); the clean file is kept as `wine.notproton-orig`.
- Steam bridge: `resolve.py` found the hook sites in both ntdll files; payloads `detour2-whisky-4811.bin` (832 bytes) and
  `detour32-whisky-4811.bin` (1376 bytes) were built with `build.sh` / `build32.sh <ntdll.dll> whisky-4811` and applied
  with `apply.py` to get the patched hashes. Both caves are in zero padding (no `.npdet` section). Our `lsteamclient`
  builtins (built against Wine 11.15) replace the ones in the release, as for Highball.
- KosmicKrisp: the block that sets `CX_LIBVULKAN` for Highball also covers `whisky`. Needs `CX_ACTIVE_GRAPHICS_BACKEND=wined3d`
  as well, same as Highball.

Not done:
- **D3DMetal in a game and in a test program: not yet.** The import, the clones and the switch are built and unit-tested
  (see below), but no Apple file has been imported on this Mac yet, so no D3D11 or D3D12 program has loaded D3DMetal on
  either engine. Until the user downloads the image in the app's window, "works" is not claimed.
- **DXVK:** the archive's `DXVK/x64` has no `dxgi.dll`, so 64-bit DXVK runs with Wine's own `dxgi.dll` (DXVK logs "Adapter is
  not a DXVK adapter" and still creates its own device and presents). 32-bit DXVK (its `dxgi.dll` is there) crashes in a
  Vulkan call (`vkDestroyInstance`, exception in a Unix call) after the adapter probe, also with the DLLs copied into a
  prefix as native files, so it is not the wiring. The KosmicKrisp feature's upstream DXVK 3 variant does not apply to
  Whisky (the KosmicKrisp feature gives Whisky its Vulkan driver only).
- **x87sidecar:** the Wine has no hook for it.
- Not tried: a game, Steam, the Steam bridge inside a game, `highball`-style per-game environment, `WINEMSYNC` defaults.

Tested outside Steam (2026-12-12, throwaway prefix): `wineboot -i`, `cmd.exe /c ver` (64-bit, `AMD64`) and
`C:\windows\syswow64\cmd.exe` (32-bit, `x86`), with msync on and off, from the installed layout (patched ntdll, re-signed
loader, our lsteamclient) and from a per-game `wine.app` clone with `DYLD_INSERT_LIBRARIES` (overlay shim) set; a mingw
Vulkan check with KosmicKrisp (device and 3-image swapchain). `wineserver -k` run, prefixes deleted.

Backends tested outside Steam (2026-12-12, throwaway prefix, runner installed by the app's own code, variant and feature
chosen by the launch script's own block with `CX_GRAPHICS_BACKEND` set; not run through Steam): a mingw D3D11 program
that creates a device with a swap chain, clears and presents five frames. `+loaddll` shows: without a backend, wined3d and
`dxgi.dll`/`d3d11.dll` from Wine (feature level 9.3); `dxvk`, `d3d11.dll` loaded from the variant's marked DXVK 1.10.3
(DXVK's own log is written, device "Apple M2 Max", feature level 11.0, Present OK); `dxmt`, `winemetal.dll`, `DXGI.DLL` and
`d3d11.dll` from DXMT 0.80 (feature level 11.0, Present OK), also in 32-bit. 32-bit DXVK crashes (see above).

## D3DMetal, imported from Apple (added 2026-12-12)

Why: D3DMetal is Apple's, under Apple's Game Porting Toolkit licence, which says nothing about other Wines and grants
use "for the sole purpose of developing, testing, or evaluating video games" (2A). So Rosetta-ish bundles nothing and
downloads nothing itself: the user gets the disk image from Apple in the app and accepts the licence the image carries.

- **Window** (`D3DMetalWindow.swift`, opened from Status → "Get D3DMetal from Apple…"): a `WKWebView` on
  `https://developer.apple.com/download/all/?q=Game%20Porting%20Toolkit`. The user signs in and accepts Apple's terms there;
  the app reads nothing they type. A plain, non-persistent data store first. "Trouble signing in?" switches to Safari's
  user-agent identity (`Version/18.2 Safari/605.1.15`) and a saved session (`WKWebsiteDataStore(forIdentifier:)`, one fixed
  id, forgettable from the same menu). A response that is an attachment, a `.dmg`, or not displayable becomes a
  `WKDownload` into a temp folder, with a progress bar; "Choose a .dmg I already downloaded…" skips the browsing.
  Tried without signing in (a throwaway test, 2026-12-12): the page loads in both the plain and the Safari-identity view and
  redirects to `idmsa.apple.com` ("Sign In - Apple"). Whether sign-in, two-factor and the download finish in the embedded
  view, and which item holds D3DMetal today, can only be seen with an Apple ID, which only the user can use. **Not built**:
  Xcodes-style native sign-in (SRP against `idmsa.apple.com`), the next step if the embedded view fails; a browser
  fallback only after asking the user.
- **Import** (`D3DMetalImporter`): mounted read-only at a temp folder through `DiskImage` (`diskutil image attach` on
  macOS 26 and later, `hdiutil attach` on macOS 15, which has no `diskutil image`), a nested `.dmg` is
  looked into (two levels), the payload is `redist/lib` (or `lib`, or the image root, one folder down too) holding
  `external/{libd3dshared.dylib,D3DMetal.framework}` and `wine/x86_64-windows/{d3d11,d3d12,dxgi}.dll`. Those DLLs must be
  Wine builtins (marker at 0x40), and both Apple libraries must satisfy `identifier "<id>" and anchor apple` for every
  architecture (`SecStaticCodeCheckValidity`, ids `com.apple.libd3dshared` and `com.apple.D3DMetal`). That rule was
  checked against the real Apple-signed files Highball installed (read only, 2026-12-12): both pass, they carry
  `Authority=Software Signing`, Apple Code Signing Certification Authority, Apple Root CA, and **`TeamIdentifier=not set`**,
  so a team-id rule would have refused genuine files. Apple's licence text (`License.rtf` or similar from the image) is shown
  and the user must accept in the app before anything is copied; then `ditto --noqtn` into `addons/d3dmetal`
  (`external/`, `wine/x86_64-windows/`, the licence, `source.json` with image name, SHA-256, version, date), checked again on
  the copy, swapped in as a whole, image detached.
- **Whisky** (`D3DMetalStore.stageWhisky`): `renderers/d3dmetal/{wine,external}` in the runner, made by APFS clones
  (`cp -c -R`): the DLLs, one clone of `libd3dshared.dylib` per DLL name in `wine/x86_64-unix/<name>.so` (what Whisky's own
  deploy makes as symlinks; clones because a variant copies regular files only), and `external` with the framework's links.
  Done after an import and whenever the Whisky runner is installed. Variant `rosettaish-whisky-d3dmetal` (`dst = lib/wine`,
  `build = 4.8.11`), feature `NOTPROTON_WHISKY_D3DMETAL` switched on by `CX_GRAPHICS_BACKEND=d3dmetal`; the fork block adds
  `CX_APPLEGPTK_LIBD3DSHARED_PATH`, `CX_D3DMETALPATH` and the `DYLD_FALLBACK_*` paths to the clone's `external`.
  **Untested with real files**: whether `libd3dshared.dylib` loaded as four separate clones (not one image through links)
  and finding the framework through the fallback paths works is exactly what the first real test must show. If it does not,
  the fix is to link the four names to one file in the variant runner after it is built.
- **Highball** (`D3DMetalStore.stageHighball`, `Fork/HighballD3DMetal.swift`): a clone as the engine's own
  `renderers/d3dmetal`, and only when its major version is the one the engine's `d3dmetal-tsshim` was written for
  (`highballMajor`: the `d3dmetal` component in the engine's manifest, which is 4 for r26 and r28, else the engine's own
  copy, else `D3DMetalReleases.highballDefaultMajor`, 3). The engine gets the newest import of that major from
  `addons/d3dmetal-versions`; the version picked in the window (`addons/d3dmetal`) is only Whisky's. Without a fitting
  import, Status says what to import. A copy Highball
  put there itself (no `source.json`) is never replaced. `HighballD3DMetal.shareAll` is the one path for an import, a
  switch and an engine set up later, and writes Steam's renderer list at its end. [Claude Opus 5.6, 2026-12-23] Since
  2026-12-23 the engine download carries no D3DMetal of its own (see "Highball engines without D3DMetal" below), so the
  import is the only source. The import window showed Apple's licence and got the user's yes, so after the clone is in,
  `highball-env accept --engine <id>` records that acceptance on the engine (the licence is what makes Highball serve
  D3DMetal); a copy of the wrong major leaves the engine unaccepted. Highball's own layout uses links to the shared
  library inside the engine; that is kept. An engine installed before 2026-12-23 keeps its own `frameworks/renderer/d3dmetal`
  and its acceptance as they were; the "Enable D3DMetal…" menu item is hidden now (`HighballD3DMetal.offersEnable`).

### Highball engines without D3DMetal (added 2026-12-23)

Highball's `runtime` component is Sikarugir's Template archive, which holds Apple's D3DMetal under
`Contents/Frameworks/renderer/d3dmetal` (and `apple_gptk`, a link to it). `highball-env install` now downloads and checks
that archive as before, then copies it, entry by entry, without those entries (`HighballEnvCore/D3DMetalFilter.swift`:
`tar -cf out.tar --exclude … @archive`) and has HighballKit install from the copy. HighballKit's own unpacking has no exclude
hook (`EngineStore.extract` runs a fixed `tar -xf`), which is why the copy comes first. The excluded entries are never
written to disk; the copy is a temporary file, deleted at the end, and a copy that still holds an entry named like D3DMetal
stops the install. The engine's `manifest.json` is written back with Highball's own url and checksum for that component, so
it looks like any other engine. The full archive in Highball's shared `downloads` folder (which holds D3DMetal compressed) is
deleted when this install fetched it, and left alone when it was there before (the Highball app's own cache).
Checked on the real Template 1.0.11: 1033 of 1074 entries copied, every regular file and link byte for byte the same as a
normal unpack, only `renderer/d3dmetal` and `renderer/apple_gptk` missing. The whole archive is still downloaded.
The `d3dmetal-tsshim` component stays: it is MIT code of Highball's that sits in front of D3DMetal's `d3d12.dll`, so it is
what the user's own copy runs behind.
r26 and r28 also pin D3DMetal 4 as a component of its own (`d3dmetal`). It holds nothing else, so it is neither downloaded
nor unpacked (`D3DMetalFilter.isD3DMetal`); the engine's `manifest.json` still lists it. The app only offers r29 for
download today. [Claude Opus 5.6, 2026-12-23]
- CrossOver's `lib/apple_gptk*/external` copies belong to CodeWeavers and are never copied into other engines.

## CrossOver's CrossArchitecture (flavor `crossarch`, added 2026-12-12)

What it is: Apple's x86-to-arm64 translator (`com.apple.CrossArchitecture`, arm64e, no team id) that CrossOver
Preview 27.0.0.41428 ships in `lib/apple_crossarchitecture` (`external/CrossArchitecture.framework`,
`wine/aarch64-unix/libcrossarchitecture.so`, `wine/aarch64-windows/libcrossarchitecture.dll`). CrossOver offers
it as a bottle's "x86 emulator" (Auto, CrossArchitecture, FEX).

How CrossOver turns it on. Learned by reading which names appear in CrossOver's files and the user's own
bottles. Nothing was decompiled or disassembled, and no CrossOver code or text is copied here. Only the interface
facts needed to switch it are recorded:
- Confirmed: the bottle setting is the environment variable `CX_X86_EMULATOR` (values `crossarch` and `fex`;
  unset means Auto), stored in `cxbottle.conf`'s `[EnvironmentVariables]` like `CX_GRAPHICS_BACKEND`. No bottle on
  this Mac sets it (all Auto).
- Confirmed: CrossOver's Wine (41428's `cxcompatdb.so`) reads that variable and, for `crossarch`, loads
  `lib/apple_crossarchitecture/wine/aarch64-windows/libcrossarchitecture.dll` in place of `xtajit64.dll`. An arm64
  bottle's registry names `xtajit64.dll` (amd64) and `xtajit.dll` (x86) under `Software\Microsoft\Wow64`.
- Guessed, not checked: what Auto picks; whether 32-bit x86 code also goes to CrossArchitecture (only the 64-bit
  DLL is redirected, as far as the names show); its minimum macOS (its framework is
  built for macOS 27, so it is listed from there on).
- The 41073 runner's Wine doesn't know the variable, so older builds ignore it.

How Rosetta-ish runs it:
- Every CrossOver build with a FEX tool also serves a twin (`CompatTool.crossArchTool` in `ForkRunners.swift`):
  `protonish-crossarch-41428`, "CrossOver 2026 12 11-ARM64 - CrossArchitecture", flavor `crossarch`, same build,
  arm64 Wine and arm64 prefix as FEX, sharing FEX's `aarch64-unix` prefix template. `SupportedRunners.tools(...)`
  shows it only when the clone holds `libcrossarchitecture.dll` (`CrossArch.builds`), and only from macOS 27 on.
- The run script (fork block) exports `CX_X86_EMULATOR=crossarch` for the crossarch tool and `fex` for the FEX tool
  on a CrossOver runner that has the translator, so "Auto" can't swap emulators under a tool's name; the tool wins
  over a launch option. A crossarch tool whose runner has no translator stops with an alert.
- The dylib treats `crossarch` as arm64 wherever it compared with `"fex"` (`is_arm64_flavor`): the Steam panel's
  FEX settings, the `defaults-fex` file and arm64 variants.
- Copyright: Rosetta-ish copies no CrossOver or Apple file or code into its repo, payload or releases. The
  translator is used in place, from the user's own CrossOver, through the local clone in `runners/` that
  Rosetta-ish already makes of all of CrossOver (D3DMetal included) on the user's Mac.
- Terms (each user's to follow): CodeWeavers' CrossOver EULA (https://www.codeweavers.com/crossover/eula, linked
  on the CrossOver panel) allows one person at a time to run it and forbids decompiling, reverse engineering,
  disassembling, distributing it or making derivative works. Apple ships no licence with CrossArchitecture
  (no file in the framework, nothing in CrossOver's licence or third-party list) and no public terms page was
  found on 2026-12-12, so the app links none; it comes to the user under CrossOver's licence. Whether running
  CrossOver's components from a Steam compatibility tool fits that licence is not settled; it is the same
  question for every CrossOver tool here.
- Signatures (changed 2026-12-12, the user's choice): CrossOver's arm64 loader is signed by CodeWeavers
  (Developer ID) with Apple's cross-architecture-support entitlement through an `embedded.provisionprofile`. It
  ships with no Info.plist and its signature binds none ("Info.plist=not bound"); its only sealed file is the
  profile. Upstream's `install_game_runner` removed the copy's `_CodeSignature` and added Info.plist and
  Resources. Now, for a loader `np_sealed_loader` accepts (signed, not ad-hoc, no bound Info.plist, valid), the
  per-game copy keeps `_CodeSignature` and gets only an Info.plist (`np_seal_plist`): Game Mode
  (`LSSupportsGameMode`), `LSUIElement`, and the game's name as a plain `CFBundleDisplayName` (lsappinfo showed
  it names the running app without InfoPlist.strings). `codesign -v --strict` still passes on such a copy, and
  the loader still starts. No Resources: they are sealed, so the icon comes from Wine, which sets the Dock icon
  from the game's exe (`set_app_icon` in winemac.drv) once a window opens. Copies made earlier, without
  `_CodeSignature`, are made again. Ad-hoc and unsigned loaders (and CrossOver's x86_64 side, which has no
  wine.app) keep upstream's path. Not tested in Steam or a game: the Dock name and icon, Game Mode turning on,
  and `NOTPROTON_GAME_MODE=0`, which sets a resource value on the bundle that might count against `--strict`.

### The game's name for a running game (added 2026-12-23)

Why: without an `Info.plist` beside it, CrossOver's loaders show CodeWeavers' own name "CrossOver-Hosted Application"
(it is the `CFBundleName` compiled into the `wine` binaries, "CrossOver Hack 10913"), and a Highball engine's loader shows
"wine". macOS names a running app from two keys: `CFBundleDisplayName` is what the Dock, Cmd-Tab and Activity Monitor
show (read back with `lsappinfo` on a stand-in app: its name was the display name), and `CFBundleName` is the menu bar title
and the "Hide …" and "Quit …" items (documented behaviour, and what Chrome and VS Code rely on; not photographed here).
So the game's `compat_run.sh` runner plist has `CFBundleDisplayName` = the game and `CFBundleName` = the game plus
`np_wine_sign` (a space and a wine glass; the one place to change it, with the alternatives in the comment above it).
The sign is in the runner plist and in the bundle that hosts Wine itself (a Highball engine, or the user's own
WINEDLLPATH); the tile that opens the game keeps the plain name.
What macOS does not allow: the Dock and Activity Monitor take the same key, so "Dock: the game alone" and "Activity
Monitor: the game and CrossOver" cannot both hold; the Dock won. The helper processes (`wineserver`, `services.exe`, the
preloader) and `ps` keep the executable's name, and tool windows (winecfg, installers) that run from the plain runner
have no per-game copy and keep the engine's own name. `np_seal_plist` now checks `codesign -v --strict`; `launchercheck`
runs it on a copy of CodeWeavers' real loader with a game's real plist, the sign included, and it passes.
Not tested in Steam or a game: the Dock name and the menu bar title of a real game process, for any engine.

Not yet done: plugins with no `compatible_with` apply to `rosetta` and `fex` only (`conf.c` fallback and the panel's
`cw`), so they skip crossarch tools, as they skip aarchx ones. Nothing has been run in Steam or a game.

## Sharing identical files (added 2026-12-12)

Troubleshooting → Disk space → **Check** counts, **Share** shares identical files in the installed Wine engines and
add-ons. After an engine, add-on or D3DMetal install, update or
reinstall (`CloneDedup.offer(after:)`, hooked in `SystemStatus.perform`), the app asks "Share identical Wine files?";
"Not Now" changes nothing. Nothing is shared in the background.

`CloneDedup.appRoots`, in keeper order: read-only sources first (each CrossOver app found by `CrossOverSource.discover`,
Highball's `engines/*`), then `addons/`, `runners/*`, `bridge/`. Read-only means cloned from, never replaced: those belong
to CodeWeavers and Highball and may hold the user's own edits. Installed Wine files only: prefixes, prefix templates and
CrossOver's bottles are not looked at (the user's call, 2026-12-12).

- Finding duplicates, cheapest first: volume and size from metadata; SHA-256 of the first and last 16 KiB (files of
  32 KiB or less are hashed whole); full SHA-256 only for what still matches. Files that share an APFS clone ID are read
  once. Nothing is compared pairwise across the set. Under 4 KiB, symlinks, hard-linked, compressed or locked files and
  template builds in progress (`*.building.*`) are left alone.
- Same-named files (same last three path parts) in two roots with other bytes are never shared and are counted and
  logged (some 50): another engine version, or a file the user changed.
- Each duplicate: checked unchanged since the scan (inode, size, ctime; no second byte compare), then `clonefile` of
  the keeper to `.<name>.rosettaish-dedup-<pid>` beside it, the target's own xattrs, ACL, mode, flags and times put on it
  (`copyfile` `COPYFILE_STAT|XATTR|ACL`, after clearing what came from the keeper), `renamex_np(RENAME_SWAP)`, a check that
  the old file was not written meanwhile (else swapped back), and the old file deleted. A new inode takes the name, so
  nothing is written in place and a signed Mach-O stays valid.
- Why clones, never hardlinks or symlinks: a hardlink is one file, so `codesign -f`, the ntdll patcher, an update or Wine
  writing through one name would change every copy. A clone shares blocks until written, then only that copy changes; an
  engine update (in place, atomic replace, truncate, delete, or a whole new tree) cannot reach another engine's copy.
  `CloneDedupTests.updatingOneEngineLeavesOthersAlone` checks that byte for byte.
- Runs under `DeploymentContent.acquireInstallationLock()`, refuses while any `wineserver` or a program inside a writable
  root runs (`ps`, rechecked every 2 s while sharing), skips files a process holds open (libproc), skips a writable root
  on a volume without clones. Leftover temporaries from an interrupted run are deleted at the next Share.
- Installs already clone (`FileManager.copyItem` and `cp -c` everywhere big trees are copied), so no install path changed.
  What still makes full copies: archives unpacked by MetalSharp/Whisky installs. Share covers those after the fact.
- Existing hardlink left as it was: the per-game Game Mode loader (`ln "$WINELOADER" "$loader_macos/wine"` in
  `compat_run.sh`) is a hardlink to the runner's loader. Nothing writes to it today; if something ever signs or patches
  that loader in place, it would change the runner's copy too. A `cp -c` there would be the clone-safe form.
