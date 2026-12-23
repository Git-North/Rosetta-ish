// Writes the fork's per-game switches into Proton-ish's own plugin and variant folders, so they show in
// each game's properties in Steam: x87sidecar, Procyon's MoltenVK/DXVK settings, Khronos MoltenVK and
// KosmicKrisp. The launch script's fork block reads NOTPROTON_X87SIDECAR and NOTPROTON_KOSMICKRISP itself,
// because plugin environment is applied after that block runs. Why upstream's plugin system and not new code: it already turns a switch into environment
// variables or a runner variant per game, on every engine, and its checks refuse broken trees. Why
// `requires`: a switch whose add-on isn't downloaded stays hidden. The two Whisky switches are turned on by the
// launch script from the Graphics dropdown, since Whisky's Wine has no backend switch of its own. [Claude Opus 5.5, 2026-12-12; Whisky switches Claude Sonnet 5.5, 2026-12-12]

import Foundation

enum ForkPlugins {

    static let fileName = "80-rosetta-ish.conf"

    static var pluginFile: URL { SupportPaths.plugins.appending(path: fileName) }
    static var variantFile: URL { SupportPaths.variants.appending(path: fileName) }

    /// Home-relative, the way the plugin reader resolves `requires`.
    static func homeRelative(_ url: URL) -> String {
        let home = FileManager.default.homeDirectoryForCurrentUser.path(percentEncoded: false)
        let path = url.path(percentEncoded: false)
        return path.hasPrefix(home) ? "~/" + path.dropFirst(home.count).drop { $0 == "/" } : path
    }

    static func pluginText() -> String {
        let x87 = homeRelative(ForkAddons.x87sidecar.path("x87sidecar"))
        let mvk = homeRelative(ForkAddons.moltenVK.path("libMoltenVK.dylib"))
        let kk = homeRelative(ForkAddons.kosmicKrisp.path("libvulkan_kosmickrisp.dylib"))
        let whiskyDXVK = homeRelative(whiskyRenderer("dxvk").appending(path: "x86_64-windows/d3d11.dll"))
        let whiskyDXMT = homeRelative(whiskyRenderer("dxmt").appending(path: "x86_64-windows/d3d11.dll"))
        let whiskyD3DMetal = homeRelative(whiskyRenderer("d3dmetal").appending(path: "x86_64-windows/d3d11.dll"))
        return """
        # Written by Rosetta-ish (Fork/ForkPlugins.swift); rewritten on each start, edits are lost.

        [NOTPROTON_X87SIDECAR]
        label       = x87sidecar
        description = Faster x87 maths for older 32-bit games. Highball runner under Rosetta only.
        requires    = \(x87)
        group       = Rosetta-ish

        [NOTPROTON_KOSMICKRISP]
        label       = KosmicKrisp with DXVK 3 (experimental)
        description = Mesa's Vulkan driver in place of MoltenVK, with upstream DXVK on Highball. Whisky keeps its own DXVK 1.10.3.
        requires    = \(kk)
        variants    = rosettaish-dxvk
        graphics_backends = dxvk
        group       = Rosetta-ish

        [NOTPROTON_WHISKY_DXVK]
        label       = DXVK 1.10.3 (Whisky)
        description = Whisky's DXVK in place of Wine's Direct3D. Switched on by the Graphics dropdown (DXVK); Whisky Wine only.
        requires    = \(whiskyDXVK)
        variants    = rosettaish-whisky-dxvk
        graphics_backends = dxvk
        tools       = protonish-whisky-*
        group       = Rosetta-ish

        [NOTPROTON_WHISKY_DXMT]
        label       = DXMT 0.80 (Whisky)
        description = Whisky's DXMT, Direct3D 10 and 11 on Metal. Switched on by the Graphics dropdown (DXMT); Whisky Wine only.
        requires    = \(whiskyDXMT)
        variants    = rosettaish-whisky-dxmt
        graphics_backends = dxmt
        tools       = protonish-whisky-*
        group       = Rosetta-ish

        [NOTPROTON_WHISKY_D3DMETAL]
        label       = D3DMetal (Whisky)
        description = Apple's D3DMetal, imported on the Status screen, in place of Wine's Direct3D. Switched on by the Graphics dropdown (D3DMetal); Whisky Wine only.
        requires    = \(whiskyD3DMetal)
        variants    = rosettaish-whisky-d3dmetal
        graphics_backends = d3dmetal
        tools       = protonish-whisky-*
        group       = Rosetta-ish

        [NOTPROTON_FRAMEGEN]
        label       = Frame generation (MetalFX)
        description = DLSS Frame Generation on Apple's MetalFX, in games that offer it: turn on DLSS and Frame Generation in the game too. Needs D3DMetal 4 or later (Add-ons) and macOS 26. In Streamline games, MetalStream's two DLLs replace the game's while it runs and the game's come back when it quits; anti-cheat may flag that, and the app warns when it finds one. Whisky Wine only.
        requires    = \(homeRelative(frameGenHook))
        env         = D3DM_ENABLE_METALFX=1
        env         = D3DM_NVNGX_PATH=\(ngxWindowsDir)
        prelaunch   = \(homeRelative(frameGenHook))
        postexit    = \(homeRelative(frameGenHook))
        graphics_backends = d3dmetal
        tools       = protonish-whisky-*
        group       = Rosetta-ish

        [NOTPROTON_MOLTENVK_KHRONOS]
        label       = Khronos MoltenVK
        description = The newest MoltenVK release in place of the engine's own (Procyon's "latest").
        requires    = \(mvk)
        variants    = rosettaish-moltenvk
        group       = Procyon options

        [NOTPROTON_DXVK_ASYNC]
        label       = DXVK async shaders
        description = Builds shaders in the background: less stutter, some effects missing for a moment.
        env         = DXVK_ASYNC=1
        graphics_backends = dxvk
        group       = Procyon options

        [NOTPROTON_MVK_HEAP]
        label       = MoltenVK heaps
        description = MVK_CONFIG_USE_MTLHEAP=2, Procyon's default.
        env         = MVK_CONFIG_USE_MTLHEAP=2
        group       = Procyon options

        [NOTPROTON_MVK_ARGBUF]
        label       = MoltenVK argument buffers
        description = MVK_CONFIG_USE_METAL_ARGUMENT_BUFFERS=1.
        env         = MVK_CONFIG_USE_METAL_ARGUMENT_BUFFERS=1
        group       = Procyon options

        [NOTPROTON_MVK_UE4]
        label       = Unreal Engine 4 fix
        description = MoltenVK's UE4 workaround, for Unreal Engine 4 games on DXVK.
        env         = MVK_CONFIG_UE4_HACK_ENABLED=1
        env         = NAS_DISABLE_UE4_HACK=0
        group       = Procyon options

        """
    }

    // Whisky's marked DXVK or DXMT DLLs inside its runner, laid out at install by WhiskyRunner.layoutRenderers.
    // [Claude Sonnet 5.5, 2026-12-12]
    static func whiskyRenderer(_ name: String) -> URL {
        SupportPaths.runners
            .appending(path: "\(WhiskyRunner.build.runtime.rawValue)-\(WhiskyRunner.build.id)")
            .appending(path: SupportPaths.clonedFolder)
            .appending(path: "renderers/\(name)/wine")
    }

    // Absolute paths: the variant reader takes them as they are, and the support folder has a space in it.
    static func variantText() -> String {
        let mvk = ForkAddons.moltenVK.path("tree").path(percentEncoded: false)
        let dxvk = ForkAddons.dxvk.path("tree").path(percentEncoded: false)
        let whiskyDXVK = whiskyRenderer("dxvk").path(percentEncoded: false)
        let whiskyDXMT = whiskyRenderer("dxmt").path(percentEncoded: false)
        let whiskyD3DMetal = whiskyRenderer("d3dmetal").path(percentEncoded: false)
        return """
        # Written by Rosetta-ish (Fork/ForkPlugins.swift); rewritten on each start, edits are lost.
        # Each tree holds every engine's layout; a folder only lands where the runner has one.

        [rosettaish-moltenvk]
        src = \(mvk)
        dst = .

        [rosettaish-dxvk]
        src    = \(dxvk)
        dst    = .
        remove = lib/dxvk/x86_64-windows/d3d10.dll
        remove = lib/dxvk/x86_64-windows/d3d10_1.dll
        remove = lib/dxvk/i386-windows/d3d10.dll
        remove = lib/dxvk/i386-windows/d3d10_1.dll

        # Whisky's own DXVK and DXMT over the Wine DLLs they replace. One group: only one backend at a time.
        # build names the Whisky build because these overwrite Wine's own files in lib/wine.
        [rosettaish-whisky-dxvk]
        label   = DXVK 1.10.3 (Whisky)
        variant = Whisky renderer
        src     = \(whiskyDXVK)
        dst     = lib/wine
        build   = \(WhiskyRunner.build.id)

        [rosettaish-whisky-dxmt]
        label   = DXMT 0.80 (Whisky)
        variant = Whisky renderer
        src     = \(whiskyDXMT)
        dst     = lib/wine
        build   = \(WhiskyRunner.build.id)

        # Apple's D3DMetal, cloned into the runner by D3DMetalStore.stageWhisky after the user imports it.
        [rosettaish-whisky-d3dmetal]
        label   = D3DMetal (Whisky)
        variant = Whisky renderer
        src     = \(whiskyD3DMetal)
        dst     = lib/wine
        build   = \(WhiskyRunner.build.id)

        """
    }

    /// Writes both files when they differ, so an unchanged file keeps its date and variants aren't rebuilt.
    // MARK: Frame generation (MetalFX), a switch off by default. The user's choices: MetalFX through DLSS Frame
    // Generation first; anti-cheat only warns, never refuses; nothing from a list shipped with the app, so the
    // anti-cheat lists are fetched at launch. Why Whisky only: frame generation needs D3DMetal 4, and Highball
    // engines take only their own 3.x (they also set D3DM_NVNGX_PATH themselves). [Claude Opus 5.5, 2026-12-13]

    /// The hook for the switch's prelaunch and postexit. Next to the plugin file, which the plugin reader
    /// ignores because only `.conf` files are plugins.
    static var frameGenHook: URL { SupportPaths.plugins.appending(path: "rosetta-ish-framegen.sh") }

    /// Where NGX finds its core in the prefix, as Windows sees it. D3DMetal writes D3DM_NVNGX_PATH (129
    /// characters at most) into HKLM\SOFTWARE\NVIDIA Corporation\Global\NGXCore\FullPath, as on Highball.
    static let ngxWindowsDir = #"C:\rosettaish\ngx"#

    static func writeFrameGenHook() {
        let data = Data(frameGenHookText().utf8)
        let url = frameGenHook
        do {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            if (try? Data(contentsOf: url)) != data { try data.write(to: url, options: .atomic) }
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path(percentEncoded: false))
        } catch {
            AppLog.note("Rosetta-ish plugins: \(url.lastPathComponent): \(error.localizedDescription)")
        }
    }

    // Single quotes for the shell; a quote inside is closed, escaped and reopened.
    static func shellQuoted(_ url: URL) -> String {
        "'" + url.path(percentEncoded: false).replacingOccurrences(of: "'", with: #"'\''"#) + "'"
    }

    // The hook itself. Runs with the game's Steam environment; its output goes to the game's log.
    // prelaunch: puts Apple's signed DLSS bridge where NGX looks for its core, logs whether frame generation can
    // work (macOS, D3DMetal version, nvngx_dlssg.dll), looks for anti-cheat (the game folder, AreWeAntiCheatYet's
    // list, Steam's VAC category) and warns with a notification, then swaps MetalStream into every folder that
    // has Streamline, keeping the game's files as .rosettaish-orig. postexit: puts the game's files back. A list in
    // the prefix's folder records what was swapped, so a crash is undone at the next launch. Not run in a game yet.
    // The list holds checksums and is written before a file moves. Why: comparing with the add-on's current copy
    // left MetalStream in the game once the add-on changed, and an old backup replaced a file Steam had updated.
    // The folders are parameters so a test can run the hook on scratch folders. [Claude Opus 5.6, 2026-12-22]
    static func frameGenHookText(
        addon addonFolder: URL = ForkAddons.metalStream.path("sl.interposer.dll").deletingLastPathComponent(),
        renderer: URL = whiskyRenderer("d3dmetal")
    ) -> String {
        let addon = shellQuoted(addonFolder)
        let bridge = shellQuoted(renderer.appending(path: "x86_64-windows"))
        let external = shellQuoted(renderer.deletingLastPathComponent().appending(path: "external"))
        return """
        #!/bin/sh
        # Written by Rosetta-ish (Fork/ForkPlugins.swift); rewritten on each start, edits are lost.
        # The frame generation switch's prelaunch and postexit hook.
        addon=\(addon)
        bridge=\(bridge)
        external=\(external)
        game=${STEAM_COMPAT_INSTALL_PATH-}
        data=${STEAM_COMPAT_DATA_PATH-}
        prefix=${WINEPREFIX:-$data/pfx}
        list="$data/rosettaish-metalstream.list"
        cache="$HOME/Library/Caches/Rosetta-ish"
        say() { printf 'framegen: %s\\n' "$*"; }

        sum() { /usr/bin/shasum -a 256 < "$1" 2>/dev/null | cut -c1-64; }

        # Lines are "<swap|add> <checksum of what went in> <path>". Older versions wrote no checksum and kept
        # the game's file as .orig. A game file that is neither ours nor missing came from an update: it stays,
        # and the old backup goes.
        restore() {
          [ -f "$list" ] || return 0
          while read -r kind rest; do
            case $rest in
              (/*) file=$rest; kept="$file.orig"; was=""
                [ ! -f "$addon/${file##*/}" ] || was=$(sum "$addon/${file##*/}") ;;
              (*" /"*) was=${rest%% *}; file=${rest#* }; kept="$file.rosettaish-orig" ;;
              (*) continue ;;
            esac
            if [ ! -f "$file" ]; then state=missing
            elif [ -z "$was" ]; then state=unknown
            elif [ "$(sum "$file")" = "$was" ]; then state=ours
            else state=game; fi
            case $kind-$state in
              (swap-ours|swap-missing)
                [ -f "$kept" ] && mv -f "$kept" "$file" && say "put back ${file#"$game"/}" ;;
              (add-ours) rm -f "$file" && say "removed ${file#"$game"/}" ;;
              (swap-game)
                case $kept in (*.rosettaish-orig) [ ! -f "$kept" ] || { rm -f "$kept"; say "kept the game's newer ${file#"$game"/}"; } ;; esac ;;
            esac
          done < "$list"
          rm -f "$list"
        }

        put() {
          if [ -f "$2" ]; then
            cmp -s "$2" "$1" && return 0
            echo "swap $(sum "$1") $2" >> "$list" || return 1
            [ -e "$2.rosettaish-orig" ] || mv "$2" "$2.rosettaish-orig" || return 1
          else
            echo "add $(sum "$1") $2" >> "$list" || return 1
          fi
          cp "$1" "$2.rosettaish-new" && mv -f "$2.rosettaish-new" "$2"
        }

        anticheat() {
          found=""
          note() { case ", $found, " in (*", $1, "*) ;; (*) found="${found:+$found, }$1" ;; esac; }
          for hit in $(find "$game" -maxdepth 4 \\( -iname EasyAntiCheat -o -iname 'EasyAntiCheat*.sys' -o -iname start_protected_game.exe \\
              -o -iname BattlEye -o -iname 'BEService*.exe' -o -iname GameGuard -o -iname 'xigncode*' -o -iname 'pbsvc*' \\) 2>/dev/null \\
              | tr ' ' '_' | head -20); do
            case $(printf '%s' "${hit##*/}" | tr 'A-Z' 'a-z') in
              (easyanticheat*|start_protected_game.exe) note "Easy Anti-Cheat" ;;
              (battleye|beservice*) note "BattlEye" ;;
              (gameguard) note "nProtect GameGuard" ;;
              (xigncode*) note "XIGNCODE" ;;
              (pbsvc*) note "PunkBuster" ;;
            esac
          done
          app=${STEAM_COMPAT_APP_ID-}
          case $app in (''|*[!0-9]*) app="" ;; esac
          if [ -n "$app" ] && [ -x /usr/bin/jq ]; then
            mkdir -p "$cache"
            awacy="$cache/areweanticheatyet-games.json"
            if [ -z "$(find "$awacy" -mtime -1 2>/dev/null)" ]; then
              curl -fsS --max-time 5 -o "$awacy.new" \\
                https://raw.githubusercontent.com/AreWeAntiCheatYet/AreWeAntiCheatYet/master/games.json \\
                && mv -f "$awacy.new" "$awacy" || { rm -f "$awacy.new"; say "AreWeAntiCheatYet's list could not be fetched"; }
            fi
            if [ -f "$awacy" ]; then
              names=$(/usr/bin/jq -r --arg id "$app" '.[] | select(.storeIds.steam == $id) | .anticheats[]?' "$awacy" 2>/dev/null)
              while IFS= read -r name; do [ -z "$name" ] || note "$name"; done <<EOF
        $names
        EOF
            fi
            vac=$(curl -fsS --max-time 5 "https://store.steampowered.com/api/appdetails?appids=$app&filters=categories" 2>/dev/null \\
              | /usr/bin/jq -r --arg id "$app" '.[$id].data.categories[]?.id' 2>/dev/null | grep -x 8)
            [ -z "$vac" ] || note "VAC"
          fi
          [ -n "$found" ] || return 0
          say "anti-cheat found: $found. MetalStream's files go into the game folder anyway; anti-cheat may flag that."
          /usr/bin/osascript -e 'on run argv' -e 'display notification (item 1 of argv) with title "Rosetta-ish: frame generation"' -e 'end run' \\
            "$found found. MetalStream's files are in the game folder while it runs; anti-cheat may flag that." >/dev/null 2>&1 || true
        }

        case ${1-} in
        (prelaunch)
          [ -n "$game" ] && [ -d "$game" ] && [ -n "$data" ] || { say "no game folder from Steam, nothing done"; exit 0; }
          restore
          macos=$(sw_vers -productVersion 2>/dev/null)
          [ "${macos%%.*}" -ge 26 ] 2>/dev/null || say "macOS $macos: frame generation needs macOS 26 or later"
          d3dm=$(/usr/bin/plutil -extract CFBundleShortVersionString raw "$external/D3DMetal.framework/Versions/A/Resources/Info.plist" 2>/dev/null)
          if [ -z "$d3dm" ]; then say "no imported D3DMetal in Whisky Wine; import one under Add-ons"
          elif [ "${d3dm%%.*}" -lt 4 ] 2>/dev/null; then say "D3DMetal $d3dm: frame generation needs 4 or later; DLSS upscaling still works"
          else say "D3DMetal $d3dm"; fi
          core=""
          for name in nvngx.dll nvngx-on-metalfx.dll; do [ -f "$bridge/$name" ] && { core="$bridge/$name"; break; }; done
          if [ -n "$core" ]; then
            mkdir -p "$prefix/drive_c/rosettaish/ngx"
            for name in nvngx.dll _nvngx.dll; do
              cmp -s "$core" "$prefix/drive_c/rosettaish/ngx/$name" || cp "$core" "$prefix/drive_c/rosettaish/ngx/$name"
            done
          else
            say "D3DMetal's DLSS bridge (nvngx-on-metalfx.dll) is missing, so DLSS can't load"
          fi
          if [ -n "$(find "$game" -maxdepth 6 -iname nvngx_dlssg.dll 2>/dev/null | head -1)" ]; then say "the game ships nvngx_dlssg.dll"
          else say "the game has no nvngx_dlssg.dll, so it offers no DLSS Frame Generation"; fi
          anticheat
          find "$game" -maxdepth 6 -iname sl.interposer.dll 2>/dev/null | while IFS= read -r sl; do
            dir=${sl%/*}
            if [ ! -f "$addon/sl.interposer.dll" ]; then say "Streamline in ${dir#"$game"/}, but MetalStream isn't downloaded (Add-ons)"; continue; fi
            put "$addon/sl.interposer.dll" "$sl" && put "$addon/sl.dlss.dll" "$dir/sl.dlss.dll" \\
              && { [ -f "$dir/metalstream.ini" ] || put "$addon/metalstream.ini" "$dir/metalstream.ini"; } \\
              && say "MetalStream in ${dir#"$game"/}" || say "MetalStream could not go into ${dir#"$game"/}"
          done
          ;;
        (postexit)
          [ -n "$data" ] && restore
          ;;
        esac
        exit 0

        """
    }

    static func write() {
        writeFrameGenHook()
        for (url, text) in [(pluginFile, pluginText()), (variantFile, variantText())] {
            let data = Data(text.utf8)
            guard (try? Data(contentsOf: url)) != data else { continue }
            do {
                try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
                try data.write(to: url, options: .atomic)
            } catch {
                AppLog.note("Rosetta-ish plugins: \(url.lastPathComponent): \(error.localizedDescription)")
            }
        }
    }
}
