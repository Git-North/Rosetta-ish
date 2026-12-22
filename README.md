# Rosetta-ish

[![Latest prototype](https://shieldcn.dev/badge/dynamic/json.svg?url=https%3A%2F%2Fapi.github.com%2Frepos%2FGit-North%2FRosetta-ish%2Freleases%3Fper_page%3D1&query=%24%5B0%5D.tag_name&label=prototype&logo=github)](https://github.com/Git-North/Rosetta-ish/releases)
[![Downloads](https://shieldcn.dev/github/downloads/Git-North/Rosetta-ish.svg)](https://github.com/Git-North/Rosetta-ish/releases)
[![App build](https://shieldcn.dev/github/ci/Git-North/Rosetta-ish.svg?workflow=app.yml&branch=main)](https://github.com/Git-North/Rosetta-ish/actions/workflows/app.yml)
[![Quality gate](https://sonarcloud.io/api/project_badges/measure?project=Git-North_Rosetta-ish&metric=alert_status)](https://sonarcloud.io/summary/new_code?id=Git-North_Rosetta-ish)
[![macOS 15+ on Apple Silicon](https://shieldcn.dev/badge/macOS-15%2B%20Apple%20Silicon-blue.svg?logo=apple)](#set-up)
[![Fork of Proton-ish](https://shieldcn.dev/badge/fork%20of-Proton--ish-1a8787.svg?logo=github)](https://github.com/MagnusPladsen/Proton-ish)
[![Licence: GPLv3](https://shieldcn.dev/github/license/Git-North/Rosetta-ish.svg)](NOTICE)

### Mandatory disclaimer per my own rules: This project is primarily coded with AI, no art assets are done with it, and I also decide on everything.

Rosetta-ish is a fork of Proton-ish, which is a fork of NotProton, that uses forks of CrossOver, which are forks of Wine,
to run games on Steam using its compatibility layer that was intended for Linux. The code is just not exposed for
macOS, but this program fixes that.

Why did I fork a fork? Proton-ish had a free runner. I already own CrossOver, but my friends don't, so I used it. This
fork was mainly for [my Millennium fork](https://github.com/Git-North/Millennium) for Steam, because [Millennium's macOS
code kinda just sits in upstream, semi-usable](https://github.com/SteamClientHomebrew/Millennium/pull/841).

[macOS will also drop Rosetta 2 in macOS 28, except for certain older games](https://support.apple.com/en-us/102527), so I decided to prepare
for that. Then I added more engines that could work without Rosetta 2 than with Rosetta 2, and then, because there were
a lot of engines, I decided to overhaul the UI, but then a lot of engines took a lot of file space, so I tried to
optimize this with symbolic links, Git and APFS file system features.

This repo also uses SonarQube for quality checking.

![[screenshot: Status tab]](docs/screenshots/status.png)

## What you get (an LLM wrote this part, I am terrible at listing features)

- **Engines that need no Rosetta 2.** [MetalSharp Wine](https://github.com/metalsharp/MetalSharp-Wine), an arm64 Wine
  that runs x86 code with FEX, and [AArchX](https://github.com/mont127/AArchX), which starts Highball's Wine natively
  instead of under Rosetta 2.
- **Whisky's Wine.** The Wine from [Whisky](https://github.com/frankea/Whisky) (Wine 11 with CrossOver 26.3's
  changes) as a third engine, with its DXVK 1.10.3 and DXMT in the Graphics choice. It runs under Rosetta 2 and is
  downloaded only when you ask for it.
- **CrossOver's CrossArchitecture.** With a CrossOver Preview that ships Apple's CrossArchitecture x86 translator,
  Rosetta-ish offers it as a tool next to CrossOver's FEX and Rosetta ones. It uses the translator from your own
  CrossOver and never copies it.
- **D3DMetal from Apple.** You sign in to Apple inside the app, pick a Game Porting Toolkit version and accept Apple's
  licence; Rosetta-ish imports D3DMetal from that disk image and never ships or downloads it on its own.
- **Per-game add-ons.** Switches in a game's Steam settings for x87sidecar (faster x87 maths under Rosetta 2),
  KosmicKrisp with DXVK 3, Khronos MoltenVK and DXVK async, plus MetalFX frame generation for Whisky Wine. Each add-on is
  downloaded from its author's latest release and checked against GitHub's checksum.
- **Less disk space.** Identical files across engines and add-ons become APFS clones: one copy on disk, and each file
  still changes on its own. On drives that can't clone (HFS+, exFAT), a game's prefix links Wine's program files to
  one locked master copy instead of copying them.
- **Backups that don't double your disk use.** Prefix backups are APFS clones, git snapshots that share unchanged
  files, or `.tar.xz` archives at the highest compression.
- **macOS version warnings.** Each engine and add-on shows a warning when your macOS is outside what it is known to
  support. It never blocks an install.

![[screenshot: Engines / Graphics]](docs/screenshots/engines.png)

## Set up

Get the files from the [latest release page](https://github.com/Git-North/Rosetta-ish/releases); it will have all the
instructions to keep the app up and running. Then come back here to see how to use the app.

You need an Apple Silicon Mac with macOS 15 or newer and [Steam for macOS](https://store.steampowered.com/about/).
Note that the engines this app supports might ask for newer versions (or older ones in the future, when Rosetta 2 is
deprecated). I tried to put warnings, but some edge cases might be there.
Highball's and Whisky's engines and CrossOver's Rosetta tool also need Rosetta 2; MetalSharp Wine, AArchX and
CrossArchitecture don't.

1. **Click Install** on the Status tab, and allow **App Management** when macOS asks: Rosetta-ish adds Steam Play to
   the Steam app.
2. **Pick an engine** on the Status tab and download or set it up. To pick one per game, open the game's
   **Properties → Compatibility**, tick **Force the use of a specific Steam Play compatibility tool** and choose it.
3. **Restart Steam and press Play.**

Rosetta-ish and Proton-ish can both stay installed, but Steam can be set up for only one of them at a time. I'd like
to mention that since Rosetta-ish is a fork of Proton-ish, you shouldn't need it anyway.
Rosetta-ish copies your Proton-ish setup once, then it leaves it alone.

![[demo: a game running from Steam]](docs/screenshots/game-running.png)

## Demos

![[demo GIF: setting up an engine]](docs/demos/engine-setup.gif)

![[demo GIF: a backup and restore]](docs/demos/backup.gif)

## Reporting problems

Feel free to report your problems or request features using [GitHub issues](https://github.com/Git-North/Rosetta-ish/issues)
or even [PRs](https://github.com/Git-North/Rosetta-ish/pulls).

## More

- [FORK-RUNNERS.md](docs/FORK-RUNNERS.md): how the fork's engines, add-ons, D3DMetal import, CrossArchitecture and
  file sharing are built, and how to add a new kind of engine.
- [Changelog](CHANGELOG.md): what Rosetta-ish changes from Proton-ish, and what Proton-ish changed from NotProton, by
  date.

## Thanks

- **[Proton-ish](https://github.com/MagnusPladsen/Proton-ish)** by MagnusPladsen, for the app this fork is built on,
  its Highball support and its free runner.
- **[NotProton](https://github.com/NotProtonNot/NotProton)** by NotProtonNot, for the Steam integration, the macOS
  lsteamclient port and steam-shim.
- **[Highball](https://github.com/gauthierpiarrette/highball)** by Gauthier Piarrette, for the free Wine engine, its
  launch code and its per-game database.
- **[MetalSharp Wine](https://github.com/metalsharp/MetalSharp-Wine)**, for an arm64 Wine that needs no Rosetta 2.
- **[AArchX](https://github.com/mont127/AArchX)** by mont127, for running Wine without Rosetta 2.
- **[Whisky](https://github.com/frankea/Whisky)**, for its Wine build, DXVK and DXMT.
- **[CodeWeavers](https://www.codeweavers.com/)** and the [Wine Project](https://www.winehq.org/), for maintaining
  and funding Wine for decades and publishing CrossOver's sources.
- **[Valve](https://github.com/ValveSoftware/Proton)**, for Proton, lsteamclient and steam_helper.
- **[SonarQube](https://www.sonarsource.com/products/sonarcloud/)**, for free code analysis of public repositories.

> Rosetta-ish is a fork of Proton-ish and is **not affiliated with or endorsed by** Proton-ish, NotProton, Highball,
> Whisky, MetalSharp, AArchX, CodeWeavers, Valve or Apple.

## Contributing and license

Issues and pull requests are welcome; see [CONTRIBUTING.md](CONTRIBUTING.md). Most of Rosetta-ish is GPLv3, like
Proton-ish; [NOTICE](NOTICE) describes the parts under Valve's licences.

The AI I used was Claude and its harness, Claude Code.

<p align="center"><img src="https://count.getloli.com/@rosettaish?theme=shimeji&padding=2&offset=0&align=top&scale=1.0&pixelated=1&darkmode=auto" alt="Visitor counter"></p>

<details>
<summary>The old README (Proton-ish's, with the fork's first notes)</summary>

# Rosetta-ish

> **Rosetta-ish** is a fork of [Proton-ish](https://github.com/MagnusPladsen/Proton-ish) with two extra Wine runners
> that need neither Rosetta 2 nor CrossOver, for the Macs after full Rosetta goes away (macOS 28):
> **MetalSharp Wine** (arm64 Wine with FEX for x86 code) and **AArchX** (Proton-ish's Highball Wine started by AArchX's
> `ocerz -native`). Neither has been tested in Steam yet. Everything below is Proton-ish's own README: its releases,
> Homebrew cask, website and update feed are Proton-ish's, not this fork's. Rosetta-ish's own cask is in Git-North's
> tap: `brew tap git-north/lavabo`, `brew trust --tap git-north/lavabo`, `brew install --cask git-north/lavabo/rosetta-ish`, and `brew upgrade --cask git-north/lavabo/rosetta-ish` for a newer prototype. Rosetta-ish is not affiliated with or
> endorsed by Proton-ish. How the fork is built: [docs/FORK-RUNNERS.md](docs/FORK-RUNNERS.md). Rosetta-ish stopped following Proton-ish on 2026-12-13 and uses names of its own for its support folder, Steam insert, logs and signing certificate; it copies your Proton-ish setup once and leaves Proton-ish untouched. Both apps can stay installed, but a Steam can be set up for only one of them at a time.
>
> With a CrossOver Preview that ships Apple's **CrossArchitecture** x86 translator (27.0.0.41428), Rosetta-ish also
> offers a CrossArchitecture tool beside CrossOver's FEX and Rosetta ones. It uses the translator in place, from your
> own CrossOver, and never copies it into Rosetta-ish. Using it falls under the
> [CrossOver EULA](https://www.codeweavers.com/crossover/eula), and following those terms is up to each user. Not
> tested in Steam yet.


[![Latest release](https://img.shields.io/github/v/release/MagnusPladsen/Proton-ish)](https://github.com/MagnusPladsen/Proton-ish/releases/latest)
[![Downloads](https://img.shields.io/github/downloads/MagnusPladsen/Proton-ish/total)](https://github.com/MagnusPladsen/Proton-ish/releases)
[![Visits](https://hits.sh/github.com/MagnusPladsen/Proton-ish.svg?label=visits)](https://hits.sh/github.com/MagnusPladsen/Proton-ish/)
[![Website](https://img.shields.io/badge/website-proton--ish.pladsen.dev-1a8787)](https://proton-ish.pladsen.dev)
[![App build](https://github.com/MagnusPladsen/Proton-ish/actions/workflows/app.yml/badge.svg?branch=main)](https://github.com/MagnusPladsen/Proton-ish/actions/workflows/app.yml)
[![macOS 15+ on Apple Silicon](https://img.shields.io/badge/macOS-15%2B%20Apple%20Silicon-blue?logo=apple)](#set-up)
[![Licence: GPLv3](https://img.shields.io/github/license/MagnusPladsen/Proton-ish)](NOTICE)

Play Windows games from your normal macOS Steam library. Proton-ish adds Steam Play to the Mac version of Steam, the
way Proton does on Linux: pick a Windows game, press Play, and it runs through Wine, with
[Highball](https://github.com/gauthierpiarrette/highball)'s free engine or with [CrossOver](https://www.codeweavers.com/crossover).

![Proton-ish's Status screen: Steam set up, three Highball Wine 11 engines ready and Highball as Steam's default for Windows games](docs/screenshots/status-screen.png)

## What you get

- **Your Steam library as it is.** Windows games sit next to your Mac games and start with Steam's own Play button.
  No second launcher, no second library.
- **Steam keeps doing its job.** Steam Cloud saves, sign-in, the overlay and Steam Input go through Steam as usual.
- **Free to play.** Proton-ish downloads Highball's free Wine 11 engine for you and runs each game with Highball's own
  launch settings and per-game fixes from [highball-db](https://github.com/gauthierpiarrette/highball-db), which
  arrive with every update.
- **CrossOver as well.** Own CrossOver? Proton-ish sets it up as a Steam compatibility tool too, and you choose per game.
- **Updates itself** through **Proton-ish → Check for Updates…** or `brew upgrade`.

## Set up

You need an Apple Silicon Mac with macOS 15 or newer and [Steam for macOS](https://store.steampowered.com/about/).

1. **Install** with `brew install --cask magnuspladsen/tap/proton-ish`, or download `Proton-ish.zip` from
   [Releases](https://github.com/MagnusPladsen/Proton-ish/releases) and move `Proton-ish.app` to Applications.
2. **Open it.** It is not notarized, so macOS blocks the first launch: go to **System Settings → Privacy & Security**
   and click **Open Anyway**.
3. **Click Install** on the Status screen, and allow **App Management** when macOS asks: Proton-ish adds Steam Play to
   the Steam app.
4. **Click Download…** next to **Highball engine** (about 440 MB). First you see Apple's licence for D3DMetal, which
   DirectX 12 games use: accept it, or download without it. Already have the Highball app, or CrossOver? Click
   **Set Up** next to it instead.
5. **Restart Steam and press Play.** macOS offers to install Rosetta 2 the first time it is needed.

A game that also has a Mac version runs the Mac version. To play the Windows one, open the game's
**Properties → Compatibility**, tick **Force the use of a specific Steam Play compatibility tool** and pick
**Highball Wine 11 (r27)**.

![Emberward running from macOS Steam through Proton-ish and Highball's Wine 11 engine](docs/screenshots/emberward-running-highball.png)

## Support Wine development

Highball's engine and CrossOver both run on [Wine](https://www.winehq.org/), and most Wine development is done by
[CodeWeavers](https://www.codeweavers.com/), the company behind CrossOver. If you can, buying
[CrossOver](https://www.codeweavers.com/crossover) is the most direct way to support future Wine development, and
Proton-ish supports it fully alongside Highball's engine. The app shows this note once and keeps it under
**Help → Support Wine Development**.

## Reporting problems

Played a Highball game? Pick it under **Report a Game** on the **Status** page: highball-db's form opens in your
browser with the game, the engine, its settings and your Mac filled in, marked as Proton-ish.

Open an [issue](https://github.com/MagnusPladsen/Proton-ish/issues) with the game's `rosettaish-run.log` (in the game's
prefix). The Steam integration, the setup and the launch are Proton-ish's, even when Highball's engine runs the game,
so start here. If it turns out to be the engine, the issue will point you to the right place: highball-db for a game
that also misbehaves in the Highball app, or [Highball's issues](https://github.com/gauthierpiarrette/highball/issues)
for an engine bug reproduced there. Please don't report Proton-ish setups to Highball, NotProton, CodeWeavers or Valve.

## More

- [Using Proton-ish](docs/using-proton-ish.md): supported engines, graphics modes, game fixes, saves, CrossOver
  builds, limits (VAC, NTFS) and what Install changes on your Mac.
- [Developing Proton-ish](docs/development.md): building from source, the source layout, and how the fork keeps up
  with NotProton and Highball.
- [Changelog](CHANGELOG.md): every change Proton-ish makes to NotProton, by date.

## Thanks

- **[Highball](https://github.com/gauthierpiarrette/highball)** by Gauthier Piarrette, for a free, open-source
  Wine runtime for Apple Silicon. Proton-ish runs games with Highball's engine, its launch code (HighballKit, GPLv3)
  and its per-game database ([highball-db](https://github.com/gauthierpiarrette/highball-db), CC0).
- **[NotProton](https://github.com/NotProtonNot/NotProton)** by NotProtonNot, for the Steam integration,
  the macOS lsteamclient port and steam-shim. Proton-ish is a fork of NotProton; all of that work is theirs.
- **[CodeWeavers](https://www.codeweavers.com/)**, for maintaining and funding [Wine](https://www.winehq.org/)
  for decades and publishing CrossOver's sources.
- **[Valve](https://github.com/ValveSoftware/Proton)**, for Proton, lsteamclient and steam_helper.
- NotProton's README thanks earlier projects with similar goals, noting that NotProton was not built on their work,
  and Proton-ish passes those thanks on: [Kaon](https://github.com/natbro/kaon) by [Nat Brown](https://github.com/natbro),
  [Neutron](https://github.com/mont127/Neutron) by mont127, and [Gio](https://github.com/giodotblue), who worked on
  enabling Steam Play in macOS Steam before NotProton was released. The original NotProton README is at
  https://github.com/NotProtonNot/NotProton#readme.

> Proton-ish is a fork of NotProton and is **not affiliated with or endorsed by** NotProton, Valve,
> CodeWeavers or Highball.

## Contributing and license

Issues and pull requests are welcome; see [CONTRIBUTING.md](CONTRIBUTING.md). Licensing is described in
[NOTICE](NOTICE).

This fork's own changes are made with the help of Claude Code, Anthropic's AI coding tool.

</details>
