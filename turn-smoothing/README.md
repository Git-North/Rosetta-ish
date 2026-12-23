# Turn smoothing (experimental)

Turn-only asynchronous reprojection for games run through Rosetta-ish.
While a game draws at a low, steady frame rate, camera turns are shown at the display's
refresh rate: on every refresh the newest game frame is rotated by the mouse turn it has
not drawn yet. A pure rotation needs no depth, so it is exact for turning; walking,
strafing and moving objects are not warped.

Not wired into Rosetta-ish yet: nothing loads it unless you inject it yourself.

## How it works

- `turn_smoothing.m` is a dylib (arm64 and x86_64) injected into the game process. It does
  nothing unless `ROSETTAISH_TURNSMOOTHING=1`.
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

Edges the turn reveals:

1. **Stretched edge pixels**, slightly blurred. Always on, as the last fallback.
2. **Crop margin**, 0 to 10% (default 3%), scaled back up in the same pass. Raising the
   game's own field of view by the same amount keeps the margin full of real pixels.
3. **History fill**: each game frame is written into a panorama at 6 px/degree, placed by
   the camera direction it was drawn at. Areas seen in the last 250 ms fill revealed
   edges, fading into the stretched edge from 150 ms on.

Ideas from [xPoiler's FrameWarp](https://github.com/xPoiler/Reshade-Asynchronous-Reprojection)
(GPL-3.0), taken from its README and docs only, no code: learning the
camera's answer to the mouse from picture motion, a lower-resolution memory of seen
scenery, and edge pixels as the fallback.

## Settings (environment)

| Variable | Default | Meaning |
| --- | --- | --- |
| `ROSETTAISH_TURNSMOOTHING` | off | `1` turns it on |
| `ROSETTAISH_TURNSMOOTHING_CROP` | 3 | crop margin in percent, 0 to 10 |
| `ROSETTAISH_TURNSMOOTHING_HISTORY` | 1 | history fill on (1) or off (0) |
| `ROSETTAISH_TURNSMOOTHING_TINT` | 0 | debug: red = stretched edge, green = history |
| `ROSETTAISH_TURNSMOOTHING_HFOV` | learned | fixed horizontal field of view, degrees |
| `ROSETTAISH_TURNSMOOTHING_GAIN_X`, `_GAIN_Y` | learned | fixed degrees per mouse count |
| `ROSETTAISH_TURNSMOOTHING_LATENCY_MS` | learned | fixed input-to-present latency |
| `ROSETTAISH_TURNSMOOTHING_LOG` | 1 | stats on stderr every 2 s |
| `ROSETTAISH_TURNSMOOTHING_DEBUG` | none | file path for learning data |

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

Run it by hand to play with it (`--fps`, `--hfov`, `--gain`, `--latency` set the stand-in
game): click to capture the mouse, Esc frees it. Keys: `w` warp on/off, `h` history,
`t` tint, `[` `]` crop, `m` menu mode, `q` quit.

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

## Not done or not tested

- Not tried in Wine or Steam, or with any real game. Only the stand-in test app ran.
- Metal 4 presentation (`MTL4CommandQueue`, D3DMetal 4) and drawables presented
  directly with `-present` are not captured. The overlay shim's Metal 3 bridge may cover
  D3DMetal 4. Untested.
- The HUD moves with the world: there is no HUD mask.
- Absolute pitch starts at 0 when the warp starts. A game that starts looking far up or
  down skews the history panorama and the pitch correction.
- Learning needs a few seconds of turning, during which nothing is warped.
- Not wired into Rosetta-ish's settings. When it is: off by default and per game,
  switched off automatically when the game folder has Easy Anti-Cheat or BattlEye files
  (with a manual override), and labelled as for single-player games, since online games
  may forbid tools like this.
