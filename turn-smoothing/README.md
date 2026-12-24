# Turn smoothing (experimental)

Turn-only asynchronous reprojection for games run through Rosetta-ish.
While a game draws at a low, steady frame rate, camera turns are shown at the display's
refresh rate: on every refresh the newest game frame is rotated by the mouse turn it has
not drawn yet. A pure rotation needs no depth, so it is exact for turning; walking,
strafing and moving objects are not warped.

Not wired into Rosetta-ish yet: nothing loads it unless you inject it yourself.

## How it works

- `turn_smoothing.m` is a dylib (arm64 and x86_64) injected into the game process. It does
  nothing unless it is turned on for the game and the game folder has no Easy Anti-Cheat
  or BattlEye files (see "Which games it runs for").
- It hooks the Metal command buffer's `presentDrawable:` and `commit`, below D3DMetal,
  DXMT and DXVK/MoltenVK, and copies each presented frame inside the game's own command
  buffer.
- It draws the rotated copy into its own `CAMetalLayer`, placed over the game's layer and
  paced by `CADisplayLink`. Mouse moves come from an AppKit local event monitor, so it
  needs no Input Monitoring permission.
- It learns the mouse gain (degrees per count, both axes), the horizontal field of view
  and the input-to-present latency from how the picture moves. Nothing has to be typed in.
- When the mouse moves but the picture does not (a cursor menu, a map), it stops warping
  for 300 ms.
- When no new game frame has come for half a second, its layer hides and the game's own
  picture shows. It comes back with the next frames.
- Learning, history and the HUD mask work on one frame at a time. Frames that come meanwhile
  are shown, but skipped for that work, so the HUD mask can be a few frames old in a very
  fast game.

Edges the turn reveals:

1. **Stretched edge pixels**, slightly blurred. Always on, as the last fallback.
2. **Crop margin**, 0 to 10% (default 3%), scaled back up in the same pass. Raising the
   game's own field of view by the same amount keeps the margin full of real pixels.
3. **History fill**: each game frame is written into a panorama at 6 px/degree, placed by
   the camera direction it was drawn at. Areas seen in the last 250 ms fill revealed
   edges, fading into the stretched edge from 150 ms on.

## Which games it runs for

`game_policy.c` answers "may turn smoothing run for this game?". Until the answer is yes, nothing
is hooked, no layer is added and the mouse is not watched. In this order:

1. The game's own setting, by Steam app id, else the global default, which is off.
2. The game folder from Steam, and the running program's folder when that is somewhere else,
   are searched for Easy Anti-Cheat and BattlEye files. If any are found, turn smoothing
   stays off.
3. If part of either could not be seen, the answer is "unknown" and turn smoothing stays off.
4. An override, set per game, lifts 2 and 3. It does not switch turn smoothing on by itself.

The check only turns our own feature off. It hides nothing from an anti-cheat and changes
nothing in the game.

**This is for single-player games. In online games it can get you banned:**

- **The library is in the game's process before the answer is there.** It is loaded when the
  process starts, checks the folders, and hooks nothing until the answer is yes. After a no
  it stays loaded and does nothing. An anti-cheat could still notice that it is loaded.
- **"No Easy Anti-Cheat or BattlEye files" does not mean "allowed online".** Other
  anti-cheats are not looked for, and VAC, Valve's own, is one of them: do not turn this on
  by hand for a VAC game that you play online.
- **The override risks a ban.** It loads hooks into a game whose anti-cheat was found, or
  could not be ruled out. The ban may cover the account and other games on it.

### Settings format

Environment variables, because that is how the launch script already hands settings to a
game. For the app to write later:

| Variable | Format | Meaning |
| --- | --- | --- |
| `ROSETTAISH_TURNSMOOTHING` | `1` | global default on; anything else, or unset, is off |
| `ROSETTAISH_TURNSMOOTHING_GAMES` | `220=1,400=0` | per game, `appid=1` on or `appid=0` off; beats the default |
| `ROSETTAISH_TURNSMOOTHING_ANTICHEAT_OVERRIDE` | `220,400` | app ids whose folder check is ignored; there is no "all" |

- Spaces around entries are allowed. The last entry for a game wins. A value other than `1`
  counts as off. Entries that aren't an app id are skipped.
- The app id comes from `STEAM_COMPAT_APP_ID`, else `SteamAppId`, else the last part of
  `STEAM_COMPAT_DATA_PATH`, like in `compat_run.sh`. Without one, only the global default
  applies and there is no override.
- The game folder is `STEAM_COMPAT_INSTALL_PATH`. Without one the answer is "unknown". That
  may be the case for non-Steam shortcuts.
- As a Steam launch option, prefix the name with `NOTPROTON_ENV_`: the launch script passes
  only those to every kind of runner, for example
  `NOTPROTON_ENV_ROSETTAISH_TURNSMOOTHING=1 %command%`. This was read from the script, not tried.

The library logs one line per answer, and `turn_smoothing_policy()` returns the same text:

```text
turn_smoothing: app 123456: off [off-anticheat] Easy Anti-Cheat found (Game/EasyAntiCheat)
```

The word in brackets is stable, for a settings page: `off-default`, `off-game`, `checking`
(folder check still running, so off), `off-anticheat`, `off-unknown`, `on`, `on-override`.
Only paths inside the game folder are logged.

### The folder check

- Names, ignoring upper and lower case: anything containing `EasyAntiCheat` or `BattlEye`;
  `start_protected_game.exe`, `eac_server64.dll`, `EACLauncher.exe`, `*_EAC.exe`,
  `*_EAC_EOS.exe`; `BEService*.exe`, `BEClient*.dll`, `BELauncher.*`, `BEDaisy.sys`,
  `*_BE.exe`.
- It goes folder by folder from the top and stops at the first match.
- A game started through another launcher can sit outside the folder Steam names. So the
  running program's folder is searched the same way, unless it is inside the game folder. Of
  the folders above it, only the names are read: 4 levels up at most, and never above the
  program's drive.
- Under Wine the program comes from the command line that Wine starts the process with, and
  the drive letters from `WINEPREFIX`. If no `.exe` can be found that way, the answer is
  "unknown". A launcher that starts a program under a made-up command line, naming another
  real `.exe`, would mislead this.
- "Unknown": a folder or a part of it can't be read, a link leads to a folder outside it,
  more than 200,000 entries, more than 24 folders deep, or longer than 20 seconds.
- Links are never followed. Links to places inside the game folder, broken links and link
  loops are harmless.
- It runs on its own low-priority thread, so the game's frames don't wait for it. The warp
  joins in once the answer is yes. A folder that never answers keeps turn smoothing off.
- Every process of a game loads the library, so each one runs its own check.

## Keeping the HUD still

The world turns, the HUD should not. Two methods, picked per frame; no trained model.

1. **Pre-HUD copy (exact)**, `hud_passes.m`. Wraps the Metal calls that show how the
   final picture is built: render passes (target, load action, draw calls, fragment
   textures), blits into the drawable, and the present. It finds the final image (the
   drawable, or the texture blitted into it) and the last pass that overwrites it (the
   last scene step). Passes after that one, which load the picture and draw over it, are
   taken as the HUD. Once that structure holds for 3 frames in a row, the next frame's
   image is copied just before its first HUD pass. The warp turns that copy and lays the
   newest frame's HUD on top, unmoved. The mask is wherever the final frame differs from
   the copy. Render passes are never split: a HUD drawn in the same pass as the last
   scene step gives "no boundary found", and method 2 takes over. So does a final copy
   made by a shader (scaling or tone mapping), since its colours and size differ.
2. **Vision mask (fallback)**, `hud_vision.m`. Four times a second, two consecutive
   frames go to `VNGenerateOpticalFlowRequest` at 640x360. While the camera turns, each
   cell's flow is compared with the flow the turn predicts:
   - stays put: HUD;
   - moves as predicted: world;
   - moves otherwise, in the same place again and again: HUD that moves on its own.

   Evidence builds up and fades slowly. While the camera is still, `VNRecognizeTextRequest`
   adds HUD text. Updates are skipped during the menu hold, or when over half the picture
   ignores the turn. The world behind the HUD was never drawn: it is filled from the
   history panorama when young, else from the nearest unmasked pixels, as at the edges.
   Under Rosetta (x86_64) the network flow (revision 2) fails, so revision 1 is used.

### The crosshair

The crosshair stays exactly where the game drew it, with either HUD method and with none.
`crosshair.m` finds it by itself, because method 1 misses a crosshair drawn in the scene's
pass, and optical flow smooths over thin lines.

- A window around the middle, a quarter of the picture's height, is compared at full
  resolution with up to eight earlier pictures between which the world moved. A pixel is
  crosshair when what was there before is still there and is not where the turn would have
  carried it. Flat areas and lines along the turn, such as a horizon, fit both and are left
  to the world.
- The turn is measured from the picture itself, so the crosshair is learned while the camera
  still is. Nothing is turned before both are ready.
- Its pixels are shown at their own place. They are cut out of the turned world, the hole is
  filled from the pixels beside it, and they are left out of the history panorama. The world
  right next to them turns.
- A crosshair that changes is found again within a few frames, see "Measured".
- **Weapons and characters** that reach the window's edge, or fill over 15% of it, are left
  to the world, as before: holding only the part inside the window would tear them.
  A slow turn finds a weapon only in pieces, so its place is remembered for some seconds.
- **A weapon close to the crosshair** becomes one shape with it. The crosshair is taken back
  out, because it is mirrored through the middle of the picture and a weapon isn't. This works
  from a gap of 1 px on, and mostly when the weapon covers an arm. In front of a weapon that
  covers the whole middle it is not reliable: a dot on a busy one still moved with the world,
  and up to 0.25% of the window around it was held by mistake.
- A shape that isn't mirrored through the middle is held only after about 60 game frames.
- **Anything smaller that stays put in the window** is held like a crosshair: a floating
  sight, a hit marker, a small text. An iron sight joined to a weapon counts as the weapon.
- **A scope's lines** that run across the whole picture reach the window's edge too, so they
  still move with the world.

`ROSETTAISH_TURNSMOOTHING_LOG_PASSES=1` logs each frame's passes, `only` does so without the
warp. Both hook the game, so both need turn smoothing to be allowed for it. The passes are logged
again whenever the structure changes, and every 300 frames. The log gives pass count,
targets and sizes, load actions, draw counts and inputs, the final image, and whether a
HUD boundary was found. It is for checking, game by game, how many games draw their HUD in
a separate pass.

Ideas from [xPoiler's FrameWarp](https://github.com/xPoiler/Reshade-Asynchronous-Reprojection)
(GPL-3.0), taken from its README and docs only, no code: learning the
camera's answer to the mouse from picture motion, a lower-resolution memory of seen
scenery, and edge pixels as the fallback.

## Settings (environment)

| Variable | Default | Meaning |
| --- | --- | --- |
| `ROSETTAISH_TURNSMOOTHING`, `_GAMES`, `_ANTICHEAT_OVERRIDE` | off | see "Which games it runs for" |
| `ROSETTAISH_TURNSMOOTHING_CROP` | 3 | crop margin in percent, 0 to 10 |
| `ROSETTAISH_TURNSMOOTHING_HISTORY` | 1 | history fill on (1) or off (0) |
| `ROSETTAISH_TURNSMOOTHING_TINT` | 0 | debug: red = stretched edge, green = history |
| `ROSETTAISH_TURNSMOOTHING_HFOV` | learned | fixed horizontal field of view, degrees |
| `ROSETTAISH_TURNSMOOTHING_GAIN_X`, `_GAIN_Y` | learned | fixed degrees per mouse count |
| `ROSETTAISH_TURNSMOOTHING_LATENCY_MS` | learned | fixed input-to-present latency |
| `ROSETTAISH_TURNSMOOTHING_LOG` | 1 | stats on stderr every 2 s |
| `ROSETTAISH_TURNSMOOTHING_DEBUG` | none | start of a file path for learning data; each process creates its own new `<path>.<pid>` |
| `ROSETTAISH_TURNSMOOTHING_HUD` | auto | `auto` (pre-HUD copy, else Vision), `vision` (Vision only), `off` |
| `ROSETTAISH_TURNSMOOTHING_CROSSHAIR` | 1 | `0` lets the crosshair turn with the world |
| `ROSETTAISH_TURNSMOOTHING_LOG_PASSES` | 0 | `1` logs the render passes, `only` does so without the warp |
| `ROSETTAISH_TURNSMOOTHING_VISION_COMPARE` | 0 | `1` runs Vision even where the pre-HUD copy works, and compares the masks |
| `ROSETTAISH_TURNSMOOTHING_VISION_BENCH` | 0 | `1` times optical flow per compute device and text recognition, once |
| `ROSETTAISH_TURNSMOOTHING_VISION_DEVICE` | auto | `gpu`, `cpu` or `ane` instead of Vision's own pick |
| `ROSETTAISH_TURNSMOOTHING_VISION_SIZE` | 640x360 | picture size for optical flow |
| `ROSETTAISH_TURNSMOOTHING_VISION_ACCURACY` | medium | `low`, `medium` or `high` |
| `ROSETTAISH_TURNSMOOTHING_VISION_INTERVAL_MS` | 250 | time between Vision updates |

## Test app

```bash
make turn-smoothing-demo
```

This builds the dylib and `out/turn-smoothing-demo`, a stand-in game drawing a skybox-like
world at 30 fps. It then runs a 28-second script with the warp injected: posted mouse
moves, quick 45° flicks in each edge mode, and a menu phase where the mouse moves but the
camera does not. It prints learned and true values and writes warp and true-picture
snapshots to `out/turn-smoothing-snapshots/`. It opens a window, so it needs an unlocked,
awake display: with the session locked, macOS turns the display off about 30 s after
waking it, and display links stop.

The stand-in game has a HUD (crosshair, a round minimap turning with the camera, text
changing every second, a see-through panel with a solid health bar). `--hud` sets how it
is drawn: `separate` (default, its own final pass), `shared` (in the scene's pass),
`offscreen` (both into a texture blitted to the screen), or `none`. At 25 s the script
scores the exact and Vision masks against a ground-truth HUD mask. `make turn-smoothing-demo`
draws it in its own pass and runs Vision alongside. To see the Vision fallback do the
warp, run the demo with `--hud shared`, injected the same way. `--draws N` adds N
empty draws per frame, to time the draw-call hooks.

```bash
make turn-smoothing-check
```

This checks the per-game switch, the folder check and the crosshair on arm64 and x86_64,
without a window, so it also works with the display asleep. It takes a few minutes, uses about 0.5 GB of memory, and
stops itself above 2 GB. Don't run several copies at once. It makes stand-in game folders (clean, Easy
Anti-Cheat, BattlEye, odd upper and lower case, unreadable, link loop, too many files). It
then starts copies of the test app with the library loaded, draws 30 frames and looks for
hooked methods, warp layers and mouse monitors: none may exist for an "off" game, and all
three must for an "on" game. One copy also goes through slow processing, size changes, a game
that stops presenting, and new layers in place of freed ones.

Another copy checks the crosshair (`tests/crosshair_check.m`): a stand-in game draws it in
the scene's pass, turns its camera, and the library's turned picture is compared pixel by
pixel with what it must be. It covers lines of 1, 2 and 3 pixels, a dot, an outline, a
see-through one, a circle, smooth edges and none, over a detailed and a plain world, in every
HUD mode, while the crosshair changes, and with a weapon 1 px or more away. With the detector off, the same comparison must fail.

Run by hand, the test app needs `STEAM_COMPAT_INSTALL_PATH` set to a folder without
anti-cheat files, or turn smoothing stays off. `--fps`, `--hfov`, `--gain` and `--latency` set the
stand-in game. Click to capture the mouse, Esc frees it. Keys: `w` warp on/off, `h` history,
`t` tint (blue = HUD mask, yellow = filled HUD hole), `[` `]` crop, `m` menu mode,
`u` HUD drawing mode, `q` quit.

## Measured (M2 Max, 2560x1440 game, 120 Hz display, 2026-12-22)

| What | Result |
| --- | --- |
| Warp rate | 119-120 Hz while the game draws 27-28 fps |
| Warp GPU time per refresh | 0.15-0.20 ms average, 0.3-1.1 ms worst |
| Copy of each game frame | +0.16 ms of GPU in the game's command buffer |
| Learning and history per game frame | 0.07-0.14 ms GPU; 0.5-3 ms CPU on a background queue, spikes to 12 ms |
| Learned gain | 0.0592-0.0599 deg/count horizontal, 0.0601-0.0616 vertical (true 0.0600) |
| Learned field of view | 90-91° (true 90°) |
| Learned latency | 6-7 ms (true 6.3-6.5 ms) |
| Other game settings (70°, 0.1 deg/count, 20 fps, 20 ms work) | gain 0.0979 / 0.1034, field of view 72°, latency 26 ms (true 23.7 ms) |
| Menu detection | 0 false holds while turning; holds during the menu phase |
| x86_64 slice under Rosetta | same results |

Folder check (2026-12-23): at most 22 ms for ordinary game folders of up to 5,745
entries, 0.6 s for 123,435 entries, both with a warm disk cache. With a very large folder the
test app's first frame still came after 70 ms, and it drew about 690 frames before the
answer was there.

HUD (same machine, with other work running, so times vary between runs):

| What | Result |
| --- | --- |
| HUD in its own pass, or offscreen + blit | boundary found, pre-HUD copy armed after 3 frames, exact mask used |
| HUD in the scene's pass | "no boundary found", Vision mask used |
| Exact mask vs ground truth | IoU 0.99 (precision 0.99, recall 1.00) |
| Vision mask vs ground truth (arm64) | IoU 0.54-0.58, precision 0.93-0.98, recall 0.55-0.61 |
| ... per element | minimap 96-99%, text 12-74%, panel 22-33% (its solid bar), crosshair 0% |
| Vision mask vs exact mask | IoU 0.53-0.58 (the agreement that stands in for training data) |
| Vision mask vs ground truth (x86_64, flow revision 1) | IoU 0.37, precision 0.83, recall 0.40 |
| Optical flow per update (arm64, revision 2) | 34-58 ms wall, 10-24 ms CPU on the calling thread, about 6.4 ms GPU |
| ... same call repeated in a loop (bench) | 20-35 ms wall, 3-6 ms CPU, 2.4-5.6 ms GPU |
| ... x86_64, revision 1 | 20 ms wall, 1.8 ms GPU |
| Text recognition (fast, 1280x720) | 25-58 ms wall, 20-60 ms CPU, once a second at most while still |
| Exact mask, downscales and comparison per game frame | about +0.25 ms GPU |
| Warp GPU per refresh with the HUD laid on top | 0.25-0.35 ms average |
| Draw-call hooks | 5,000 extra draws: 0.185 ms encode CPU without the library, 0.213 ms with it (about 6 ns a draw) |

Crosshair (2026-12-24, 2560x1440, no window, the same numbers on arm64 and x86_64):

| What | Result |
| --- | --- |
| Crosshair found, every kind and both worlds | 100% of its pixels, in the first turned picture and 30 frames later |
| Moved, with the turned picture 25 px away | 0 px, and every pixel exactly as the game drew it |
| ... with the detector off | moves the full 27 px, for every kind |
| World wrongly held still | 0% of the window; at most 0.01% with smooth edges (faint edge pixels) |
| A second crosshair in the turned world | none; with the detector off, most of its pixels |
| Error of the world within 12 px of it | 1 to 3 of 255; up to 5.5 with the HUD masks |
| It grows or shrinks by 12 px | right again (over 90% of its pixels) after 4 frames, 7 at worst (a line along the turn) |
| It changes colour / disappears | 1 frame / 3 frames |
| Film grain, view 40° up, slow turning | 100% found, 0 px moved |
| 1920x1080, 3440x1440, 3840x2160 (arm64) | all of these checks pass |
| Floating iron sight / weapon reaching the window's edge | held still / turned with the world |
| Weapon 1, 2 or 5 px from the crosshair, or over one arm (smooth) | crosshair 100% found, 0 px moved; under 0.05% of the window held by mistake |
| GPU per game frame | about +0.17 ms (0.13-0.17 ms before, 0.30-0.34 ms with it), nearly all of it the search through earlier pictures |
| CPU per game frame, background queue | +0.1 to +0.8 ms |
| GPU per refresh | no clear difference (0.18-0.39 ms, varies more between runs) |

Vision offers only the GPU for optical flow here (no Neural Engine choice). The automatic
pick was slower than forcing the GPU in the bench (31-36 ms vs 20-23 ms), but the same in
real updates. Input size (640x360, 448x320, 224x160) did not change the cost: a sample
showed the time in Vision's own picture conversion (VideoToolbox pixel transfers), not
the network. Neural Engine time, if any, is not counted anywhere.

## Not done or not tested

- Not tried in Wine or Steam, or with any real game. Only the stand-in test app ran.
- Metal 4 presentation (`MTL4CommandQueue`, D3DMetal 4) and drawables presented
  directly with `-present` are not captured. The overlay shim's Metal 3 bridge may cover
  D3DMetal 4. Untested.
- HUD, exact method: the world seen through a see-through panel is shown unturned
  (the panel's whole area is in the mask). Scene steps drawn with a "load" pass after
  the last full overwrite (transparent objects, for example) would count as HUD.
  Render passes on a second queue, compute passes and textures reached only through
  argument buffers are not followed.
- Crosshair: only tested with the stand-in game, whose world turns but has no depth. Not
  tested: walking, moving objects behind it, motion blur, temporal anti-aliasing, HDR, and
  one that sways. A crosshair away from the middle of the picture is not looked for. One in
  nearly the world's own colour can't be told from it, but then a mistake hardly shows either.
- HUD, Vision method: thin lines are never found, because flow smooths over them (the
  crosshair has its own detector). See-through panels read as world. Text depends on being still long enough for
  text recognition. It needs a few seconds of turning to learn. Where the mask misses,
  that part of the HUD moves with the world, or shows twice. A mask cell is 8 px at
  2560 wide, so HUD edges are soft.
- Under Rosetta, Vision's network optical flow fails; the older flow is weaker (IoU 0.37).
- Absolute pitch starts at 0 when the warp starts. A game that starts looking far up or
  down skews the history panorama and the pitch correction.
- Learning needs a few seconds of turning, during which nothing is warped.
- **Condition for wiring it into the app:** the launch script must not load the library at
  all into a game that is refused, nor into Wine's helper processes. So the same rules
  (`game_policy.c`) have to be answered before the launch. The check inside the library then
  stays as a second barrier.
- Not wired into Rosetta-ish: no settings page, and the launch script does not load it. The
  per-game switch was only tested with stand-in folders and the test app. Neither the
  variables, the app id nor the program's command line have been seen in a real Wine process;
  the form of the command line was read from Wine 11.15's source.
- Apart from BattlEye's service and Easy Anti-Cheat's setup and server files, the names in
  the folder check are from memory and were not compared with a real protected game.
