# STATUS.md — Silo live ledger

> Updated every iteration. `CLAUDE.md` is the contract; this is the state.

## Now
- **🍴 Fork port — Dino0005/Silo (2026-11-28; 638 tests green, no new Swift warnings).** Focused commits
  carry over the fork's worthwhile fixes (SDK declaration, Steam logo + button feedback, wineserver lock
  probe, external Steam libraries, PEIcon, readiness, DXMT Xcode 27 patch, …). Shipped as 0.6.0.
  Full adopt/adapt/defer/reject ledger with reasons: **"Fork port ledger"** below. Nothing pushed.
- **🩹 GPTK overlay no longer replaces wine's `d3d10` (2026-11-28; 585 tests green, no Swift warnings).** Follow-up
  from #9.
  - **Defect:** `overlayGPTK` copied GPTK's 2-export stub `d3d10.dll` (+ its `d3d10.so` → libd3dshared) over
    wine's full `d3d10`, IN PLACE in the base runtime. DXVK launches run on the base and the DXMT clone is
    copied from it, so every backend lost wine's D3D10 device and effects API. Worse than first logged: DXMT
    forces `d3d10=b` and ships no `d3d10`, so the stub was live there too, and `isD3D10Only` titles route to
    DXMT, so that routing could never work for a game importing `d3d10.dll`.
  - **Fix:** `GraphicsLinker.isGPTKModule` excludes the `d3d10` stem (`d3d10_1`/`d3d10core` unaffected). No
    loss for GPTK: wine's `d3d10` goes through the loaded `dxgi`, which fails under D3DMetal exactly as the
    stub did.
  - **Existing runtimes:** `RuntimeIntegrity.needsRepair` flags a base or clone whose 64-bit `d3d10.dll`
    lacks `D3D10CreateEffectFromMemory` (new `WindowsExecutable.exportedNames`; the PE header walk is now
    shared with `importedDLLs`). Fails open on a missing/unparsable file. `AppEnvironment` re-probes on every
    backend-config change; the library shows a "Repair the Wine runtime?" alert. Repair re-downloads the
    SAME release tag (`RuntimeViewModel.reinstall`, digest-verified, refused while a bottle is live) and
    drops the clone (`RuntimeManager.removeClones`). The next GPTK launch re-overlays because the `d3d11`
    witness no longer matches.
  - ⚠️ **Unverified on-device:** this box has no Silo runtimes any more (`~/Library/Application Support/Silo`
    is gone), so the export-table probe was tested only on synthetic PEs. Wine's `d3d10.spec` exports
    `D3D10CreateEffectFromMemory` and STATUS's #9 disassembly found 2 exports in GPTK 4.0b2's stub, but
    neither file was re-read here. No D3D10.0 game has been run on the repaired runtime.
- **🐛 [Issue #10](https://github.com/mikaelhug/Silo/issues/10) — Steam won't open after Steam's own client update (2026-11-16; 571 tests green).**
  - **Root cause: `installWebHelperWrapper` inferred what `steamwebhelper.exe` was from whether `_orig` existed.**
    Steam's Nov 12 client update (1788652215 → 1794536281) wrote a NEW genuine webhelper next to the OLD
    preserved `steamwebhelper_orig.exe`; the next Silo launch took the new binary for a stale wrapper, deleted
    it, and kept the Sep 3 `_orig`. CEF refuses that against the updated `libcef.dll` ("Failed creating
    offscreen shared JS context", no webhelper starts), and `-noverifyfiles` means Steam never repairs it.
  - **Fix:** classify by BYTES (`WebHelperProbe`): every wrapper carries the UTF-16LE `steamwebhelper_orig.exe`
    literal, the genuine binary doesn't. A genuine webhelper now supersedes any `_orig`.
  - **Self-heal for bottles already broken:** `staleWebHelperDirs` compares the `_orig`'s embedded CEF API
    hash (its 40-hex token) with `libcef.dll` — a matched pair shares it (verified on both CEF dirs here). On a
    mismatch `SteamClientSession` runs ONE verifying launch (`launchForUpdate`), waits for Steam to restore the
    genuine webhelper, force-quits, then wraps. Verified on-device: the verifying launch restored a 7,515,288-
    byte webhelper whose hash matches the new libcef, and the login window came back.
- **🐛 [Issue #9](https://github.com/mikaelhug/Silo/issues/9) — GTA V Enhanced: Rockstar Games Launcher "failed to initialize" under GPTK (2026-11-02; 565 tests green, zero warnings).**
  - **Root cause: D3DMetal has no Direct3D 10 at all.** Disassembled GPTK 4.0b2: `dxgi.DXGID3D10CreateDevice`,
    `dxgi.DXGID3D10RegisterLayers` and `d3d10.D3D10CreateDevice` are each `puts(<signature>); return E_FAIL;`;
    `d3d11` exports only `D3D11CreateDevice[AndSwapChain]`/`D3D11On12CreateDevice`. Wine's `d3d10_1` →
    `d3d10core` → loaded `dxgi` therefore fails, and wine's `d2d1` (hardware HWND render target) sits on
    `D3D10CreateDevice1`. Reproduced on this machine with a mingw-built probe exe in a scratch prefix on the real
    GPTK-overlaid runtime: `D3D10CreateDevice1` → 0x80004005 with D3DMetal's stub line printed, D2D HWND RT
    → 0x80004005, while `D3D11CreateDevice` → S_OK FL 11_0. Keeping `d3d10*` `=b` in GPTK's set is still right
    (shared-prefix coherence); the defect is that nothing D3D10-capable can run inside a GPTK launch.
  - **Fix 1 — per-process routing (`ProcessRouting`).** A launch's processes share one env + one runtime, so
    the launcher can't get a different backend than the game. Wine's per-exe `AppDefaults\<exe>\DllOverrides`
    loses to `WINEDLLOVERRIDES` only *per name form*: plain name is resolved (env → AppDefaults → global) before
    `*name`. Verified on-device: env `d3d10core=b` beats an AppDefaults entry, env `*d3d10core=b` loses to it for
    that exe and still applies to others. So a GPTK launch, when DXVK is installed and the Rockstar launcher is
    installed in the prefix, writes `AppDefaults\Launcher.exe\DllOverrides` (DXVK `d3d10core`/`d3d11`/`dxgi`
    native, wine `d3d10_1`, `d3d12`/`d3d12core`/`nvapi64`/`nvngx` disabled), seeds DXVK into the prefix, emits
    the routed modules as `*module=b` and adds DXVK's MoltenVK to DYLD. **On-device result (same env, exact
    Silo registry script):** `Launcher.exe` → D3D10.1 device S_OK, hardware D2D `EndDraw` S_OK, `d3d12` not
    loaded; `Game.exe` → D3DMetal `d3d11` FL 11_0, `d3d12` loaded. DXMT/DXVK launches keep the plain form, so
    the entry is inert for them. `regedit` only when `user.reg` lacks it; a failed write launches unrouted.
  - **Fix 2 — `EnvFlags.extra["WINEDLLOVERRIDES"]` now wins per module** (`DllOverrideList`): makePlan used to
    emit `<user>;<backend>` and wine takes the later entry, so the backend always beat the user, contrary to the
    `extra` doc (now corrected). User-named modules are dropped from the backend set.
  - **Fix 3 — D3D10-only games no longer go to GPTK** (`D3DProfile.usesD3D10/usesD3D11`, `isD3D10Only` →
    DXMT in `BackendChooser.choose`; a learned DXVK hint is honored).
  - **Rejected:** moving GPTK's overrides from env into the registry (bakes backend state into the shared
    prefix — every co-resident launch would race on it); a wined3d+`renderer=gl` launcher stack (wined3d's
    `d3d11`/`dxgi` don't exist in the GPTK runtime — the in-place overlay replaced them — and `=n` refuses a
    builtin-marked PE); patching wine with a CrossOver-style DllRedirects (constraint #8 favors fixing Silo's
    launch code first, and the AppDefaults route needs no wine patch). CrossOver's own handling could not be
    checked here (no CrossOver install, source tarball not fetched); a third-party fork (WineForge) documents the
    same per-process idea for the Rockstar launcher.
  - ⚠️ **Unverified on-device:** GTA V / the real Rockstar launcher (not installed here) — its D3D12 info probe
    with `d3d12` disabled, its CEF/Social Club helpers (not routed; no evidence they need D3D10), and the full
    PlayGTAV → Launcher → game chain. The basename key means another game's `Launcher.exe` in the same bottle is
    routed to DXVK too once Rockstar's launcher is installed. First run (launcher not yet installed) still fails
    once; the next launch is routed.
  - **Follow-up found here, fixed 2026-11-28** (see the d3d10 entry above): the GPTK overlay's stub `d3d10.dll`.
- **🐛 [PR #8](https://github.com/mikaelhug/Silo/pull/8) (bryceeppler) — the Steam client's 1440x900 virtual desktop capped
  every co-resident game at 1440x900 (merged 2026-09-30; 539 tests green, zero warnings).** While the client's `explorer /desktop=Silo,<size>` is up, wine reports that desktop as
  the display to every process in the shared bottle — so a ROOTLESS game (the default path) logged
  `desktop 1440x900` on a 2560x1440 panel and its resolution list stopped at 1440x900. The fixed
  `SteamBottle.desktopGeometry` is now `fallbackDesktopGeometry` (no-screen only), and `SteamClientSession`
  sizes the client's desktop to `DesktopGeometry.mainScreen()` — the same helper game desktops already use
  (injectable as `screenGeometry` so the regression test pins a screen without a display). Verified on-device
  (M4 Pro, 2560x1440 panel, Graveyard Keeper 2 / Unity 6, GPTK 4.0b2): before, `desktop 1440x900` and no mode
  above 1440x900; after, Silo launched the client with `/desktop=Silo,2560x1440`, the game offered
  `2560x1440`, and the CEF UI still painted.
  - **Why this isn't covered by `aec535a` (#5):** the `SiloGame` desktop only applies once a game has asked
    for an unavailable mode (`needsVirtualDesktop`); the default rootless launch still inherits the client's
    desktop, which is what 0.4.10 capped.
  - **Pixels, not points, checked on a 2x panel with Retina mode off:** a `5120x2880` and a `2560x1440`
    client desktop behaved identically — the game's window was exactly the screen (2560x1440 points) and its
    largest mode was 2560x1440, because wine never reports a mode beyond the real screen. So backing pixels
    (right with Retina mode on) cost nothing with it off; the Steam window stayed 1280x800 either way.
  - **Re-verified in review (M4 Pro MacBook, 1512x982pt @2x + 3440x1440 external, wine-cx-26.3.0):** a rootless
    `wmic` in the same prefix read 1440x900 while a `Silo,1440x900` desktop was up (1512x982 without it). Wine
    clamps a desktop ≥ the primary screen down to the screen — 3024x1964, 3440x1440 and 1920x1080 all read as
    1512x982 with Retina mode off; with it on, the old size capped at 2880x1800. The real bottle client launched
    through `SteamClientSession` with `/desktop=Silo,3024x1964` and painted, its 700x440 login window centered.
  - Nit left as-is: `mainScreen()` follows the KEY window's screen while wine's display is the menu-bar screen;
    only a smaller 1x secondary screen could still cap below the primary (same as the `SiloGame` desktop).
- **🩹 [Issue #7](https://github.com/mikaelhug/Silo/issues/7) — "Setup failed: Bad CPU type in executable" on macOS 27 (2026-09-26; 535 tests green, zero warnings).**
  Root cause: **Rosetta 2 not installed** (a clean macOS 27 has none), so every x86_64 wine spawn failed with
  `EBADARCH`. Not an SDK problem — rebuilding against SDK 27 alone changes nothing (the wine tree is x86_64).
  - `Rosetta` (`Process/Rosetta.swift`): probe + `softwareupdate --install-rosetta --agree-to-license` (verified
    on-device: needs NO admin). `SteamBottleViewModel.setUp` installs it first ("Installing Rosetta 2…"),
    best-effort/fail-open. `SystemProcessRunner` maps `EBADARCH` → "Rosetta 2 isn't installed."
  - **Prompted, not just silent:** onboarding gains an "Install Rosetta 2" step (only when it was missing at
    launch; locks Set up until done), and a set-up library shows a "Rosetta 2 is required" alert (Install /
    Not Now, asks again next launch). State lives on `AppEnvironment` (`rosettaReady`, `installRosetta()`).
  - ⚠️ **macOS 27 moved `oahd` to the sealed volume (`/usr/libexec/rosetta/oahd`, present even WITHOUT
    Rosetta)** — the classic `/Library/Apple/usr/libexec/oahd` probe is gone. The probe keys off the package
    payload `/Library/Apple/usr/libexec/oah/libRosettaRuntime` (legacy path kept for ≤26).
  - Toolchain: CI runs on the `xcode-27` runner (macOS 27, `Xcode_${XCODE_VERSION}.app`); local builds pin the
    SDK via `Scripts/sdk-env.sh` (`SDKROOT` from `MACOS_SDK_VERSION`). Both live in `versions.env`. Swift 6.4
    surfaced two implicit-strong-capture warnings (GraphicsFallback, LogViewerView) — fixed.

- **🔧 Three fixes ported from Dino0005' fork of Silo (2026-08-05; 520 tests green, zero warnings).** The
  fork (branched 2026-07-15, so it predates the whole DXVK backend) was reviewed commit by commit; most of it
  was rejected — an updater repointed at the fork, a script that lifts Wine out of an installed CrossOver.app
  (constraint #8), a source-patching Python script, and an English-literals-as-keys IT localization that wraps
  *dynamic* error strings in `LocalizedStringKey` (where a `%` in a path renders as a format specifier). Three
  changes were real defects in Silo and were re-implemented to fit this codebase:
  - **GPTK's MetalFX/NGX shim was never activated, so the "MetalFX upscaling" toggle did nothing.** GPTK
    ships the module INERT as `nvngx-on-metalfx.dll` — nothing resolves that name, so `D3DM_ENABLE_METALFX=1`
    had no NGX provider behind it. CrossOver's own GPTK tree carries the same module already renamed to plain
    `nvngx.dll`. `GraphicsLinker.activateNVNGX` now aliases it inside the wine tree (recreating the `.so`'s
    relative symlink, never dereferencing it), placed BEFORE the witness early-return so a runtime overlaid
    by an older Silo self-repairs — the same shape `linkD3DMetalFramework` already uses.
    - **The fork's version would have been a no-op here, and that only showed up on-device.** CrossOver's
      Steam bottle carries 1 KB `nvapi64`/`nvngx` fakedll stubs in `system32`; ours cannot, because Silo boots
      its prefixes against the BASE runtime and GPTK's modules only arrive later at first launch. Without a
      name that resolves on the Windows search path the `=b` override has nothing to bind — the exact
      `winemetal` trap `installDXMTPrefixLoaders` documents. Added `installGPTKPrefixLoaders` (system32 only;
      GPTK is 64-bit) and extended the shared-prefix coherence rule: GPTK claims `nvapi64,nvngx=b`, DXMT and
      DXVK **disable** them (`=`) so a seeded D3DMetal-backed native can never load under a non-GPTK launch.
    - Verified against the REAL `GPTK-4.0_beta_2` artifact, not a fixture, via a new opt-in report case
      (`SILO_BOTTLE_REPORT=1 Scripts/test.sh --filter nvngx`): shim name, alias, symlink target, prefix seed
      and idempotency all confirmed on this machine.
    - ⚠️ **Still unproven end-to-end**: that a game actually reports an NVIDIA adapter and that MetalFX
      engages. Needs a real launch. Watch fullscreen too — activating the NGX shim registers a second
      (fake NVIDIA) adapter, and `winemac.drv` only honours a display-mode change on the PRIMARY one, which
      is the fork's stated reason for its always-on virtual desktop. If fullscreen regresses, the answer is
      the existing reactive `needsVirtualDesktop` path, NOT the fork's blanket rule.
  - **The Sync picker was silently inert for manual games.** `ManualGameSettingsSheet` embeds
    `PerformanceFlagsSection`, which shows the Sync picker — but `makePlan` forced msync unconditionally. That
    rule exists only to protect the shared Steam bottle's single wineserver; a manual game has its own
    isolated prefix with no Steam client in it. `makePlan(coResidentWithSteamClient:)` now scopes it, and
    defaults to `true` deliberately: over-applying msync costs a setting, missing it in the shared bottle
    silently breaks Steamworks IPC, so a forgotten parameter fails safe.
  - **The virtual-desktop fallback sized games to 1440x900.** It reused `SteamBottle.desktopGeometry` — a
    verified CEF workaround for the Steam *client* window — so the path that exists to fix a display problem
    was capping games at a fraction of a Retina panel. `DesktopGeometry.mainScreen()` (points ×
    `backingScaleFactor`, resolved on the main actor so `makePlan` stays pure and AppKit-free) is now threaded
    down. The desktop is also renamed `SiloGame`: `explorer` scopes a desktop by NAME, so a game sharing the
    client's `Silo` desktop would join that window and inherit its size — making the geometry a no-op in the
    shared bottle, the one place it matters most.
    - **Review follow-up (2026-08-17):** `NSScreen.main` is the screen holding the KEY WINDOW and is nil when
      Silo owns none — precisely the `silo://` shortcut path, where the game would then have taken the
      1920x1080 fallback on a 3024x1964 panel. It now falls through to the primary display. The points→pixels
      arithmetic split into a pure `DesktopGeometry.geometry(points:scale:)` so it is testable at all: an
      `NSScreen` can't be constructed, so the injectable-screen parameter could only ever pin the nil case.
      Five tests added (525 green).

- **📮 [PR #5](https://github.com/mikaelhug/Silo/pull/5) (BananaStems) — CLOSED as fixed by the above.** An
  outside report that the 1440x900 cap was real on hardware (M2, external 2560x1440, 7 Days to Die logging
  `current screen 1440 x 900`). Its fix resized `SteamBottle.desktopGeometry` itself, which is the *client's*
  CEF workaround, and read the size via `CGDisplayPixelsWide/High` — those return the display mode's **point**
  size (measured here: 1512x982 on a 3024x1964 panel), so it would have capped Retina games at a quarter of
  the display. It only looked right on the reporter's 1x external panel. Kept as the record of why the
  points-vs-pixels distinction in `DesktopGeometry` is load-bearing.

- **🧱 DirectX 9 on Source-engine titles is blocked UPSTREAM, not by Silo (2026-08-04, measured).** After the
  DXVK runtime was reinstalled (the shipped one carried a STOCK MoltenVK — see below), DXVK finally creates
  its device, swapchain and presenter on a real game. Rendering still fails: SPIRV-Cross emits Metal that
  CALLS a depth-comparison sampler it never DECLARES —
  `error: use of undeclared identifier 's0_2d_shadowSmplr'` — so Source's shadow-mapping pipelines fail and
  the game runs with audio over a black screen. **Five things were tested; four are dead ends:**
  | attempt | result |
  |---|---|
  | `d3d9.forceSamplerTypeSpecConstants = True` | no change (config confirmed loaded) |
  | MoltenVK argument buffers OFF | undeclared-sampler gone, replaced by `cannot reserve 'buffer' resource location at index 0` |
  | Source shadow cvars (`r_flashlightdepthtexture 0`, …) | no change — the shaders compile regardless |
  | **CrossOver's OWN `d3d9.dll`** | **identical failure** — it is also DXVK **v1.10.3** |
  | `-windowed` (Alien Swarm) | **fixes its display-mode failure** (2 errors → 0), then hits the same shader wall |
  - **CrossOver has the same limitation today**, so this is NOT a Silo defect and NOT a reason to adopt their
    patched DXVK — earlier notes in this file guessed their DXVK was patched around this; it is the same
    version and fails the same way.
  - **DXVK 2.x cannot rescue it:** DXVK 2.6.2 requests **Vulkan 1.3**, and the working MoltenVK (CodeWeavers'
    1.2.10) offers **Vulkan 1.2.290**. Upstream MoltenVK 1.4.1 does offer 1.3 — but DXVK 2.6.2 *still*
    requires `geometryShader` + `shaderCullDistance`, which only CodeWeavers' patch provides, and that patch
    lives on 1.2.10. Every combination is blocked; closing it would mean maintaining a private MoltenVK patch
    set on a newer base, which CLAUDE.md explicitly rejects. This is also why CodeWeavers still ship 1.10.3.
  - **What still works:** the DX9 routing is correct and DXVK earns its place — the defect is specific to
    **depth-compare (shadow) samplers**, so a DirectX 9 title that does not use shadow mapping renders fine.
  - **Silo-side gap this exposed:** Source games need launch arguments Steam would normally supply —
    `-game te120` (Transmissions), `-game dab` (Double Action; without it `hl2.exe` silently runs the base
    `hl2` content, which is why it produced sound), and `-windowed` for Alien Swarm. `GameConfig.customArgs`
    already exists and is applied at launch, so these are settable today; whether Silo should READ Steam's own
    launch options instead of relying on the user typing them is an open product question.

- **🔎 Round 2 of the verification sweep: the remaining assumed signals, checked against reality
  (2026-08-04, `main`; 489 tests green, zero warnings).** Two areas were still "verified by assumption".
  Both are now checked against this machine, and the report re-checks them so they cannot rot.
  - **`WineServerProbe` — CORRECT, and now proven.** It predicts
    `<tmp>/.wine-<uid>/server-<dev>-<ino>/socket`; against a live wineserver serving the real Steam bottle it
    predicted `server-100000e-38b92fa` and that is exactly the directory holding the socket. The load-bearing
    detail: this CrossOver-sourced build uses **`/tmp`, NOT `$TMPDIR`** (`$TMPDIR/.wine-501` exists but holds
    only an unrelated `bottle-<dev>-<ino>.lock`), so the candidate-root list must keep `/tmp` — do not
    "simplify" it away. `/tmp/.wine-501` also holds several STALE `server-*` dirs with no socket; requiring
    the socket file is what stops those reading as live. `isLive(SteamBottle) = true` with Steam running.
  - **`GraphicsFallback` loader-failure signatures — one confirmed, two deleted.** GPTK's
    `"Failed to dlopen D3DMetal"` is verbatim in the installed D3DMetal binary (`GFXTHandle && "Failed to
    dlopen D3DMetal"`) and in the runtime's unix-side d3d modules ✅. DXVK's `"DxvkAdapter: Failed to create
    device"` and `"Requested feature level not supported"` are both in the pinned v1.10.3 source ✅. The other
    two — `"Minimum required feature level"`, `"Maximum supported feature level: 0"` — were speculative
    "DXVK 2.x wordings" that appear **nowhere** in the version Silo ships, and the test asserting them
    supplied the strings itself. Markers that cannot fire are not a safety net but a false inventory, so both
    were removed; the test now uses the two real wordings. Re-derive from source if `DXVK_VERSION` is bumped.
  - The on-device report gained a **wineserver-probe section** and is `.serialized` so its three sections
    print in order rather than interleaved.

- **🔬 Systematic backend verification — an on-device report, and the three real bugs it caught
  (2026-08-04, `main`; 481 tests green, zero warnings).** "Do all three backends work, and does Automatic
  behave?" had no answer that wasn't an assumption. There is now an **opt-in on-device report** —
  `SILO_BOTTLE_REPORT=1 Scripts/test.sh --filter BackendReport` — that reads the REAL bottle and prints
  (a) what Automatic chooses for every installed game **and why**, and (b) what each backend **actually
  did**, from the launch logs Silo already writes. It calls the production `D3DProfile` /
  `BackendChooser` / `GraphicsFallback.classify`, so it cannot drift from what a launch does; it is
  `.enabled(if:)`-gated, so a machine with no bottle skips it (constraint #4 intact).
  - **Its first run found three defects, all in shipped code:**
    1. **`D3DProfile` absorbed redistributables shipped beside the exe.** Microsoft's C++ AMP runtime
       (`vcamp140.dll`) imports `d3d11` for GPU compute, so Bloons TD Battles 2 — a pure OpenGL title —
       profiled as D3D10/11. The real damage is on **DirectX 9**: a DX9 game bundling the MSVC redist
       would fail `isD3D9Only` and be routed away from **DXVK, the only backend that can run it**. Fixed
       with an `excludedModulePrefixes` list (`vcamp`/`msvcp`/`vcruntime`/`ucrtbase`/`api-ms-win-`/…),
       matched by prefix; engine DLLs (`UnityPlayer`, `shaderapidx9`, …) are explicitly still scanned.
    2. **DXMT's engagement signature was fiction.** `"DXMT: created Metal device"` occurs **zero times**
       in a real, working DXMT log (device created, feature level 11_1). DXMT is a **DXVK fork** and
       inherits its logger, so it prints `info: Using feature level D3D_FEATURE_LEVEL_11_1`. DXMT
       engagement had therefore **never once been detected**.
    3. **GPTK had no engagement signature at all** — success was only ever inferred from the absence of
       failure. But D3DMetal presents a **spoofed adapter**, `AMD Compatibility Mode`, which any engine
       that logs its adapter prints (`Renderer: AMD Compatibility Mode (ID=0x66af)`, Vendor ATI). wined3d
       on this stack reports the real GPU, so it is unambiguous. Positive-only → a game that never logs
       its adapter stays `.unknown`, never a false failure.
  - **Root cause of 2 and 3 — and the reason they survived: the tests built the very strings they
    asserted.** Three tests constructed a log containing `"DXMT: created Metal device"` and then checked
    that it was recognised. Circular, and it proved nothing — the same mistake that shipped the 0.4.5
    launch regression. Every replacement is pinned to **verbatim excerpts of logs Silo itself wrote** on
    this machine (`Fixtures/log_gptk_engaged_real.txt`, `log_dxmt_engaged_real.txt`,
    `log_wined3d_fallback_real.txt`). DXVK's signatures were checked against **dxvk's own source** and
    were already correct.
  - **On-device result — 3 of 4 launch logs now decisive:** GPTK → **engaged** (Bloons TD 6), DXMT →
    **engaged** (manual game, FL 11_1), and a genuine **GPTK → wined3d non-engagement correctly flagged**
    on the second manual game. DXVK reads `.unknown` on Bloons TD Battles 2 — **correct**: that game is
    OpenGL and never asked DXVK for a device.
  - **Remaining gap (honest):** DXVK's D3D path has no *game*-log proof yet. It is proven by the
    `D3D11CreateDevice` probe (feature level 11_0, M4 Pro) but no DirectX 9 game is installed, so the
    DXVK engagement signatures are source-verified, not observed in a real title.

- **🍎 GPTK 4.0 beta 2 support + a D3DMetal Metal 3 / Metal 4 selector (2026-08-04, `main`; 460 tests green,
  zero warnings).** Apple shipped `Game_Porting_Toolkit_4.0_beta_2.dmg`. Of everything that changed between
  the two betas, **exactly one thing reaches Silo**: on macOS 27+ D3DMetal now translates **DirectX 12 through
  Metal 4 by default** (beta 1 shipped it opt-in via `D3DM_MTL4=1`), with `D3DM_MTL4=0` the way back to the
  Metal 3 backend.
  - **The import/overlay pipeline needed ZERO code — and that was verified on-device, not assumed.** Ran
    `silo --import-gptk` against the real beta-2 dmg: nested "Evaluation environment" dmg mounted, all 12
    modules + `lib/external` extracted to `Runtimes/GPTK-4.0_beta_2` (name derived from the filename),
    quarantine stripped, **Apple's `com.apple.D3DMetal` signature preserved**, `version.plist` = `4.0b2`,
    `LSMinimumSystemVersion` still `14.0` (so it runs on this 26.6 box). Then drove the real
    `GraphicsLinker.overlayGPTK` against an APFS clone of the real wine runtime: pristine (4/6 wine builtins,
    no framework link) → beta 1 (6/6 dlls, 6/6 unix symlinks → `libd3dshared.dylib`, `D3DMetal 4.0b1`) →
    re-overlay beta 1 (**true no-op** — the witness works) → beta 2 (**all 6 modules byte-match beta 2,
    framework replaced, `D3DMetal 4.0b2`**). The `d3d11.dll` witness byte-compare is what lands the upgrade.
  - **`EnvFlags.metalBackend`** (`MetalBackendChoice = .auto|.metal4|.metal3` → `D3DM_MTL4=1`/`0`/nothing),
    surfaced as a `Picker` in the shared `PerformanceFlagsSection` (both settings sheets get it; no view-model
    change — `save` copies `envFlags` wholesale). **`.auto` deliberately emits nothing** — Apple's default
    depends on the GPTK version AND the OS, so `makePlan` stays pure with no OS-version probe (there is still
    none in the codebase) and no config written today can silently pin Metal 3 once macOS 27 ships. GPTK-only;
    `extra` still overrides. Tolerant decode degrades an unknown value to `.auto` rather than throwing.
  - **Why a selector and not a Bool — the CrossOver oracle.** Read out of the local CrossOver 26.2: it *does*
    bundle Apple's D3DMetal (`lib64/apple_gptk/external/D3DMetal.framework`) but at
    **`CFBundleShortVersionString = 3.0`** — a full major version behind, with no `D3DM_MTL4` and no Metal 4
    concept anywhere in the app. Silo is *ahead* of it here, so there was nothing to copy for the flag itself.
    Its *shape* still settled the modelling: CrossOver gives **backends** an Automatic-plus-members selector
    (`setGraphicsBackendAuto`/`…D3DMetal`/`…DXMT`/`…DXVK`/`…Wine`) and **features** a plain switch with an
    availability predicate (`isDLSSAvailable`/`isDLSSEnabled`, *"Requires Apple Silicon and macOS Tahoe for
    D3DMetal, macOS Sonoma for DXMT"*). Metal 3 vs Metal 4 is a backend, so it gets the selector — which also
    matches the `SyncMode` picker already in that same form section.
  - Hardened `GPTKImporter`: the runtime name (derived from a user-picked filename, then used to build
    `installDir`, which is handed to `removeItem`) now passes the same `RuntimeManager.safeRuntimeComponent`
    boundary the rest of the runtime code uses — in both `importGPTK` and `remove(name:)`. A *filename* can't
    actually express traversal (URL normalizes `../evil.dmg` → `evil`), but the explicit `name:` could.
  - **Explicitly out of scope — the bulk of the beta-1→beta-2 diff is the GPTK *SDK*, which Silo never
    compiles against**: metal-cpp 370.63.1→381.0.0 breaking changes (`MTL::SamplerReductionMode` base type,
    the `setFrontFacingWinding` typo fix, `reactiveTextureFormat` removal), the new tensor classes, MetalFX
    subrect/distortion API, `CA::MetalLayer` EDR, `NSSharedPtr` `std::hash`, Metal Shader Converter
    `IR_VERSION_PATCH` 0→1. Silo is a launcher that copies `redist/lib` and sets env vars; zero Silo code
    touches those headers. The converter dylibs inside `D3DMetal.framework/Resources` ride along verbatim in
    the existing overlay.
  - **Deferred (needs macOS 27 + an observed failure):** a reactive "Metal 4 failed → retry Metal 3" hint
    modelled on `learnedBackend`. There is no log signature to match on — GPTK success is already *silent* in
    `GraphicsFallback` — and macOS 27 isn't on this box. Building it now would be guessing.
  - **Follow-up surfaced by the CrossOver read (NOT done; independent of beta 2):** `overlayGPTK` copies
    `nvapi64` + `nvngx-on-metalfx` (they match its `nv` prefix filter), but `GraphicsBackend.gptk.dllOverrides`
    never lists them — so the **DLSS shims are overlaid and never enabled**. CrossOver exposes precisely this
    as a per-bottle "DLSS for D3DMetal and DXMT" switch, and beta 2's move to public MetalFX API makes it more
    plausible, not less. Deliberately not bundled into a runtime upgrade: it needs a DLSS-capable title to
    verify, and shipping it blind would confound the very regression triage the Metal-backend selector exists
    to enable.
  - **Left to the user:** `config.json` still has `gptkRuntimeName = GPTK-4.0_beta_1`. **Both** versions are
    installed, so Settings → GPTK → default radio is a one-click switch *and* a one-click rollback. Not
    flipped automatically — beta 2 has no on-device *render* proof here (the library has 0 games installed),
    and switching invalidates every `learnedUnderRuntime` hint, so titles that had settled onto a DXMT/DXVK
    fallback each retry GPTK once.
- **🎯 Backend detection unified + DX9 detection fixed (2026-08-04, `main`; 451 tests green, zero warnings).**
  Follow-up to an adversarial audit of the Automatic selector: the DX9 route was mostly unreachable in
  practice, and the three backends decided from separate, weaker signals. Now **one `D3DProfile` drives all**.
  - **New `D3DProfile` (`Launch/D3DProfile.swift`)** — `usesD3D9`/`usesD3D1x`/`usesD3D12`, derived by
    `scan(executable:)` from the game exe **plus the DLLs shipped beside it** (breadth-first, depth ≤2, redist
    dirs excluded, 256-file cap, memory-mapped header reads, fail-open). **This is the fix:** scanning only the
    `.exe` missed most real DX9 titles, because the renderer lives in a DLL — Source (`bin/shaderapidx9.dll`),
    Unity (`UnityPlayer.dll`), UE (`Binaries/Win64`). Those games previously went GPTK → fail → DXMT → fail →
    DXVK (3 launches); they now route to DXVK on the **first** launch. Regression-verified: crippling the scan
    back to exe-only makes the two "THE FIX" tests fail.
  - **All three decisions read that one profile.** `choose(_:is32Bit:profile:learned:)`, and
    `dxmtMightHelp`/`dxvkMightHelp` are now **pure** functions of the profile (no file I/O) instead of each
    re-reading the exe — so the forward choice and the reactive ladder can't contradict each other. The
    fallback path now does zero I/O and reuses the launch-time profile.
  - **`ExecutableResolver` no longer picks a redistributable as "the game".** It took the *largest* exe
    recursively, so a Steam install's `VC_redist.x64.exe` (~25 MB) or `UEPrereqSetup_x64.exe` could win —
    poisoning the bitness read (wrong backend) *and* rooting the profile scan in the wrong directory. Redist
    dirs + installer name prefixes are excluded, failing open if that leaves nothing.
  - **DirectX 9 under DXVK is no longer invisible.** Every DXVK signature was d3d11-only, so a DX9 game — the
    whole point of the backend — was silent whether it worked or died (`.unknown`, status "Launched", no
    learning). Read out of the DXVK 1.10.3 source and verified on-device in BOTH directions: engaged =
    `Device properties:` (logged by `DxvkAdapter::createDevice` AFTER `vkCreateDevice` succeeds, on the path
    SHARED by d3d9/d3d10core/d3d11); failed = `DxvkAdapter: Failed to create device` (the `DxvkError` message
    d3d9's `CreateDevice` catch logs verbatim).
  - **DirectX 8 no longer gets a false failure.** Nothing translates d3d8 (DXVK ships none; wine's builtin
    d3d8 sits directly on wined3d, bypassing d3d9), so wined3d IS correct — but its renderer line tripped the
    generic signature, producing "couldn't drive your graphics" + a pointless reroute. `isD3D8Only` now makes
    both ladder gates refuse and `handleGraphicsFallback` stay silent. (A `d3d8to9` wrapper imports d3d9, so a
    wrapped DX8 game correctly becomes a DX9 title → DXVK.)
  - **Vulkan-native games route to DXVK** (`isVulkanNative`) — not for D3D translation (they need none) but
    because only the DXVK runtime ships a working MoltenVK; the GPTK path would hand them the stock one.
  - Tests: new `D3DProfileTests` (sibling-DLL, subdirectory, redist exclusion, mixed-API, DX8, d3d8to9,
    Vulkan-native, unknown, garbage) + resolver redist cases; `BackendChooserTests` ladder gates rewritten as
    pure profile tables; a DX8 no-false-failure VM test built as a **contrast** (a D3D11 control must complain
    on the same log line) so it cannot pass vacuously — verified to fail when the guard is removed.
- **🌋 DXVK / Vulkan — third graphics backend, Phase 2 model threading (2026-07-26, `main`; 430 tests green).**
  Adding DXVK (D3D9/10/11 → Vulkan → MoltenVK → Metal) as a third backend so **DirectX 9** games (which
  neither GPTK nor DXMT can translate — today they black-screen on wined3d) and the D3D10/11 titles the Metal
  backends can't run get a mature compatibility path. Mirrors CrossOver 26, which ships DXVK as its Vulkan
  tier below D3DMetal. Plan: `~/.claude/plans/silo-has-one-big-rippling-quail.md`; routing decided **DX9-first
  + deep fallback** (GPTK > DXMT > DXVK for DX10/11; DXVK first for DX9), provenance **from-source DXVK +
  patched MoltenVK** (never a vendored prebuilt). **DXVK packaging decided NATIVE/upstream (patch-free), NOT
  CrossOver's builtin:** upstream DXVK has no wine-builtin build without CX patches, so Silo runs stock DXVK
  as native — d3d dlls seeded into the prefix `system32`/`syswow64` with a `=n` override — on the **base
  runtime** (no clone, nothing overlaid into `lib/wine`), reusing the `installDXMTPrefixLoaders` pattern.
  - **On-device discovery (the big de-risk):** Silo's from-source wine ALREADY carries the full Vulkan→Metal
    substrate — `winevulkan`, the winemac Vulkan backend in `win32u.so` that loads a driver via `CX_LIBVULKAN`,
    and a **bundled stock MoltenVK 1.4.1** at `lib/silo-bundled/libMoltenVK.dylib`. So DXVK needs only its PE
    dlls seeded into the prefix + `=n` overrides + `CX_LIBVULKAN` pinned at that MoltenVK. (CrossOver 26.2's own
    DXVK = `d3d9`/`d3d10core`/`d3d11` PEs for both ABIs, no dxgi/d3d12/`.so`, but built builtin; its MoltenVK
    ~1.2.10 is heavily patched for geometry-shader + transform-feedback — the stock-vs-patched question Phase 0's
    render test settles.)
  - **Phase 2 (landed):** `GraphicsBackend.dxvk` + `GraphicsChoice.dxvk` (all 9 exhaustive switches);
    `BackendConfig.dxvkLibDirPath`/`dxvkRuntimeName` + `libDir(.dxvk)` + `dxvkSupports32Bit` (32-bit DX9 is a
    capability GPTK structurally lacks); `RuntimeVariants.prepare(.dxvk)` returns the base wine (no clone);
    `GraphicsLinker.installDXVKPrefixLoaders` (seeds d3d9/10core/11 into the prefix — native, `=n`);
    `LaunchOrchestrator` seeds + forces `=n` + exports `CX_LIBVULKAN`; `EnvFlags`/`GraphicsFallback` made
    exhaustive (real DXVK log signatures captured in Phase 0). DXVK ships + seeds its OWN `dxgi` (upstream
    d3d11 is coupled to it — only CrossOver's patched build reuses wine's builtin dxgi). Compiles + unit-tests
    with ZERO runtimes (constraint #4); +19 tests. **DXVK appears in the graphics picker but has no installer
    yet** → an explicit pin honestly throws `backendNotConfigured` until Phase 3 (install/Settings) lands.
  - **Phase 1 (landed):** `versions.env` pins `DXVK_REPO=doitsujin/dxvk` + `DXVK_VERSION=v2.6.2` (reuses the
    DXMT `LLVM_MINGW_VERSION`); `Scripts/build-dxvk.sh` + `.github/workflows/build-dxvk.yml` cross-compile
    upstream DXVK (meson + llvm-mingw, both ABIs, cherry-pick d3d9/d3d10core/d3d11/dxgi) → `dxvk.tar.xz`
    (+`.sha256`), tag `dxvk-<ver>-cx<ver>`, chainable from `wine-autoupdate.yml`. **DXVK needs NO Metal
    toolchain / Wine install** (pure Windows-PE cross-compile), so `build-dxvk.sh` runs on this CLT-only box.
    **✅ VALIDATED FOR REAL:** ran `build-dxvk.sh` end-to-end here — cross-compiled DXVK v2.6.2 → `dxvk.tar.xz`
    with `{x86_64,i386}-windows/d3d9,d3d10core,d3d11,dxgi.dll` (confirmed PE32+/PE32). Real artifact in hand
    for the Phase 0 spike.
  - **Phase 3 (landed):** `DXVKInstall` model; `RuntimeManager.installDXVK`/`locateDXVKLibDir` (d3d9+d3d11
    signature — excludes a DXMT tree)/`installedDXVK`/`matchedDXVKRelease`; `RuntimeKind.dxvk`;
    `DXVKManagerView` + a "DXVK" Settings tab; `AppEnvironment.dxvkRuntime` wiring (+ `dxvkReady`, and
    `runFullSetup` installs DXVK best-effort so the Automatic DX9 path works out of the box);
    `BackendSettingsViewModel.applyDXVKLibDir`/`clearDXVKDefault`. +3 tests, 433 green. DXVK is now installable
    end-to-end (the graphics picker's DXVK pin resolves once a runtime is installed).
  - **Phase 4 (landed):** DX9-first Automatic routing — `BackendChooser.choose` gains an `isD3D9Only` signal
    (`BackendChooser.isD3D9Only` reads the PE imports: d3d9 and NONE of d3d10/11/12 → route to DXVK, the only
    DX9 translator, bitness-independent); computed off-main in `play`/`playManual` for `.auto` only.
    Multi-target reactive learning generalized GPTK → DXMT → DXVK (`fallbackAlternative` + `learn` +
    `dxvkMightHelp`; `learnedBackend` now holds `.dxmt` OR `.dxvk`, DXVK terminal). `graphicsFallbackMessage`
    steers to the best installed alternative (install-aware). `bitnessRefusal` guards 32-bit DXVK.
    `GraphicsFallback`'s wined3d signal reconfirmed valid for DXVK. +8 tests incl. a full DX9-Steam-game →
    native-DXVK integration test (base runtime, `=n`, `CX_LIBVULKAN`, seeded dlls). 438 green, zero warnings.
  - **✅ Phase 0 DONE — DXVK RENDERS ON SILO'S OWN WINE (2026-08-04, on-device, Apple M4 Pro).** Proved
    headlessly with a cross-compiled `D3D11CreateDevice` probe run in a throwaway prefix seeded exactly like
    `installDXVKPrefixLoaders` + `=n`: **`PROBE_RESULT hr=0x00000000 featureLevel=0xb000`** — a real D3D11
    device at **feature level 11_0** through DXVK → `winevulkan` → MoltenVK → Metal. No DX9 game needed. Two
    findings, both fixed in this commit:
    - **ROOT CAUSE — the bundled MoltenVK, not DXVK/winevulkan.** A **STOCK** MoltenVK (the Homebrew
      `molten-vk` the wine build bundles, driver `0.2.2209`) **cannot create a D3D device at ANY feature
      level** — not even 9_1, on either DXVK 1.10.3 or 2.6.2. A **PATCHED** MoltenVK (driver `0.2.2018`,
      `Vulkan: 1.2.290`) works instantly. Isolated by a 5-way matrix (our DXVK on CrossOver's wine ✅, on
      Silo's wine with the patched dylib ✅, with the stock dylib ❌ — so Silo's winevulkan was exonerated).
      → `versions.env` pins `MOLTENVK_REPO`/`MOLTENVK_VERSION`; `build-dxvk.sh` + `build-dxvk.yml` now build
      MoltenVK from Khronos source and ship it in the artifact as `lib/libMoltenVK.dylib`. DXVK pin moved to
      the **validated v1.10.3** (2.6.2 was only ever tested on the broken stock driver — re-test before bumping).
    - **🐛 BUG: `CX_LIBVULKAN` was a NO-OP.** `DYLD_PRINT_LIBRARIES` proved wine ignored the absolute path and
      loaded `lib/silo-bundled/libMoltenVK.dylib` regardless — the Vulkan driver is resolved by **dyld NAME
      lookup**. → `makePlan` now prepends the DXVK runtime's own `lib` dir to `DYLD_FALLBACK_LIBRARY_PATH`
      (new `URL.dxvkMoltenVKDir`) instead of exporting `CX_LIBVULKAN`; tests updated to assert the ordering.
    - **Real engagement signatures captured** → `GraphicsFallback.engagementSignatures(.dxvk)` =
      `"Using feature level D3D_FEATURE_LEVEL"` (version-robust), and `loaderFailureSignatures(.dxvk)` covers
      both the 1.x (`Requested feature level not supported`) and 2.x (`Minimum required feature level`,
      `Maximum supported feature level: 0`) failure wordings. +3 tests off the verbatim captured logs.
  - **Still pending (needs a real game, not the probe):** a DX9 title rendering end-to-end through Silo's UI,
    and confirming the prefix-seeded native dlls stay dormant for the co-resident Steam client (GPTK/DXMT
    games already force `=b`); if the client picks them up, add `d3d9,d3d10core,d3d11,dxgi=builtin` to
    `BottleDefaults`. Also: CI has never run `build-dxvk.yml` (the MoltenVK step is untested on a runner).
- **🎮 Game-controller support: re-enable SDL in the Wine build (2026-07-26, `main`; 416 tests green — CODE
  DONE, needs a new `wine-cx-*` CI release + on-device controller verification).** Controllers didn't work
  because Wine was built `--without-sdl` and `libSDL2` was stripped on install (M75→M80) — a real fix for a
  recurring off-main-thread `NSWindow`/NSAlert abort when `winebus.so` dlopens libSDL2. Investigation (vs the
  local CrossOver install, our config oracle) found the abort was a property of the **generic Homebrew
  libSDL2**, not SDL: CrossOver bundles **SDL 2.30.12 x86_64**, sets **no** SDL hints, and its bottles set
  **no** winebus registry keys — it relies purely on winebus's compiled-in defaults (`Enable SDL=1`,
  `Map Controllers=1`, `DisableHidraw=0`); `Map Controllers` is what remaps *any* pad to XInput ("just
  works"). Silo's `winebus.so` already contained Wine's native **IOHID** backend (never SDL-linked), so it
  never crashed and gives Xbox pads XInput today — but lacked SDL's broad mapping. Since Silo + CrossOver
  share the same CrossOver-FOSS winebus source, mirroring CrossOver's exact SDL is the evidence-based fix. One
  x86_64 SDL covers 32- + 64-bit games (winebus.so is the x86_64 unix-side driver). Changes:
  - `versions.env`: pinned `SDL_VERSION=2.30.12` (build-input only; not mirrored to `Versions.swift`).
  - `build-wine.sh` + `build-wine.yml`: build the pinned SDL from libsdl-org source (cmake, x86_64), flip
    `--without-sdl` → `--with-sdl` pointed at it; drop the Homebrew `sdl2` dep.
  - `bundle-wine-dylibs.sh`: bundle our built `libSDL2-2.0.0.dylib` into `lib/silo-bundled` (via
    `SILO_SDL_DYLIB`) — winebus dlopens it by leaf name off `DYLD_FALLBACK_LIBRARY_PATH`.
  - `RuntimeManager`: removed `stripBundledSDL` (call + fn + test) so the bundled SDL survives install.
  - No winebus registry work + **deliberately no `xinput/dinput` DLL overrides** — CrossOver relies on Wine's
    builtin defaults + SDL Map Controllers; adding overrides would deviate from that proven template.
  - **On-device-unverified (needs a fresh CI `wine-cx-*` release built with these scripts):** the crash gate
    (no NSWindow abort with 2.30.12), controller enumeration, and the non-Xbox→XInput parity win. Contingency
    if it still aborts: `SDL_JOYSTICK_MFI=0` / `SDL_VIDEODRIVER=dummy` in the launch env.
- **🔎 Add-via-installer now infers games from the installer's own Start-Menu shortcuts (2026-07-14, `main`;
  417 tests green).** The failure that motivated this: a user ran an installer, then hand-picked a bare `.exe`
  (`Browser.exe`) that needs args + a working dir it couldn't know — blank window. CrossOver "just works"
  because it never asks you to pick an exe: it launches the installer's `.lnk` (`wine --start …`), which
  carries target + `WORKING_DIR` + `ARGUMENTS`. Silo now reads those shortcuts itself (keeps its direct-exec
  launch model + per-game log/backend control, unlike delegating to `wine start`). New pieces:
  - **`ShellLink`** (`PE/ShellLink.swift`) — clean-room MS-SHLLINK parser (target via LinkInfo `LocalBasePath`,
    NAME/WORKING_DIR/ARGUMENTS/ICON from StringData), Foundation-only, bounds-safe → `nil` on junk (mirrors
    `PEIcon`). Fixture = the real `GravityMark 1.89.lnk`.
  - **`BottleShortcuts`** (`Launch/BottleShortcuts.swift`) — scans a bottle's Start-Menu/Desktop for `.lnk`s,
    maps `C:\…` → `drive_c` host paths, filters uninstallers (Uninstall*/msiexec/Inno `unins*`), dedups.
  - **`ManualGame`** decouples identity from bottle: `bottleID` (tolerant-decoded → defaults to `id`) so N
    shortcuts from ONE install share ONE prefix (N library entries, not N installs); `workingDirectory` (URL?)
    honored by `makePlan` (cwd override). Bottle deletion is now **ref-counted** (only when the last entry
    using it is removed). `addManualGame` gained `bottleID`/`workingDirectory`/`customArgs`.
  - **Add sheet**: the installer now runs **blocking** (`LaunchOrchestrator.runInstaller` → `runner.run`, not
    `spawnDetached`; returns `ProcessResult` — an installer is transient setup, like the license-bearing
    component installers). Its exit when the user closes the window is the deterministic "install done" signal:
    Silo auto-scans + pre-selects the discovered shortcuts right then, so the **Add button lights up blue with
    zero extra clicks** (no manual "Find" button, no window-focus/polling heuristics — a small "Rescan"
    fallback covers the rare installer that exits before writing its shortcuts). Adding creates one
    `ManualGame` per pick, all sharing the install bottle. **Installer-path only** — a directly-chosen
    ready-to-run `.exe` is unchanged (no scanning).
  - Fixed a latent bug: the settings-sheet "Run Installer in this bottle" used `game.id` not `game.bottleID`.
  On-device-unverified: the SwiftUI picker end-to-end (parser + discovery are unit-tested against the real
  `.lnk`; the resolved launch = exactly what `run_browser.bat` runs).
- **🧩 Installer picker accepts `.msi` — and the launch path actually runs it (2026-07-14, `main`; 407 tests
  green).** The "Run Installer" pickers (Add-manual-game + manual-game settings) restricted `NSOpenPanel` to
  the `exe` UTType, so `.msi` packages were greyed out. And even a selected `.msi` couldn't run: `makePlan`
  did `wine <path>`, but a `.msi` is data, not a PE — wine can't exec it. Two-part fix: (1) `chooseExecutable`
  gained an `installer:` opt-in that adds the `msi` type to the two installer pickers only (game-target
  pickers stay `.exe`-only — a launch target must be a PE image); (2) `makePlan` routes an `.msi` target
  through the bottle's builtin `msiexec /i`, addressing the package via its `Z:` (unix-root) DOS path (argv,
  no shell → spaces need no quoting). `msiexec.exe`/`msi` are already `=builtin` in `BottleDefaults`, so wine's
  own msiexec handles it. Pure `invocation(for:)`/`dosPath(for:)` helpers, table-tested (msi→msiexec incl.
  DOS-path/spaces/appended-args; exe passthrough, case-insensitive). Surfaced while prepping a GravityMark
  D3D12 GPTK-vs-CrossOver benchmark — GravityMark ships as a `.msi`.
- **🎛️ Manual games now use the Automatic graphics backend too (2026-07-14, `main`; 402 tests green).** Manual
  (non-Steam) games previously took an explicit `GraphicsBackend` (`.gptk`/`.dxmt`, no Automatic) — a
  deliberate asymmetry, now reversed per the user. `ManualGame.backend: GraphicsBackend` → `graphics:
  GraphicsChoice` (default `.auto`), resolved forward by the SAME `BackendChooser.choose` `play` uses (32-bit →
  DXMT, else GPTK). `BottleResolver.manual` now takes the resolved backend explicitly (like `steam(backend:)`);
  `playManual` mirrors `play`'s resolution + 32-bit refusals. The settings sheet + Add sheet use the shared
  `GraphicsChoice` picker (Automatic/GPTK/DXMT); `BackendTag` shows `Auto`/`GPTK`/`DXMT`. **Kept SIMPLE per the
  user: forward Automatic only — manual games do NOT get the reactive learned-DXMT hint** (that machinery stays
  Steam-only; a GPTK failure on an Automatic manual game surfaces the honest "switch to DXMT" message rather
  than auto-rerouting). Tolerant Codable migrates an old explicit `backend` → the matching explicit choice;
  a config with neither key → `.auto`. Bonus UX win: a 32-bit manual game added with the default now routes to
  DXMT automatically instead of the old default-GPTK → refusal. Tests: migration + both Automatic-split paths.
- **🔗 Re-added "Create Desktop Shortcut" — as a deep-link, for BOTH game kinds (2026-07-14, `main`; 399 tests
  green).** The old (removed 2026-07-10) shortcut snapshotted a `LaunchPlan` into a standalone `.app` that
  `exec`'d wine directly — which went stale, needed DXMT prefix pre-seeding (`prepareGraphics`), read "wine"
  in the Dock, and couldn't serve Steam titles (no co-resident client). Rebuilt on a **`silo://` URL scheme**
  instead: a shortcut `.app` just `open`s `silo://play/steam/<appID>` or `silo://play/manual/<uuid>`, so the
  running/relaunched Silo resolves the backend (Automatic/learned-DXMT), prefix, and Steam client **fresh at
  click time** — correct forever, and works for Steam **and** manual games. New: `SiloDeepLink` (pure
  parse/build), `GameShortcut` (builds an `LSUIElement` agent `.app`, per-game bundle id, sanitized filename),
  `AppEnvironment.handleDeepLink`/`route` (+ a pending-link queue for cold-launch before the library loads),
  `SiloApp.onOpenURL`, `CFBundleURLTypes` in `Info.plist.template`, `GameLibraryViewModel.makeShortcut(for:)`
  ×2, and a "Create Desktop Shortcut" menu item on both tiles (best-effort icon: PE icon for manual, Steam
  header art for Steam). No `prepareGraphics`/prefix-seeding needed — the whole class of problems is gone.
  On-device-unverified: the LaunchServices scheme registration + `onOpenURL` delivery (needs the assembled,
  registered `.app`; the plist is `plutil`-clean and the pure logic is unit-tested).
- **🧹 Post-change review sweep (2026-07-13, `main`; 384 tests green).** Two adversarial review agents over the
  session's changes (switcher + Dock removal). Verdict: Dock removal left NO rot; the PE parser and switcher
  state machine are bounds-safe / fail-open / correct. Fixed the one real finding + closed a test gap:
  - **Bug (medium): `GameSettingsViewModel.learnedBackend` misreported a stale hint.** It gated only on
    `graphics == .auto`, not the runtime match `play` applies — so after a GPTK upgrade the sheet showed
    "Automatic is using DXMT" while the game actually re-probed GPTK. Now takes the current `gptkRuntimeName`
    (via `AppEnvironment.makeGameSettings`) and mirrors the launch gate. +test.
  - **Test gap: legacy VA-format delay import.** `PEFixture.withDelayImports` gained a `legacyVAImageBase`
    option; new test covers the `nameField &- imageBaseLow` (grAttrs bit0=0) branch.
  - Tightened the `save()` hint-reset comment (it overclaimed re-probe on an already-Automatic Save).
  - Accepted by design (not changed): the inert stale hint left in `config.json` (ignored everywhere), the
    import-dir-not-gated-on-`numDirs` fail-open path, DXMT engagement precedence, and lingering inert monitors.
- **🗑️ Removed the Dock-tile-naming feature (`DockAppBundle`) (2026-07-13, `main`; 382 tests green).** Steam
  (and games) show a Dock tile named "wine". The Phase-3 `DockAppBundle` `.app`-wrapper (below) never fixed
  that — it named only the windowless launcher process Silo spawns, while Steam's window-owning children (the
  `explorer` virtual desktop + CEF `steamwebhelper`, spawned by wine via `WINELOADER`) stayed "wine". A
  CrossOver-style co-located named-loader retry also failed (wine resolves the loader symlink back to its real
  name "wine"; the winemac driver is byte-identical to CrossOver's, so it's launch-side, but neither the
  wrapper nor the named loader reaches the children). Per the user, not worth the complexity for a cosmetic
  tile — **removed entirely**: deleted `DockAppBundle`(+tests), `Silo.pinWineLoader`, `AppPaths.dockAppsDir`,
  `LaunchOrchestrator.{DockIdentity,launchVia}`, and the `dock:` params; `launchSteam`/`launchInBottle`/
  `launchManualGame` now spawn the wine loader directly. Tests that used `WINELOADER` (set only as a wrapper
  side-effect) as the runtime proxy now assert on the spawn `executable`.
- **🔎 Switcher hardening: positive engagement + delay-load imports + re-probe UX (2026-07-13, `main`; 388
  tests green).** Three follow-ups from the honest post-Part-A review:
  - **#1 Positive engagement (`GraphicsFallback`):** detection was inference-from-absence. Added
    `Status.engaged` + backend-keyed `engagementSignatures` — DXMT logs `DXMT: created Metal device`, so a DXMT
    launch is now POSITIVELY confirmed (engagement wins over a later stray wined3d line; the monitor tears its
    watch down on engagement → no false "DXMT couldn't drive"). GPTK/D3DMetal success is SILENT in winediag
    (no positive line exists), so a healthy GPTK launch stays `.unknown` — documented, not faked. (Exact DXMT
    string to reconfirm on-device.)
  - **#3 Delay-load imports (`WindowsExecutable`):** `importedDLLs` walked only the regular import directory,
    so a title that DELAY-loads `d3d12`/`d3d9` (common) looked import-less and `dxmtMightHelp` fell through to
    its permissive path. Now also walks the delay-load directory (index 13, 32-byte `ImgDelayDescr`, RVA name
    format + legacy-VA fallback), gated on `NumberOfRvaAndSizes`. `PEFixture.withDelayImports` + tests.
  - **#4 Re-probe UX (`GameSettingsSheet`):** a learned-DXMT game shows as "Automatic," so the sheet now
    surfaces "Automatic is using DXMT — GPTK couldn't run this game." + a **Re-probe GPTK** button
    (`GameSettingsViewModel.reprobeGPTK`) that clears the hint immediately (no two-step dance).
  - **#5 resolved by POLICY (user, 2026-07-13):** "GPTK can be considered always faster than DXMT — use it
    unless it doesn't work." So there's no perf-ranking to build; GPTK is the defined-preferred backend and
    DXMT is strictly a fallback (32-bit, or a proven GPTK failure). Made explicit in `BackendChooser`'s doc;
    the switcher already implements it. **#2 skipped (user):** avoiding the wasted first GPTK launch would
    need a per-title compat DB with no 64-bit data to seed it.
  - **Still pending:** Part B on-device signature capture (real DXMT-failure + reconfirm the DXMT-engaged
    string) needs one real game launch through Silo.
- **🧠 Automatic backend switcher: learned-hint split + GPTK re-probe (2026-07-13, `main`; 381 tests green).**
  Part A of the switcher-improvement plan. The reactive GPTK→DXMT downgrade previously overwrote the user's
  `graphics = .auto` with `.dxmt` — permanent, indistinguishable from a manual pin in the settings UI, and a
  GPTK runtime upgrade never re-tried GPTK. It now records a SEPARATE, re-evaluable hint:
  - **`GameConfig.learnedBackend` + `learnedUnderRuntime`** (new, tolerant-decode, `encodeIfPresent`): `.auto`
    survives, the sheet still shows "Automatic." `BackendChooser.choose(_:is32Bit:learned:)` consults the hint
    only for a 64-bit Automatic launch (explicit pin wins; 32-bit → DXMT regardless).
  - **GPTK re-probe:** `play` drops a stale hint when `config.learnedUnderRuntime != backend.gptkRuntimeName`
    (a GPTK upgrade may fix the title), so GPTK is re-tried; `learnDXMT`→`learnBackend` stamps the current
    `gptkRuntimeName` when it learns. Thrash is impossible (a learned game gets `chosen == .dxmt` → not eligible
    to re-learn).
  - **Hint reset:** `GameSettingsViewModel.save` retires the hint only when the user actually changes the
    graphics picker (an unrelated Save keeps it).
  - Full offline state-machine coverage: `BackendChooser`/`GameConfig`/`GameLibraryViewModel`/`ViewModel` tests
    (rewrote `autoReactiveSwitchToDXMT` to assert `.auto` preserved + `learnedBackend == .dxmt`; +7 new cases).
  - **Part B deferred (on-device capture):** real DXMT-specific failure + positive "GPTK engaged" log
    signatures for `GraphicsFallback`. The box has a working bottle + all 3 runtimes but **no per-game log yet**
    (only `steam-bottle.log`, where the Steam client runs wined3d/Vulkan — confirming a game needs its
    `d3d11=builtin` override to make the wined3d signal trustworthy). Capture needs one real game launch.
- **✂️ Setup: dropped the warm-up progress % (2026-07-13, `main`; 373 tests green).** The "Steam is updating
  itself — N%…" counter was parsed out of Steam's own updater log (`Downloading update (X of Y KB)`), but the
  fraction was unreliable and not worth the complexity — removed the whole mechanism. `WarmUpPhase.downloading`
  no longer carries a fraction; `SteamBottle.updateState()` → `isUpdateCommitted() -> Bool` (kept the one
  reliable signal — the `Update complete` marker the warm-up waits on); `SteamBottleViewModel.warmUpFraction`
  gone; both progress bars (onboarding + General settings) are now plain indeterminate. Status reads simply
  "Steam is updating itself…". No behaviour change to the warm-up's completion logic.
- **✍️ Message review — one consistent voice (2026-07-12, `main`; 373 tests green).** Went over every
  user-facing status/error string. Unified the error voice to `"Couldn't <verb>: <detail>"` across all VMs
  (was a mix of that and `"<X> failed:"` — RuntimeVM/GPTKVM/BackendVM/installer now match GameLibrary/relocation;
  the top-level `"Setup failed:"` outcome is the one intentional exception). Shortened the last verbose lines
  (the exFAT-drive warning, the mid-move / drive-not-connected relocation messages) and aligned
  "Bottles drive not connected." everywhere. Progress = `"<Verb>ing …"`, success = terse past tense, prompts =
  short imperative.
- **⏬ Setup: download EVERYTHING at "Set up" in the background; dropped the download cache (2026-07-12, `main`;
  373 tests green).** Rebuilt the setup download flow per the user's spec. Previously only core fonts were
  prefetched, so Source Han Sans (~360 MB) only started downloading when its install step arrived — blocking
  there for minutes while the status misleadingly read "Installing Asian Fonts…".
  - **New `SetupDownloads`** (`Sources/SiloKit/Steam/SetupDownloads.swift`): the moment "Set up" is pressed,
    `SteamBottleViewModel.setUp` calls `bottle.startSetupDownloads()`, which kicks off EVERY component's
    artifacts (core fonts, SHS, d3dcompiler cabs, MSVC redist) concurrently into a fresh temp dir — so the slow
    ones overlap the Steam download + wineboot + the earlier install steps. It skips components already
    installed (a re-run doesn't re-download 360 MB), and SHA-verifies the pinned artifacts (core fonts, cabs).
  - **Download separated from install:** `installCoreFonts`/`installSourceHanSans`/`installD3DCompiler47`/
    `installVCRedist` now `await` their artifact from `SetupDownloads` and install it (staging into `drive_c`
    where Wine needs a `C:\…` path), instead of downloading inline. `provisionComponents` awaits each step's
    download, narrating **`.downloading`** ("Downloading <X>…") when it's still in flight, then **`.installing`**
    — exactly the "show downloading instead of a slow installing" the user asked for.
  - **Cache removed:** deleted the persistent `AppPaths.downloadCacheDir` + `cachedCoreFontExe`/`prefetchCoreFonts`
    (the user found it needlessly complex + prone to stale installers). The temp dir is wiped at the start of
    every run and removed on `cleanup()` — always fresh, never a stale installer.
  - `LockedBox.mutate` added (atomic Set insert). Tests: install methods take a `downloads`; a direct
    `SetupDownloads` test (fetch + SHA-verify + temp cleanup) replaces the old cache test; also fixed a
    pre-existing latent test that did a real 20 s network download (now fully stubbed → suite runs in ~1 s).
    **On-device-unverified** (shares the setup path caveat).
- **✂️ Shortened + homogenised user-facing status messages (2026-07-12, `main`; 373 tests green).** Trimmed the
  verbose, self-explanatory status lines to a consistent house style — progress as `"<Verb>ing …"` ("Creating
  bottle…", "Downloading Steam client…", "Installing Asian Fonts…"), success as a terse past-tense sentence,
  errors as `"Couldn't … ."` / `"… failed: <detail>"`. Setup got the biggest cut (dropped the "one-time, this
  can take a few minutes", the multi-clause ready/paused copy, and the wordy license line — now "Accept the
  <X> license — ⌘-Tab if it's behind Silo."). Also trimmed the library launch-guard / uninstall / 32-bit /
  play-date / retina / "no build published" lines. All substrings the tests pin were preserved (no test copy
  changes). The already-terse per-title graphics-fallback messages were left as-is.
- **🪟 Setup: REMOVED the installer-window focuser; rely on a ⌘-Tab hint instead (2026-07-12, `main`; 373 tests
  green).** Wine setup windows (Core Fonts EULA, MSVC redist, Steam) open BEHIND Silo, and reliably raising them
  proved unachievable from Silo's side: a `Process`-forked Wine app doesn't self-activate, and macOS's
  focus-stealing guard refuses cross-app activation (even the cooperative `NSApp.yieldActivation`). Three
  attempts (launch-notification, poll, KVO on `runningApplications` — all + cooperative activation) didn't work;
  the durable fix would be winemac.drv-side (self-activating the window), a Wine-build change deferred until
  it's worth it. So `InstallerWindowFocuser` (+ its `GuidedInstallFocusing` protocol, the VM's `focuser`/`wineRoot`,
  and the arm/disarm wiring) is **deleted** — not worth the complexity for a ⌘-Tab-able window. The user-guided
  component status now tells the user a license window opened and to press ⌘-Tab / click it in the Dock if it's
  behind Silo (they're looking at Silo when it is, so they see the hint). Net −2 files, simpler setup VM.
- **🔎 Setup logical sweep + fixes before the on-device test (2026-07-12, `main`; `swift build` clean, 375
  tests green).** Two fresh-eyes audits of the whole setup path (`runFullSetup` → `setUp` → `provisionComponents`
  → warm-up) confirmed the happy path is sound; fixed the defects most likely to bite an on-device run:
  - **VC-redist no longer hard-fails on a weird Wine exit code (top on-device risk).** It marked success on
    `{0,3010,1638}` and treated EVERYTHING else — including a non-standard code an actually-completed installer
    can return under Wine — as a fatal `componentCancelled`, halting setup before Steam and re-failing every
    run (the SAME exit-code unreliability that just broke Core Fonts). Now only a real cancel (1602/1223) is
    fatal; any other outcome is best-effort (unmarked, re-prompts, continues to Steam).
  - **Core-fonts license shows on the first AVAILABLE font**, not a hard-coded index 0 — so a failed download of
    andale32 no longer silently skips the license while the rest install. And a DECLINE now installs NO core
    fonts (they share one license) and stops best-effort, instead of installing the rest.
  - **Warm-up settles after setUp's force-quit** before its fresh launch (reuses `warmUpForceQuitSettle`; 0 in
    tests), so the update client doesn't race the wineserver reaping the killed installer procs.
  - **The background font prefetch is cancelled on an early setUp failure** (defer), so it can't outlive setUp
    and race a re-run's prefetch/install on the same cache.
  - Tests +2 (VC-redist unknown-code best-effort; license-on-first-available-font). **Deferred NITs** (noted,
    low-risk): `hasCoreFonts` keys on Arial only (a failed arial32 re-runs the font install each setup — wasteful,
    not broken); d3dcompiler destroy-before-verify on a resume (self-heals); a config-save failure surfacing a
    misleading "Set up Wine first." Still shares the Core Fonts path's on-device-unverified caveat.
- **⚡ Setup: prefetch the core fonts in the background at "Set up" (2026-07-12, `main`; `swift build` clean,
  373 tests green).** Follow-up to the Core Fonts fix — the font installers now download the MOMENT "Set up" is
  pressed, into a persistent `paths.downloadCacheDir` (under `supportDir`, so it works before the prefix exists
  and survives across runs), overlapping the Steam download + wineboot instead of stalling the Core Fonts step.
  New `SteamBottle.prefetchCoreFonts()` (best-effort; no-ops when `hasCoreFonts`) + a shared `cachedCoreFontExe`
  fetch-or-cache primitive that both the prefetch and `installCoreFonts` consume — so each font downloads at
  most once (HTTPS-guarded, SHA-verified). `SteamBottleViewModel.setUp` kicks it off up front and `await`s it
  just before the component phase (warm cache ⇒ no wait there, no double-download) — surfacing a "Downloading
  core fonts…" status there ONLY if the prefetch is still running (a `LockedBox` completion flag), so a warm
  cache skips the flash. The user-guided component
  narration is now the short "Accept the … license in the window that opens…" (the "downloading first" text is
  obsolete now the download is prefetched). Shares the Core Fonts fix's on-device-unverified caveat.
- **🩹 Fix: Core Fonts setup step (regression in 0.3.5) (2026-07-12, `main`; `swift build` clean, 372 tests
  green).** A user hit two problems at the Core Fonts step during a real on-device setup:
  - **Accepting the license was misread as a cancel → setup halted.** The IExpress core-font installers return
    a NON-ZERO exit code even on Accept under Wine (winetricks never runs them for exactly this reason — it
    extracts them), so the exit-code check (`result?.succeeded`) falsely tripped `componentCancelled`. Reworked
    `installCoreFonts`: every font is extracted to Silo's own dir via `/C /T` (reliable under Wine), the FIRST
    runs WITHOUT `/Q` so IExpress shows Microsoft's license once, and accept-vs-decline is read from whether
    the `.ttf` actually extracted — a decline now just skips that font (best-effort), it never fails setup. Core
    Fonts no longer uses `componentCancelled` (VC-redist / Steam still hard-stop on cancel, via their reliable
    MSI/installer exit codes).
  - **Confusing "Accept the license" message** appeared minutes before the window (during the font download).
    The user-guided component narration now says the license window will open shortly and may take a moment to
    download first.
  - **⚠️ On-device-unverified (Wine absent on the dev box):** the logic is unit-tested, but the Wine-specific
    behavior — `/C /T` (no `/Q`) showing the license + extracting the `.ttf` on Accept — needs a real Set up run
    to confirm before shipping a 0.3.6. Worst case it extracts silently (license not shown) but setup still
    completes; it can no longer falsely block.
- **🔐 Supply-chain integrity — third-party downloads now content-pinned (2026-07-12, `main`; `swift build`
  clean + zero warnings, 372 tests green).** Closes the remaining production gate from sweep #2: the artifacts
  Silo downloads and then EXECUTES under Wine are now verified against pinned SHA-256 before they run, so a
  compromised mirror/CDN can no longer feed the prefix malicious code.
  - **Core fonts pinned.** `Silo.coreFontSHA256` pins all 11 self-extracting `.exe`s (winetricks' published
    `load_corefonts` digests, cross-checked here against the live SourceForge **and** pushcx bytes — both
    matched). `SteamBottle.installCoreFonts` verifies each download before executing it; a tampered/corrupt
    mirror falls through to the other mirror, and if neither verifies the font is dropped (never run). The
    pushcx GitHub fallback is now safe to keep (it's winetricks' own primary mirror, and the pin makes the
    source immaterial) — so it stays, for resilience, rather than being removed.
  - **Bugfix found while pinning:** the core-font list had `webdings32`, but the real corefonts filename is
    `webdin32` — `webdings32.exe` 404s on both mirrors, so Webdings never installed. Fixed to `webdin32` (+
    its verified pin).
  - **d3dcompiler cabs pinned.** `Silo.d3dCompiler47{X64,X86}CabSHA256` pin the two MS SDK cabinets (verified
    before `wine expand`s the DLL games load). winetricks doesn't pin these, so the values are SHA-256 of
    Microsoft's own `download.microsoft.com` HTTPS artifacts (immutable GUID-named SDK cabs; stable across
    re-download) — trust-on-first-use from the vendor, strictly stronger than the prior zero verification.
  - **Redirect-safe HTTPS was already covered — by ATS, more strongly than app code could.** Confirmed
    `NSAllowsArbitraryLoads=false` (Info.plist) makes the OS refuse cleartext at EVERY hop, so a redirect to
    `http://` fails the whole request (through SourceForge/`aka.ms` redirectors too). Documented the layering
    in `DownloadGuard` rather than adding a redundant per-hop delegate. The residual (https→attacker-*https*)
    is what the content pins above close.
  - **Design:** digest maps are injected into `SteamBottle` (default = the real `Silo` pins). A missing key =
    "unpinned → don't verify"; a completeness test asserts the production maps cover every font + both cabs,
    so fail-open-on-missing can't bite in production while tests inject `[:]` to run the install flow with stub
    bytes. Tests (+2): a mismatched font digest is dropped + never executed (accept + reject paths); pins are
    complete.
  - **Still deferred (correctly):** the Steam + VC-redist *bootstrappers* auto-rotate versions, so they stay
    HTTPS + official-host (aka.ms / steamstatic) without a content pin; and the self-update codesign/
    notarization check remains a no-op until there's an Apple Developer ID (see BLOCKED). Neither is a
    fixed-artifact pin, so neither is guessed inline.
- **🛡️ Production-hardening sweep #2 — security/integrity/robustness (2026-07-12, `main`; `swift build` clean
  + zero warnings, 370 tests green).** A second, differently-scoped pass (3 parallel audits: security/injection
  surface, download & extraction integrity, untrusted-input & filesystem/concurrency robustness) — the first
  sweep was *logical* consistency; this one targets the production-bar dimensions it didn't. Verdict: the
  parsers/PE-readers/config-store are genuinely well-hardened (depth-capped recursion, bounds-checked every PE
  offset, atomic+backed-up config, no shell/`Process`-argv injection, ATS blocks cleartext); the real defects
  were a filesystem TOCTOU + a couple of resource/robustness gaps, patched:
  - **Bottle-move TOCTOU (data corruption) closed.** `launchInFlight` clears when `spawnDetached` returns —
    *before* wine creates its wineserver socket — so a game launched during a slow cross-volume move was
    invisible to both liveness signals and its prefix got deleted out from under it. `BottleRelocator.move`
    now takes a `sourcesInUse` probe re-checked right before the source rename/delete (the point of no
    return); the coordinator passes `WineServerProbe.isAnyBottleLive`, aborting + rolling back (sources
    intact) with a clear message if a bottle went live mid-move.
  - **GraphicsFallbackMonitor kqueue-fd leak bounded.** A healthy launch (the common case) never fired the
    fallback signature, so its `FileWatch` stayed armed for the whole session — one leaked fd per launch. The
    monitor now auto-releases the watch after a bounded `observationWindow` (120s; the backend engages within
    seconds), self-cancelling on fire/stop.
  - **`libraryfolders.vdf` read is now size-capped** like the appmanifest read already was (a hostile/corrupt
    multi-MB VDF is no longer slurped into memory); `maxManifestBytes` became an injectable `DiscoveryEngine`
    param.
  - Tests (+3): relocator aborts + rolls back on a mid-move live bottle (both cross-volume and rename paths);
    oversized VDF skipped; fallback monitor releases its watch after the window.
  - **⚠️ REMAINING production gate — supply-chain integrity (deferred, needs external inputs):** Silo
    checksum-verifies the two artifacts it *publishes* (Wine/DXMT runtime, app self-update) but the four
    third-party artifacts it downloads and *executes under Wine* — Steam installer, VC++ redist, MS core-font
    `.exe`s, d3dcompiler CABs — are HTTPS-only, **not** integrity-verified; a compromised mirror/CDN → code
    execution in the prefix (sharpest edge: the core-fonts fallback pulls `.exe`s from a *personal* GitHub
    repo, `pushcx/corefonts`, in `Silo.swift`). Also: `DownloadGuard.requireHTTPS` checks only the initial
    URL, not redirect hops (ATS blocks http→ downgrades but not http**s**→attacker-host); a user-overridden
    runtime repo skips the digest when no sidecar `.sha256`; and the self-update does no codesign/notarization
    check before replacing the running app (a no-op until there's a Developer ID — see BLOCKED). Fix track:
    pin SHA-256 for the fixed-version artifacts (corefonts/d3dcompiler/SHS — the Steam/vcredist bootstrappers
    auto-rotate, so those stay HTTPS+official-host), drop the personal-repo fallback, re-apply `requireHTTPS`
    per redirect hop, and add the codesign check when signing lands. **This is the real "before production"
    item; needs trustworthy published hashes, so it's a dedicated follow-up, not guessed inline.**
- **🧭 Production-readiness architecture sweep — inconsistencies patched (2026-07-12, `main`; `swift build`
  clean + zero warnings, 367 tests green).** A logical sweep (4 parallel audits: concurrency/protocol
  boundaries, single-source-of-truth routing, dead-code/stale-refs, big-file logic) found the core
  architecture sound (no `@unchecked`, no stray `Foundation.Process`, entitlements sandbox-free, both
  launch paths route through `BottleResolver`). Fixed the real inconsistencies it surfaced:
  - **Steam readiness now cross-checks liveness.** `SteamClientSession.isRunning` ANDed the reg
    `ActiveProcess` pid with `WineServerProbe.isLive(prefix:)` — a stale non-zero pid (crash / setup's
    warm-up `taskkill /F`) no longer reads as "up" and lets `ensureRunning` skip the relaunch → a game
    launched against a dead client (silent `SteamAPI_Init` fail). The reg pid is Wine's Windows-pid
    namespace (not host-`kill`able), so the wineserver socket is the correct host-side liveness signal.
  - **`playManual` gained the 32-bit-DXMT guard `play` already had.** A manual DXMT game with a 32-bit exe
    on a 64-bit-only DXMT build was refused honestly instead of launching to a silent black screen.
  - **Wine maintenance tools route through `BottleResolver`.** winecfg (Steam + manual) / regedit /
    retina no longer hard-code `paths.steamBottle` + `backend.wineBinaryPath`; new `BottleResolver
    .steamTool`/`.manualTool` → `ToolTarget`, and `runWineTool` takes a resolved `wine`. Retina also gates
    on a BOOTED prefix (`system.reg`) not the downloaded client, so it no longer reports success while
    silently skipping the write.
  - **Setup idempotency.** Core-fonts EULA is recorded by a dedicated marker (`.silo-installed/corefonts-eula`)
    so a partial-failure resume never re-prompts the already-accepted license; Source Han Sans marks a pack
    installed only when ≥1 `.otf` actually landed (a truncated-but-tar-OK archive is retried, not recorded).
  - Tests (+6): stale-pid-without-wineserver liveness; `playManual` 32-bit refusal; `BottleResolver`
    tool-targets + wineNotConfigured; core-fonts EULA-resume runs silent; SHS empty-extract not marked.
    `setSteamReady` test helper now stages/unstages the wineserver socket to model a genuinely-live bottle.
  - **Doc drift reconciled:** STATUS `## BLOCKED` + Handoff checklist purged of removed features (`stop()`,
    flat-10s grace, `.sharedSteamClient`/`.emulatorStub`, `Kegworks` placeholder repo); CLAUDE.md
    concurrency tier fixed (`BackendResolver`→`BackendChooser.choose`/`BottleResolver`, noted
    `dxmtMightHelp`'s PE read) and the models rule split into persisted vs FS-probe descriptors.
  - **Deliberately NOT changed** (documented decisions / test-load-bearing, not defects): the `.gptk`
    default on the pure `makePlan`/`EnvFlags.environment`/`runInstaller` (makePlan is the pure builder,
    always fed an explicit `graphics` by the launch methods); the four FS-probe model descriptors stay
    `Sendable/Equatable/Identifiable` (contract clarified rather than bloating them with unused `Codable`).
- **🪟 Setup installer windows: focus them + a cancel now stops setup (2026-07-12, `main`; `swift build` clean +
  zero warnings, 360 tests green).** Two onboarding annoyances the user hit during a real setup:
  - **Focus the license/installer windows.** A window Silo's forked `wine` opens (a Core Fonts EULA, an MSVC
    redist, the Steam installer) lands *behind* the still-active Silo, so the user can miss that it appeared at
    all. New `InstallerWindowFocuser` (`Sources/SiloKit/Support/`, behind a `GuidedInstallFocusing` protocol so
    the VM unit-tests with a spy) observes `NSWorkspace.didLaunchApplicationNotification` and `activate()`s the
    launched app whose executable lives under the Wine runtime root (`isWineApp`, trailing-slash guarded so
    `…/wine-dxmt` can't match `…/wine`). `SteamBottleViewModel` arms it per **user-guided** component step and
    disarms between steps / before the windowless warm-up / on exit. Fail-safe: an unmatched window just stays
    where macOS put it (today's behaviour) — never a regression. On-device-unverified (Wine absent on the dev
    box); the arm/disarm bracketing + the match predicate are unit-tested.
  - **Cancelling a font/redist installer now FAILS setup** instead of silently continuing with a
    half-provisioned bottle. Declining the first Core Font EULA, or a non-success MSVC redist exit (incl. a
    1602 user cancel), throws `BottleError.componentCancelled(component)`; `provisionComponents` rethrows it
    (was best-effort for everything but Steam). Nothing is marked, so the next Set up re-prompts that
    component. The VM surfaces it as a pause — "Setup paused — you cancelled the … installer. Run Set up again
    to finish." — not a hard failure.
  - Tests (+5): VC-redist cancel now asserts the throw; first-Core-Font decline throws + installs nothing +
    stops after the first font; `provisionComponents` rethrows a mid-set cancel (Steam never runs);
    `isWineApp` predicate; the setUp flow arms the focuser with the runtime root on the user-guided step, then
    disarms; `setupFailureMessage` cancel copy.
- **🎛️ Automatic graphics backend (GPTK ⇄ DXMT) for the shared Steam bottle (2026-07-11, `main`; `swift build`
  clean + zero warnings, 354 tests green).** Steam games are no longer GPTK-only: each has a per-game
  `GraphicsChoice` (`.auto`/`.gptk`/`.dxmt`, default `.auto`) and GPTK + DXMT games co-reside in the ONE Steam
  bottle. Investigation (local CrossOver 26 + web) confirmed CrossOver's "Automatic" is a proprietary online
  per-title DB (default → wined3d, unusable) and that backend selection is per-process env — so Silo's
  variant-runtime + per-launch-overrides design already matches, and Silo's Automatic is an **educated guess
  from the game binary + reactive learning** instead of a title DB.
  - **`BackendChooser`** (pure, `Sources/SiloKit/Launch/BackendChooser.swift`): `.auto` → 32-bit ⇒ DXMT (GPTK
    is 64-bit-only), else GPTK (the proven default; also the only D3D12 path). `dxmtMightHelp` reads the PE
    **import table** (`WindowsExecutable.importedDLLs`) to gate the reactive switch — fail-open (empty imports
    / dynamic `LoadLibrary` loaders → try DXMT), suppressed only when confident DXMT can't help (imports D3D12,
    or D3D9 with no D3D10/11).
  - **Reactive learning**: when the `GraphicsFallbackMonitor` detects "GPTK didn't engage" on an `.auto` game
    and DXMT is installed + might help, `play` persists `.dxmt` for that game ("Silo will use DXMT next time").
  - `GameConfig.graphics` (tolerant decode, `graphics` key — the legacy dual-bottle `backend` key stays
    ignored); `BottleResolver.steam(backend:config:)` routes a DXMT Steam game onto the DXMT variant clone in
    the SAME Steam prefix (unconfigured DXMT still throws `backendNotConfigured`); `play` picks the backend off
    the chooser (32-bit-on-explicit-GPTK still refused, now steering to DXMT); a **Graphics** picker
    (Automatic/GPTK/DXMT) added to the Steam game settings sheet. Fallback/refusal messages unified to steer to
    DXMT (Steam + manual both have a per-game Graphics setting).
  - Tests (+10): `BackendChooser` table + PE-import reader (synthetic PE32/PE32+ fixtures, fail-open);
    `BottleResolver.steam(backend:.dxmt)` → clone runtime + Steam prefix (+ refusal); `play` auto-routes a
    32-bit Steam game onto the DXMT clone in the shared prefix with winemetal seeded; reactive switch persists
    `.dxmt`; `GameConfig` graphics codec.
  - **Review fixes (2026-07-11, high-effort multi-agent review):** the Steam Graphics picker now actually
    persists (`GameSettingsViewModel.save` was dropping `graphics`); the reactive switch re-reads fresh config
    at fire time (can't clobber an explicit pin or write for an uninstalled DXMT) and only promises the switch
    when the write succeeds; the fallback message steers to DXMT only when it could help (no false steer for
    D3D12/D3D9-only); a 32-bit game routed to a 64-bit-only DXMT is refused up front (`BackendConfig
    .dxmtSupports32Bit`); `play` resolves the exe ONCE and hands it to `launchInBottle` (no double install-dir
    walk, decision + launch use the same binary); `BackendChooser.choose` is now pure (`is32Bit:` in). 355
    tests green.
  - **Quality pass:** the failure-only PE import read (`dxmtMightHelp`) is now lazy — computed in
    `handleGraphicsFallback` only when a fallback actually fires, never on a healthy launch; the reactive-learn
    logic is factored into named `handleGraphicsFallback`/`learnDXMT`/`fallbackMessage` methods (no dense
    nested closure); the `.gptk` default was removed from `BottleResolver.steam` / `launchInBottle` /
    `launchManualGame` so a future launch path can't silently land on GPTK (`makePlan` keeps its default — it's
    the pure builder, always fed `graphics` by those methods); the four copied test PE-byte builders collapsed
    into one `Support/PEFixture`. No polling loops (fallback detection stays kqueue-driven via
    `GraphicsFallbackMonitor`).
  - **On-device (Wine absent here):** (1) **co-residency** — with the bottle Steam up, launch a DXMT-routed
    game and confirm it joins the SAME wineserver (one `server-*` socket under `/tmp/.wine-$(id -u)/` or
    `$TMPDIR`), Steamworks connects, and the log shows DXMT's feature level; (2) a 32-bit Steam title (e.g.
    Overcooked 2) end-to-end via Automatic → DXMT (needs the both-ABI DXMT release asset — confirm i386 is
    published, else run `build-dxmt.yml`); (3) a known-good GPTK title unchanged; (4) a GPTK-failing DX11 title
    flips itself to DXMT and works on the second launch.
- **🚪 Phase 4 — quit leaves Steam + games running; PID-free bottle liveness (2026-07-10, `main`; `swift build`
  clean + zero warnings, 350 tests green).** Like CrossOver, Silo now LAUNCHES detached and never owns a
  launched process's lifecycle: quitting Silo no longer kills Steam or games, and there is no per-game Stop
  button, PID tracking, or exit observer.
  - **Removed:** the app-quit teardown (`AppEnvironment.terminateAllOnQuit` + the `RootView` willTerminate
    hook); `GameProcessCoordinator` (the PID/observer table); the per-game Stop button + running badge (tiles
    are just Play / Launching…); `SteamClientSession.stop`/force-quit + `SteamBottle.forceQuitSync`;
    `LaunchOrchestrator.stopGame`/`observeExit`/`resolvedExecutableName`; and the `ProcessLedger` PID shadow
    (+ the now-dead `observeExit`/`spawnDetachedForget`/`startTime`/`ProcessObservation` primitives). KEPT
    `isRunning`/`terminate` + `SteamBottle.forceQuit`/`shutdownSteam` for the first-run WARM-UP only (setup
    plumbing that owns a transient client PID locally to drive its download/relaunch loop).
  - **New `WineServerProbe`** (`Sources/SiloKit/Process/WineServerProbe.swift`): PID-free bottle liveness via
    the wineserver socket (`<tmp>/.wine-<uid>/server-<dev>-<inode>/socket`, keyed by the prefix's dev+inode —
    the identity wine itself uses). Replaces the ledger as the corruption guard: `blockedForBottleWork` /
    `anythingRunning` refuse a bottle move / self-update while ANY bottle's wineserver is live — INCLUDING a
    crash orphan (its socket persists), so the crash-orphan protection survives PID-free. `removeManual`
    refuses while the game's own bottle is live.
  - **`SteamClientSession` off PIDs**: `isRunning` = `SteamReadiness.isReady` (Steam's own registered
    `ActiveProcess` pid, not a PID Silo tracks); `ensureRunning` coalesces concurrent callers, skips a
    redundant relaunch when already ready (Steam single-instances anyway), and reports launch success.
  - **What the "wine" processes taught us** (winedevice.exe ×2, wineserver, wineloader when only Steam runs):
    the wineserver is the detached per-prefix daemon that outlives the launcher — so bottle liveness belongs
    to the SOCKET, not a PID Silo holds. That's the basis for both halves of this phase.
  - Tests: deleted the coordinator/ledger suites + every stop/kill/track test; added `WineServerProbeTests` +
    a fake-socket fixture; the gate tests drive a fake wineserver socket and the Steam tests drive readiness
    via `user.reg`. New: "quitting does NOT kill launched games or Steam."
  - **On-device (Wine absent here):** confirm the exact temp root wine uses for its socket (`/tmp` vs
    `$TMPDIR` vs `$XDG_RUNTIME_DIR` — all three are probed; verify the one this runtime uses) so the guard
    actually fires; confirm quitting Silo leaves Steam + a running game alive.
- **🪟 Phase 3 — correctly NAMED Dock tiles for Silo-launched Steam + games (2026-07-10, `main`; `swift build`
  clean + zero warnings, 371 tests green).** A bare `wine steam.exe` launch shows a Dock tile named "wine".
  macOS names a GUI process's tile from `[NSBundle mainBundle].CFBundleName`, resolved from the executable
  path AS INVOKED — so Silo now spawns each launch through a generated `.app` wrapper whose
  `Contents/MacOS/<name>` is a **symlink to the wine loader**: spawning that in-bundle path makes `mainBundle`
  resolve to the wrapper → the tile is named "Steam" / the game's name. Confirmed from the loader binary that
  this is safe: the macOS loader maps ntdll **in-process** (no preloader re-exec — no exec symbols; it
  `realpath`s `_NSGetExecutablePath` for lib discovery, which FOLLOWS the symlink to the real runtime, while
  CFBundle uses the UNRESOLVED invoked path), so a bare symlink yields BOTH the name AND correct lib
  self-location at once.
  - New `DockAppBundle` (`Sources/SiloKit/Launch/DockAppBundle.swift`): pure plist builder + `write` that
    (re)creates `<folder>.app` with the `MacOS/<exe>` symlink. No bundle icon — `winemac.drv` supplies the
    live tile icon from the game window at runtime; the wrapper only fixes the NAME.
  - `Silo.pinWineLoader` sets `WINELOADER`/`WINESERVER` to the REAL runtime (safe: the INITIAL process never
    re-execs the loader; only child procs do — so it must NOT be the symlink, or every child would be named).
    `makePlan` gains `launchVia`; `launchInBottle`/`launchManualGame` gain a `DockIdentity` (name + stable
    folder slug + `paths.dockAppsDir`). `SteamBottle.launchSteam` wraps the client as `Steam.app` (its
    `explorer /desktop=` root window owns the tile). Best-effort: a wrapper-write failure falls back to
    launching the loader directly (tile → "wine").
  - Wrappers live under `supportDir/DockApps` (always reachable — not the relocatable bottles drive).
  - Tests (+7): `DockAppBundleTests` (names via CFBundleName, no icon/LSUIElement, symlink target, idempotent
    repoint); `makePlan` launchVia (spawns the symlink + pins WINELOADER/WINESERVER); the DXMT-manual + Steam
    launch tests now assert the wrapper executable + pinned loader.
  - **On-device (Wine absent here):** confirm the Steam window's PID reports `<Name>` via
    `lsappinfo info -only name <pid>` and that a single primary tile appears (a stray `steamwebhelper` tile
    would be a child-coalescing follow-up — CrossOver solves that with a proprietary helper Silo doesn't have).
- **🧹 Post-Phase-4 — removed the "Create Desktop Shortcut" feature (2026-07-10, `main`; 344 tests green).**
  Per the user, the Desktop-shortcut feature is gone entirely (`GameAppShortcut`, `GameLibraryViewModel.makeShortcut`,
  `LaunchOrchestrator.prepareGraphics`, the tile menu item, and their tests) — which also moots the Phase 3
  follow-up (that standalone `.app` `exec`'d wine, so its tile read "wine"). Manual games launch from Silo
  (correctly named tile) or their own `winecfg`; no standalone launcher `.app`.
- **🔧 Phase 2 — default Wine config for the Steam bottle (2026-07-10, `main`; `swift build` clean +
  zero warnings, 364 tests green serial + parallel).** A vanilla `wineboot` prefix carries no
  `HKCU\Software\Wine\DllOverrides`, but games expect the standard Windows-compatibility set. Silo now applies
  its own **58-entry** default override set (the classic Wine default template) to the Steam bottle.
  - New `Silo.defaultDllOverrides` (`Sources/SiloKit/Steam/BottleDefaults.swift`) + `SteamBottle.applyWineDefaults`:
    builds a REGEDIT4 `.reg` and imports it with ONE `wine regedit /S` (cheaper than 58 `reg add`s), idempotent
    (`.silo-installed/wine-defaults` marker). Called in `setUp` right after `provision` ("Configuring the bottle…").
  - **Removed Silo's `d3dcompiler_47=native` override** (kept the DLL file) — the native DLLs
    (d3dcompiler_47 4.3 MB, msvcp140 643 KB, vcruntime140 179 KB) are present, so Wine's load order picks them
    up with **NO** override. Dropped the now-dead `setDllOverride` helper.
  - **MSVC unchanged** — Phase 1 already installs the redist without overrides. The redist places the real
    `msvcp140.dll` on this Wine (bug-57518 doesn't bite cx-26.x), so the winetricks force-native workaround
    (+ risky CAB-extract) is **not** needed.
  - Tests (+2): a completeness pin (the 58-entry set, and NOT msvcp140/vcruntime140/d3dcompiler_47/concrt140),
    the `regedit` import + idempotency, `installD3DCompiler47` now asserts NO override.
  - **On-device:** after a fresh setUp, confirm winecfg → Libraries shows the override set, `d3dcompiler_47`
    no longer appears, and `system32/msvcp140.dll` is the real 643 KB file.
- **📦 Phase 1 — bottle provisioning + 2-step onboarding (2026-07-10, `main`; `swift build`
  clean + zero warnings, `swift test` green serial + parallel, 360 tests).** The Steam bottle now installs its
  game-dependency component set in a fixed order, with the license-bearing pieces run as **user-guided**
  GUI installers (`ProcessRunning.run` blocks until the user closes the window). Onboarding collapses from 3
  steps to **2**: (1) import GPTK `.dmg`, (2) **"Set up"** → `AppEnvironment.runFullSetup()` chains it all.
  - **Ordered component model.** `BottleComponent` enum (`allCases` = the single source of truth for order) +
    per-component `isSatisfied`/`install` on `SteamBottle`, driven by `provisionComponents(wine:onPhase:)` —
    satisfied components are skipped (resumable/idempotent), best-effort per component except the terminal
    Steam install. Order: **Core Fonts → Source Han Sans → d3dcompiler_47 → MSVC x86 → MSVC x64 → msync →
    Steam**. `SteamBottleViewModel.setUp()` now: download Steam → `wineboot` → `provisionComponents` →
    `forceQuit` (black-window guard) → warm-up → webhelper wrap.
  - **Core Fonts** (`installCoreFonts` reworked): installed in the FIXED `Silo.coreFonts` order; the FIRST
    font runs its installer **bare** (shows the Microsoft EULA, blocks), the rest extract silently (`/T /C /Q`)
    — "user-guided initially then auto." Added a GitHub-mirror fallback URL (SourceForge is flaky).
  - **Source Han Sans** (new `installSourceHanSans`): all **4** language packs (J/K/SC/TC, ~360 MB, OFL, no
    prompt) — download → bsdtar extract → copy `.otf` into `windows/Fonts`; **per-pack markers** make the big
    download resumable.
  - **d3dcompiler_47** (new `installD3DCompiler47`): both ABIs, extracted from Microsoft's Windows-SDK CABs via
    Wine's builtin **`wine expand`** (no cabextract), 64-bit→`system32` / 32-bit→`syswow64` (Phase 1 added a
    native override here; Phase 2 removed it — the file's presence is enough). **⚠️ R2 (highest on-device risk):**
    whether `wine expand -F:<member>` pulls the named member on a real Mac — fallback is re-hosting the two
    redistributable DLLs as Silo release assets.
  - **MSVC redist** (new `installVCRedist`): x86 then x64, **user-guided** (no `/quiet` → license shown).
    **msync** is a no-op (env-only, always satisfied → skipped).
  - **🐛 On-device fix (2026-07-10): MSVC never showed its user-guided installer.** Root cause: `wineboot`
    pre-populates system32/syswow64 with tiny **fakedll** stubs for Wine's builtins (incl. `msvcp140.dll`),
    so the "is `msvcp140.dll` present?" marker read true on a fresh prefix and **skipped the redist entirely**
    — same latent bug for `d3dcompiler_47`. Fixed: MSVC now tracks a **Silo marker** (`.silo-installed/
    vcredist-{x86,x64}`) written only on a success exit code (0/3010/1638; a cancel 1602 re-prompts), and
    d3dcompiler is **size-gated** (real DLL is multi-MB vs the ~KB stub). +2 tests pin it (a fakedll stub no
    longer satisfies either; a cancel re-prompts). 362 tests green.
  - **Steam** install is now **user-guided** (`runSteamInstaller(userGuided:)` drops `/S`); `installSteam`
    (silent) kept for the CLI/tests. `downloadSteamInstaller` is a separate early step (fails fast on network;
    now creates the prefix since it runs before `wineboot`).
  - **Orchestrator** `AppEnvironment.runFullSetup()`: download Wine (if `!wineReady`, then **await** the
    default-persist so the DXMT match / setUp don't read a nil wine binary — R7) → download DXMT (if
    `!dxmtReady`) → `steamBottleVM.setUp()`. `setupBusy` drives the onboarding spinner. `OnboardingView` → 2
    `StepRow`s; `--setup-steam` CLI drives the whole chain.
  - **New constants** in `Silo.swift` (no `versions.env` change): corefonts mirror, Source Han Sans base +
    packs, MSVC `aka.ms` URLs, d3dcompiler CAB URLs + member ids.
  - **Tests (+9):** per-component (EULA-first fonts, 4-pack SHS + resume, `wine expand` d3dcompiler + override,
    user-guided MSVC no-`/quiet`, user-guided Steam no-`/S`), the ordered-driver sequence + skip-satisfied, the
    reworked `setUp` (user-guided Steam + `forceQuit` before warm-up), the pure `componentStatus` mapping, and
    `runFullSetup` skip-when-ready delegation. `createComponentMarkers` test helper added.
  - **Pending on-device validation (a real Mac + Wine/GPTK; not gating the commit):** R1 SteamSetup
    auto-launch black-window (forceQuit mitigation); **R2 `wine expand` member extraction**; R3 MSVC bug-57518
    (manual `msvcp140.dll`); R4 first-corefont bare EULA under Wine; R5 exact aka.ms redirect / SHS asset +
    OTF names; R6 MSVC DLL-override set.
- **🧹 Phase 0 — removed the DXMT Steam bottle; collapsed to a SINGLE "Steam" bottle (2026-07-10, `main`;
  `swift build` clean + zero warnings, `swift test` green serial + parallel, 351 tests).** First of a
  multi-phase restructure. The dual-Steam-bottle topology (a GPTK `SteamBottle` + a `SteamBottle-DXMT`, each
  its own Steam install/login) is gone — there is now ONE shared Steam bottle, GPTK-only for now, with no
  GPTK/DXMT tags on it. **DXMT the graphics *backend* stays** (manual/non-Steam games still pick it; the
  DXMT *runtime* is still installed via Settings → DXMT). Removed/collapsed:
  - `AppPaths.steamBottle(_:)` family → single no-arg `steamBottle`/`…ClientDir`/`…Exe`/`…CEFDir`/`…Log`;
    `"SteamBottle-DXMT"` dropped from `bottleDirNames`; `log(forAppID:backend:)` → `log(forAppID:)`.
  - `SteamApp.ID` composite `(appID,backend)` + `SteamApp.backend` → plain `id = appID`; discovery no longer
    tags a bottle backend. `GameID.steam(appID:backend:)` → `.steam(appID:)`. `GameConfig` un-keyed from
    backend (appID only; a legacy `backend` JSON key decodes-and-ignores — no data loss).
  - `AppEnvironment`: the per-backend `BackendServices` dict + `services(for:)` + `dxmtBottleVM`/
    `dxmtClientSession`/`dxmtSteamReady`/`gptkSteamReady` → one inlined `steamBottleVM`/`steamClientSession`;
    `steamReady` is the single gate.
  - `GameLibraryViewModel`: dropped `dxmtSession`, the cross-bottle co-residency guards
    (`activeSteamBackend`/`stopOtherSteamClients`/`activeBackend`/`runningBackend`), `steamInstalledBackends`
    set → `steamInstalled: Bool`, dual-bottle discovery + two-cards-per-title. `busyGames: Set<Int>`.
  - `SteamBottle`/`SteamClientSession`/`SteamBottleViewModel`: dropped the `backend` field, the sibling-seed
    fast path (`seedFromCompleteBottle`), and the cross-backend `SteamSetupGate` + "other bottle" wiring.
  - UI: the "Steam bottle (DXMT)" General-settings section, the whole DXMT-bottle onboarding step, and the
    GPTK/DXMT **backend tag on Steam cards** are gone; "Steam bottle (GPTK)" → just "Steam bottle"; the
    "Open Steam" toolbar is a plain button again. `DXMTManagerView` (runtime tab) kept. CLI `--setup-steam`
    is no-arg. A 32-bit Steam game (GPTK is 64-bit-only) now says "not supported yet" instead of steering to
    the removed DXMT Steam bottle.
  - Decisions (user): the whole optional DXMT onboarding section removed (runtime still in Settings → DXMT);
    an existing on-disk `SteamBottle-DXMT` is **left in place** (Silo just stops using it — no auto-delete).
  - Tests: dual-bottle/cross-bottle/seed/setup-gate cases (which asserted now-removed behavior) deleted;
    per-backend config + discovery cases rewritten to single-bottle; fallback-message assertions updated.
- **✨ Library status line is now transient — auto-dismisses (2026-07-08, `main`; shipped in 0.3.2).** The
  bottom status bar set `"Launched X."` once and never cleared it, so it lingered long after the game closed
  (the game card's running indicator cleared correctly via kqueue; only the status *text* was sticky).
  `setStatus` now schedules a self-clear (default 5s) and each new status cancels the prior message's timer,
  so a stale timer can never wipe a newer line (e.g. a graphics-fallback warning that legitimately replaced
  it). Scoped to the library bar; settings/manager panes keep their own `statusMessage`. +2 tests, 365 green.
- **🔁 Second adversarial sweep (post-0.3.0) — 8 more real bugs, all fixed (2026-07-08, `main`; serial +
  parallel green, 362 tests).** Prompted by "are there no more remaining fixes?" — a fresh three-lens review
  (ledger/gates, launch/co-residency, setup/readiness) that INCLUDED the just-shipped crash-orphan code found
  bugs file-local review missed. Commits `656f608`→`3ebcf11`:
  - **(HIGH) Durable ledger dropped an entry before confirmed death.** `terminateAllSync`/`stop`/`clear`
    removed optimistically right after a bare async SIGTERM — on a clean quit where the game outlived the
    signal, the next launch's gate saw no survivor → move/update over a live wineserver. Now removed ONLY on
    confirmed death (kqueue exit) or self-prune (once the PID is actually gone). The exact false-negative the
    ledger exists to prevent.
  - **(HIGH) Relocation vacuously "succeeded" when the current root was on an ejected drive** → persisted the
    new location + relaunched into an empty dir while the real bottles sat orphaned on the drive. Now refuses
    until `bottlesRootReachable`.
  - **(MED-HIGH) The gate was blind to in-flight work:** `isAnythingRunning` ignored the busy sets (a launch
    that claimed a bottle but hadn't spawned), and `anythingRunning` ignored a bottle mid-setup/warm-up. Both
    now count; the warm-up download client is also recorded in the ledger (crash-during-setup).
  - **(MED) Launches weren't blocked during a self-update** (ends in `exit(0)`, no teardown → orphan) and a
    move + update could overlap (both relaunch). `launchBlockedByBottles` now refuses during an update; the
    gate is mutually exclusive with a move/update in flight.
  - **(MED) openSteam/uninstall could race a cross-bottle `play` into TWO live Steam clients** (one account →
    Steam logs one out). `stop()` no-op'd against a client caught mid-spawn; it now cancels the in-flight
    launch and `startSteam` self-terminates if cancelled after the spawn.
  - **(LOW-MED) `makeShortcut` skipped the 32-bit-on-GPTK refusal** → a shortcut that launches to a
    wined3d-fallback failure with no steer. Now refused like `playManual`.
  - **(LOW) taskkill sibling-collision guard was case-sensitive** but wine's `/IM` isn't — `Game.exe` vs
    `game.exe` slipped through. Now case-folded.
  - **Verified sound (no change):** the `(pid, startTime)` reuse-proofing, the seed exclude-list + setup-gate
    (the two earlier user-found bugs can't regress), `ensureRunning` coalescing/readiness, ConfigStore
    recovery. Residual: a game that re-execs under a PID Silo never recorded still needs the on-device
    wineserver-lock probe (a Wine-verified handoff item).
- **🏛️ Architecture-level review before onboarding users — 4 themes, ~15 bugs, all fixed (2026-07-07, branch
  `gptk-path-review`; SERIAL + PARALLEL both green, 340 tests).** Three lifecycle-scoped adversarial reviewers
  (launch/co-residency, setup/discovery/onboarding, relocation/update/persistence) found cross-subsystem
  bugs that file-local review missed. Commits `62dde8f`→`093fbfc`:
  - **Theme A — co-residency was per-appID, must be per-backend.** `play`/`openSteam`/`uninstall` refused only
    the SAME title cross-bottle, but `stopOtherSteamClients` tears down the other bottle's client — so
    launching a DIFFERENT game in the other bottle killed a running game's Steamworks. Now
    `activeSteamBackend(excluding:)` refuses any cross-bottle Steam launch, checked+claimed before any await.
  - **Theme B — liveness was in-memory only; gates were start-only.** Per the user's call, quit (and
    self-update relaunch) now TEARS DOWN games + Steam clients (`terminateAllOnQuit`; retired the opt-in
    toggle), so nothing orphans and cross-session gates stay accurate. Update refused while anything runs;
    launches refused during a bottles move. **Crash-orphan residual now closed (2026-07-08)** by
    `ProcessLedger`: a crash-durable (pid, start-time) shadow of every process Silo spawns into a bottle
    (games + Steam clients). The relocation/update gate (`blockedForBottleWork`) also refuses while a PRIOR
    run's process is still alive; (pid, start-time) identity makes a reused PID never falsely block; fail-open
    + self-pruning; the durable probe runs only at the action gate, never a SwiftUI body. Remaining residual:
    a game that re-execs under a PID Silo never recorded (a wineserver-lock probe — needs Wine to verify).
  - **Theme C — "ready" was defined 3 ways; gates picked the weakest.** "Installed" now means the WARMED
    client (`hasWarmedClient`: steamui.dll + webhelper), not the bootstrapper; onboarding's GPTK step +
    `setupComplete` key on `gptkSteamReady` (DXMT-first can't mark GPTK done); removing a runtime reconciles
    `BackendConfig` (no sticky readiness against a deleted runtime); `refreshLibraryIfReady` re-syncs both ways.
  - **Theme D — ejected relocated drive** now shows a distinct `BottlesDisconnectedView` (not first-run
    onboarding); launches + `setUp` refuse when the root is unreachable (no phantom bottle on the boot disk).
  - **Bonus:** `BottlesRelocationCoordinator` uses the injectable app-bundle resolver, so relocation's
    `relaunch`/`exit(0)` no longer kills the SERIAL test run — the whole suite passes serially for the first
    time (the parallel `tee` had been masking failures). +co-residency/relocation/warmed-client tests.
  - **Sweep leftovers cleared (2026-07-08):** `taskkill /IM` basename collision FIXED (`stop` drops to a
    SIGTERM-only stop when a co-resident sibling shares the exe basename, else fires /IM); the crash-orphan
    residual FIXED (`ProcessLedger`, see Theme B); `terminateAllOnQuit` composition now has a dedicated test.
    Reviewed + consciously left: `strand-on-failed-delete` is already surfaced (removeManual /
    discardManualBottle show a Finder path); `isSharedSystemApp` is a documented LastOwner heuristic with no
    better single-manifest signal; `bottlesDisconnected` short-circuits to zero I/O in the default location
    and must stay live to detect drive ejection.
- **🐛 Adversarial correctness pass — 10 bugs fixed (2026-07-07, `swift build` clean + `Scripts/test.sh`
  green, +2 tests).** Two independent adversarial reviewers swept the GPTK bottle path for BUGS (not just
  rot). The GPTK core came back clean; the fixes (most-severe first):
  1. **Steam readiness race (GPTK, the one important core bug).** `SteamClientSession.ensureRunning` checked
     the `steamPID` fast path before joining an in-flight launch — so a 2nd Play during Steam cold-start
     returned "ready" before Steam had registered its `ActiveProcess` pid, and the game's `SteamAPI_Init`
     could lose to Steam's init. Now joins the in-flight launch (which owns the readiness wait) FIRST.
  2. **DXMT manual-game shortcuts never seeded `winemetal.dll` into the prefix.** `makeShortcut` called
     `makePlan` directly, bypassing `linkGraphics`/`installDXMTPrefixLoaders`; a shortcut made before any
     in-Silo launch produced a `.app` that fell back to wined3d and failed. New
     `LaunchOrchestrator.prepareGraphics` (launch-free graphics prep); `makeShortcut` now calls it. Test added.
  3. **Clone race + interrupted-clone reuse.** `RuntimeVariants.ensureClone` was check-then-act; two quick
     first-time DXMT launches could make the loser's copy-fallback hit EEXIST, and a hard-killed mid-clone
     left a partial tree later reused. Now clones into a `.cloning-<uuid>` staging dir published by atomic
     rename (loser reuses the winner's; a partial never becomes the clone).
  4. **GPTK importer leaked a mount** when `hdiutil attach` succeeded but the plist had no mount-point (the
     caller never received a URL to detach). `attach` now best-effort detaches the parsed `dev-entry`. Test added.
  5. **`overlayGPTK` partial-overlay masquerade.** A mid-copy failure could leave a fresh `d3d11.dll` (the
     witness) beside stale siblings, so the next launch's witness check wrongly skipped. Copy the witness LAST.
  6. **Webhelper wrap could strand a CEF dir** (real webhelper preserved as `_orig`, no `steamwebhelper.exe`)
     on a mid-op I/O failure → black login, no self-heal. Now stage-then-rename (byte copy first, swap by rename).
  7. **Stale `errno`** in the clone copy-fallback error message — now the underlying POSIX code, captured at
     the failure point.
  8. **`RuntimeManager.install` reinstall was non-atomic** — extracted in place and removed `dest` on a
     mid-extract failure (nuking an existing good install; also merged stale files on reinstall). Now extracts
     into a `.extracting-<uuid>` staging dir and publishes with an atomic rename.
  9. **`stripBundledSDL` only searched `lib/silo-bundled`** — a custom-repo runtime bundling libSDL2 elsewhere
     kept the winebus/SDL crash. Now walks the whole runtime tree.
  10. **`GraphicsFallbackMonitor` armed a kqueue watch even when the pre-check already fired** — now returns
      before arming, so no fd lingers.
  Ruled out after tracing: `stopGame`'s base-wine taskkill (correct — wineserver is prefix-keyed) and the
  double-overlay (harmless idempotent no-op). **Left as-is (documented):** the readiness kqueue watch on
  `user.reg` can miss an atomic rename-replace and fall back to the bounded 20 s failsafe — but it's
  on-device-validated as event-driven, degrades gracefully, and the only fix touches the shared `FileWatch`
  the log tailer also uses (wide blast radius for a case the evidence says doesn't occur).
- **🧹 GPTK-path quality pass — 5 review findings fixed (2026-07-07, `swift build` clean + `Scripts/test.sh`
  green, EXIT=0/"All tests passed").** A focused audit of the GPTK bottle path (deterministic core, launch
  pipeline, runtime pieces) found it largely clean; five items closed:
  1. **Dead pre-dual-bottle shims removed.** All five no-arg `AppPaths.steamBottle*` convenience vars
     (`steamBottle`/`ClientDir`/`Exe`/`CEFDir`/`Log`) dropped from the shipping type — four were unused in
     Sources, the one live caller (`GeneralSettingsView`) now passes `.gptk`; the four the test suite uses
     moved to `Tests/SiloKitTests/Support/AppPaths+TestSupport.swift`. Also removed the dead
     `RuntimeVariants.variantWine` (superseded by `prepare`/`ensureClone`; test-only) + its `cloneWine` helper
     and the now-orphaned test.
  2. **`ManualGame.gameConfig`** — the `GameConfig(appID: 0, …)` mapping was open-coded in two places
     (`LaunchOrchestrator.launchManualGame`, `GameLibraryViewModel.makeShortcut`); now one computed property.
  3. **Resolver output threaded explicitly.** `makePlan`/`launchInBottle`/`launchManualGame` gained an
     optional `wine:` param (defaults to `backend.wineBinaryPath`), so the VM feeds the resolved variant
     runtime directly instead of mutating a `BackendConfig` copy at three call sites; `linkGraphics` takes the
     wine explicitly too. Backward-compatible — every existing makePlan/pipeline test unchanged.
  4. **Test-only PID projections retired.** `GameLibraryViewModel.runningPIDs`/`manualRunningPIDs` (dictionary
     reshaping that existed only for the test suite) replaced by narrow `pid(for:)` accessors mirroring
     `isRunning`; the ~8 test sites migrated.
  5. **Doc fix:** `WineRuntimeLayout`'s no-arg `windowsModulesDir`/`unixModulesDir` were mislabeled
     "back-compat" — they're the live GPTK-x86_64-only overlay path (`overlayGPTK` uses them; `overlayDXMT`
     passes an explicit `WineArch`) — relabeled.
- **🖥️ High Resolution Mode: pair LogPixels with RetinaMode (2026-07-07, on-device validated).** The Retina
  toggle wrote only `HKCU\Software\Wine\Mac Driver\RetinaMode`, so turning it on made game/UI text render
  tiny (Wine renders at native backing pixels with no DPI compensation). That's the missing half of what
  CrossOver calls "High Resolution Mode" — it reports **192 DPI** alongside RetinaMode so the UI scales up to
  match. `WineTools.setRetinaMode` now writes the **coupled pair**: `RetinaMode` (y/n) **and**
  `HKCU\Control Panel\Desktop\LogPixels` (192/96), so retina is never tiny and the two can't drift; LogPixels
  is only ever written here (192 DPI on a non-retina bottle would just bloat the UI). Validated on-device in
  the DXMT bottle: Overcooked 2 runs on DXMT (feature level 11_1) crisp + legible. Two findings recorded:
  (1) **second monitor stays live in fullscreen** because Silo never enables `CaptureDisplaysForFullscreen`
  (Wine's default-off = non-capturing borderless fullscreen; capture=y is what blanks other displays).
  (2) **games must be launched via Silo, not the co-resident Steam client's Play button** — Steam runs on the
  BASE runtime with no DXMT override, so a game it spawns falls to wined3d → "None of the requested D3D
  feature levels" → `InitializeEngineGraphics failed` (see the `silo-steam-launch-gotcha` note).
- **🔎 Dependency + per-runtime audit vs AppleGamingWiki (2026-07-06) — two gaps closed, on-device validated.**
  - **Core fonts (dependency gap).** Wine ships no MS TrueType fonts (the bottle's `windows/Fonts` was
    empty), which the Wine-Steam community flags as blank/garbled text in the client UI + games. `setUp()`
    now installs Microsoft's redistributable "core fonts for the web" (the winetricks `corefonts` set,
    `Silo.coreFonts`) into BOTH bottles — downloaded from SourceForge's canonical mirror and extracted with
    **Wine's own IExpress `/T /C /Q`** (no cabextract/winetricks dependency; validated on-device →
    25 fonts: Arial/Times/Courier/Verdana/Georgia/Comic/Impact/Andale/Trebuchet/Webdings). Idempotent
    (`SteamBottle.hasCoreFonts` marker), best-effort per font, cleans up after itself.
  - **MetalFX was GPTK-only (per-runtime gap).** The per-game MetalFX toggle always emitted
    `D3DM_ENABLE_METALFX` — a no-op for a DXMT game. `EnvFlags.environment(graphics:)` is now backend-aware:
    GPTK → `D3DM_ENABLE_METALFX`, DXMT → `DXMT_METALFX_SPATIAL_SWAPCHAIN`. DXR stays GPTK-only (DXMT has no
    DX12/raytracing). `makePlan` passes the launch backend through.
  - **Verified already-correct:** GPTK env set complete (`ROSETTA_ADVERTISE_AVX`, `MTL_HUD_ENABLED`, DXR);
    `WINEMSYNC` (deliberately msync, not the wiki's esync — required for shared-bottle co-residency);
    per-runtime DLL overrides + D3DMetal-framework-in-DYLD (GPTK only) + cloned runtimes; Windows 10 both
    bottles; DXVK/VKD3D/Vulkan correctly N/A (Metal-direct); vcrun covered by Wine builtins + Steam's
    per-game installers. **Onboarding already lean** — the 3 steps map to 3 genuinely-required user actions
    (GPTK needs a manual Apple `.dmg`, can't be automated); no meaningful simplification available.
- **🩹 Steam-bottle warm-up: fold the first-run self-update into setup (2026-07-06, on-device validated).**
  Problem: after setup, the user's first Steam launch hit "failed to load steamui.dll", the second was a
  black login window, and only the THIRD reached login. Root cause: `SteamSetup.exe /S` installs only the
  ~2 MB bootstrapper; the real client (steamui.dll + CEF/steamwebhelper) self-downloads on first run, and
  the webhelper wrap races that download. Fix: `SteamBottleViewModel.setUp()` now runs a one-time **warm-up**
  (`SteamClientSession.warmUpUpdate`) that completes the download BEFORE the user's first launch, then wraps
  the webhelper against the now-existing CEF dir. Works for BOTH GPTK + DXMT bottles (setUp is shared),
  non-invasive (rootless `steam.exe`, no window pops up), with a real **progress bar** (parsed from Steam's
  `Downloading update (X of Y KB)` log). Validated on-device against the fresh DXMT bottle: 7.1 MB
  bootstrapper → **1.0 GB fully-installed client** (steamui.dll + wrapped webhelper), no rollback, no
  leftover processes. **The debugging took several real runs; each found a concrete bug** (recorded so the
  hard-won knowledge isn't lost):
  - `-silent` makes Steam start minimized and SKIP the first-run client download → dropped it (launch bare
    `steam.exe`, rootless).
  - "steamui.dll exists" fires MID-download (Steam extracts it early); shutting down then makes Steam roll
    the half-applied update all the way back. The reliable "done" signal is Steam's own **"Update complete"**
    log marker (a single launch does the whole download→install→commit).
  - Wine spams thousands of `msync_init Failed` lines that pushed Steam's progress lines out of any log
    tail → parse the WHOLE log (`SteamBottle.updateState`).
  - The bottle log lives OUTSIDE the client dir and persists across setups, so a stale "Update complete"
    fired completion instantly → `SteamBottle.resetLog()` at warm-up start.
  - `--setup-steam <gptk|dxmt>` CLI harness added (like `--import-gptk`) to run setup headlessly on-device.
  - Pending: on-device confirm the DXMT bottle's first real launch now lands on login (the whole point);
    commit is on `dxmt-dualbottle-fixes`. **Corefonts install (recommended follow-up) not yet done.**
- **🔧 Six dual-backend UX/correctness fixes (2026-07-06, branch `dxmt-dualbottle-fixes`, 5 commits,
  each `swift build` clean + `Scripts/test.sh` green; app assembles + smoke ok).** Reported from on-device
  use of the dual-bottle build. Note on the test gate: the parallel `Scripts/test.sh` `tee` can drop both
  `✔`/`✘` lines cosmetically, so each commit was ALSO verified with a full `swift test --no-parallel` run
  — the ONLY serial failure is the pre-existing, environment-dependent `installUpdateNoBundle`
  (`runningAppBundle()` resolves differently under `--no-parallel`; fails identically on `main`, unrelated
  to this work). Commits:
  - **A — runtime listings exclude DXMT variant clones; `remove()` cascades.** The DXMT variant runtime is
    an APFS clone `<base>-dxmt` created as a SIBLING in `Runtimes/` by `RuntimeVariants`; it carries both a
    wine binary AND the overlaid DXMT modules, so it surfaced in BOTH `installedWines()` and
    `installedDXMT()` (cross-listing the Wine + DXMT panes). `RuntimeVariants` now owns the ONE
    clone-naming source of truth (`cloneName(ofBase:backend:)` + `isVariantClone`, on `rawValue` not
    `badge`); both listings skip clones; a real `dxmt-*-cx*` tag is never flagged. `remove(name:)` cascades
    to the base's derived clone (dead weight once its base is gone — `ensureClone` keeps an existing clone
    forever). **Decision:** `setDefault` does NOT touch clones (re-derived per launch by `BottleResolver`).
  - **B — honest, backend-aware graphics-failure message.** The old "running on fallback graphics
    (wined3d)" implied Silo has a working fallback; it doesn't (the wined3d fallback is inside GPTK's own
    d3d11.dll and, for Overcooked-class titles, then fails device creation) and Silo deliberately has NO
    rerouting (deterministic backend⇔bottle rule). New pure, table-tested
    `graphicsFallbackMessage(name:backend:isSteamGame:dxmtAvailable:)`: a GPTK title is pointed at DXMT,
    adapting to whether the DXMT bottle/runtime is set up (read at detection time); a DXMT title admits the
    wined3d fallback likely failed → Settings → DXMT. `GraphicsFallback` doc comments corrected. Detection
    + the pure GPTK→D3DMetal launch path untouched.
  - **C — a title installed in BOTH bottles surfaces as two cards.** `load()` deduped by appID (first
    wins), hiding the second bottle's copy. Identity is now (appID, backend): `SteamApp.id` is a computed
    composite `ID{appID,backend}` (no persistence change) and `GameID.steam(appID:backend:)` carries the
    backend, so both cards render (each with its GPTK/DXMT `BackendTag`) and tracking/stop/monitors are
    per-copy. `play()` gains a cross-bottle guard BEFORE `stopOtherSteamClients` (never kill the running
    game's co-resident Steam; one account can't be in-game twice → explanatory status). **Busy/spinner is
    per-COPY** (`busyGames: Set<SteamApp.ID>`) so only the launching card's button spins — an earlier
    appID-keyed set made BOTH cards spin during a launch (fixed 2026-07-06); cross-bottle launch protection
    is separate via `activeBackend(ofAppID:)` (running OR mid-launch), so blocking the other copy no longer
    requires marking it busy. `uninstall()` routes `steam://uninstall` through the game's OWN backend
    session (the DXMT copy must reach the DXMT bottle's Steam). Per-game config/settings/log stay
    appID-keyed (shared; the copies can never run at once). **Known, out of scope (noted for a follow-up):**
    launching a *different* game in the other bottle still stops the first bottle's Steam client under a
    running game — pre-existing, orthogonal to this fix.
  - **D — both Steam bottles in Settings → General** ("Steam bottle (GPTK)" then "Steam bottle (DXMT)"),
    moved out of the DXMT tab. The DXMT tab is now runtime-only.
  - **E — ONE runtime-install flow for Wine + DXMT (kills the onboarding/settings duplication).** A
    `RuntimeKind` strategy (`.wine`/`.dxmt`: noun, download hint, release picker, installed-list, install
    fn) parameterizes a single `RuntimeViewModel`; a new `RuntimeInstall` value is the common shape of
    `WineInstall`/`DXMTInstall` for the VM + a shared `RuntimeInstalledSection` list row. `AppEnvironment`
    gains `dxmtRuntime` (matched to the configured wine at click time), wires its default to
    `applyDXMTLibDir`, seeds it in `bootstrap`; `downloadLatestDXMT`/`dxmtDownloading` deleted. The DXMT
    tab now mirrors the Wine tab (install latest / import folder / installed list with Set default +
    Remove); onboarding's DXMT step + status chain use `dxmtRuntime` with Wine's string templates.
    **Decision:** DXMT adopts-as-default only when none is set (Wine semantics, was always-adopt); first
    install still flips `dxmtReady` via `onDefaultChanged`. The convenience `RuntimeViewModel(manager:repo:)`
    = Wine kind, keeping every existing call site + test valid.
  - **Pending (needs a human / on-device):** a `Scripts/dev.sh` visual pass (both bottle sections in
    General; DXMT tab mirrors Wine; two cards for a dual-installed title; the honest Overcooked-2 message);
    merge `dxmt-dualbottle-fixes` → `main`.
- **🧹 Full-project cleanup COMPLETE (2026-07-02, 3 tiers — robustness, dedupe, structure; 12 phases,
  each landed green).** Branch `dxmt-dual-bottle-backend` merged to `main` (ff); all phases on `main`.
  **Final verification:** `swift build` zero warnings, **305 tests green**, `Scripts/build-app.sh`
  assembles + ad-hoc-signs `dist/Silo.app`, `SILO_SMOKE=1` run passes, `git status` clean.
  Remaining (needs a human/on-device): a `Scripts/dev.sh` visual pass over the deduped views (library
  grid, both settings sheets, both bottle sections) + the next `build-wine` CI dispatch exercises the
  shared wrapper-check script. Phase log:
  - **Phase 0:** `.dxmt-build/` + `.dxmt-build-fullrun.log` gitignored (670 MB build artifacts).
  - **Phase 1:** `ConfigStore` recovery copy — every save refreshes `config.json.bak`; a
    present-but-corrupt primary restores the last good save (and self-heals the primary) instead of
    silently wiping all state. A *missing* primary still resets (deliberate).
  - **Phase 2:** swallowed errors surfaced. `DiscoveryEngine` distinguishes an *unreadable* primary
    library (`libraryUnreadable`, thrown) from the benign no-library-yet (`steamDirNotFound`, silently
    skipped); the library shows a per-bottle failure status (or `.error` when nothing else can show —
    LibraryGridView's error case is now reachable). `GameSettingsViewModel.save() -> Bool` +
    `errorMessage` (sheet only dismisses on success). A failed `lastPlayed` write after launch says the
    config is unwritable. `deleteBottle` failures say "remove it in Finder: <path>". `resolveMessage`
    maps the whole launch stack (exe-not-found / wineboot / DXMT-clone / linker-source-missing) to
    actionable text and all catch-sites route through it. 282 tests green.
  - **Phase 3:** correctness fixes. (1) **Manual-game shortcuts route through `BottleResolver`**
    (`GameLibraryViewModel.makeShortcut`, replaces `AppEnvironment.makeManualGameShortcut`) — a DXMT
    game's Desktop `.app` now snapshots the DXMT variant runtime + overrides instead of silently using
    the base/GPTK env; failures surface in the status bar. (2) Bottle tools (`setSteamBottleRetina` /
    `openWineTool`) take a `GraphicsBackend` (default `.gptk`) so the DXMT bottle can get Retina/winecfg
    (UI row lands with Phase 7's shared component). (3) `GameAppShortcut` writes atomically.
    (4) `deQuarantine` returns a `HardeningOutcome`; `RuntimeManager.lastHardeningIssue` +
    GPTK-import `onWarning` surface a failed de-quarantine/re-sign at install time ("Gatekeeper may
    refuse…") instead of a cryptic launch failure (new `LockedBox` Mutex util). (5) `LogTailer.start`
    creates/reads the log OFF the main actor (generation-guarded against stale arms). 287 tests green.
  - **Phase 4:** no more sync disk probes in SwiftUI body evaluation (bottles can live on a
    slow/disconnected external volume). `GameLibraryViewModel.steamInstalledBackends` = off-main cache
    (probed by `refreshSteamInstalled()`, called by every `load()`); `steamReady`/`steamInstalled(_:)`
    + `AppEnvironment.dxmtSteamReady` read it. `SteamBottleViewModel.steamInstalled` cached the same way
    (`refreshInstalled()` at bootstrap; `setUp` sets it). **Invalidation wiring:** `onSteamInstalled`
    fires after a fresh install → AppEnvironment reloads the library, so the onboarding gate flips
    without a relaunch (pinned by a wiring test — a missed invalidation would stall onboarding).
    290 tests green.
  - **Phase 5:** the co-residency sync rule (`WINEMSYNC=1`, strip `WINEESYNC`) now lives in ONE place —
    `Silo.enforceMsync` / `msyncWineEnvironment` — adopted by all five sites that each rebuilt it
    (`makePlan`, `stopGame`, `runWineTool`, `WineTools.environment`, `SteamBottle.steamEnvironment`).
    Zero behavior change (pinned by the exact env assertions across those suites). 292 tests green.
  - **Phase 6:** `GraphicsLinker` mechanics dedupe — `isGPTKModule`/`isDXMTModule` parameterize one
    `isOverlayModule(_:prefixes:)`; the witness idempotency check and the per-dll+`.so` copy loop are
    shared (`witnessMatches`, `copyModules`). SEMANTICS untouched: GPTK keeps its exact choreography
    (pre-witness framework-link self-repair → copy → re-link; no `wineWinDir` creation), DXMT keeps its
    dir creation. Pinned by the idempotency/self-repair/symlink suites + new direct helper tests.
    294 tests green.
  - **Phase 7:** view dedupe. `GameTileCard` = the one library-tile chrome (artwork band, three-state
    Play/Launching/Stop button, menu, hover treatment) — Steam + manual tiles now inject only their
    artwork/subtitle/menu/confirmations. `PerformanceFlagsSection` + `LaunchOptionsSection` shared by
    both settings sheets (manual sheet gains the guidance footers). `SteamBottleControls` = the one
    Setup/Launch/Reset-login/log block for the GPTK + DXMT settings sections; the **DXMT section gains
    a Repair row** (winecfg/regedit/control on the DXMT bottle, the Phase-3 backend-aware tools) and
    the **Retina toggle now writes the registry key into EVERY installed bottle** (one preference, both
    bottles consistent). No view tests per repo convention; logic unchanged (VM suites). 294 green.
  - **Phase 8:** scripts dedupe. `Scripts/check-webhelper-wrapper.py` = the ONE load-bearing CEF-flag
    guard (was duplicated between `build-wine.sh` and `build-wine.yml` — a drift there ships a broken
    Steam login); verified on synthetic pass/fail PEs. `Scripts/bootstrap-x86-brew.sh` = the shared
    Rosetta + x86_64-Homebrew bootstrap for `build-wine.sh` + `build-dxmt.sh`. `bash -n` + YAML-parse
    clean; CI proper validates on the next workflow dispatch. Toolchain pins untouched.
  - **Phase 9:** `GameProcessCoordinator` — the live-process bookkeeping (PIDs, kqueue exit observers,
    graphics-fallback monitors) moved out of `GameLibraryViewModel` into SINGLE tables keyed by
    `GameID{.steam(appID)|.manual(uuid)}`, replacing the four parallel Steam/manual dictionaries + 8
    observe/exit/clear/watch methods. The VM's public API (`isRunning`/`isBusy`/`isAnythingRunning`/
    `terminateAllSync`) is unchanged (zero view edits); `runningPIDs`/`manualRunningPIDs` remain as
    computed projections so the 507-line VM test suite passed UNMODIFIED. New coordinator tests pin the
    pid-match stale-exit guard, re-track cancellation, clear-stops-monitor, and exact-PID terminate.
    300 tests green.
  - **Phase 10 (a/b/c):** AppEnvironment decomposition, three green commits. **(a)** `BackendServices`
    = one keyed bundle (bottle + client session + settings VM) per `GraphicsBackend`, built in a loop
    (killing the gptk/dxmt construction copy-paste); pre-bundle names kept as computed forwards so
    views/tests were untouched. **Bonus fix:** `anythingRunning` now checks EVERY backend's session —
    a live DXMT Steam client blocks bottle relocation like the GPTK one. **(b)** `UpdateCoordinator`
    (`env.updates`) owns the inline self-update flow + its state. **(c)** `BottlesRelocationCoordinator`
    (`env.bottles`, in Provisioning/ next to `BottleRelocator`) owns the move flow;
    relocation-via-relaunch design unchanged; `isBlocked` late-bound to `env.anythingRunning`.
    AppEnvironment is now ≈300 lines of composition + thin orchestration. 301 tests green.
  - **Phase 11:** `RuntimeVariants` direct tests (the one real coverage gap): GPTK prepares in place
    (no clone), DXMT clones to `<root>-dxmt` + overlays the CLONE only, an existing clone survives
    re-prepare (idempotency — a re-clone would wipe in-clone state), `variantWine` is pure path math.
    305 tests green.
- **🩹 Two follow-up fixes (2026-07-05):**
  - **Runtime install no longer ad-hoc re-signs.** The install hardening ran `codesign --force --sign -
    --deep <runtime-dir>`, which ALWAYS failed (`bundle format unrecognized` — a runtime root is a plain
    `bin/lib/share` tree, not a bundle) and surfaced a scary "couldn't re-sign… Gatekeeper may refuse"
    warning after the cleanup made hardening report its result. Re-signing is also unnecessary: the
    runtimes are x86_64 (run unsigned under Rosetta) and GPTK's D3DMetal must keep Apple's signature.
    Removed the whole re-sign path (`reSign` param, the codesign branch, `HardeningOutcome.signed`,
    `RuntimeManager.harden`); `deQuarantine` now only strips `com.apple.quarantine` (the load-bearing
    step). Warnings now fire only on a genuine de-quarantine failure.
  - **`Scripts/test.sh` now fails when tests fail.** `swift test` under the CLT framework-search-path
    invocation printed Swift Testing failures but exited 0 on a full-suite run (verified Swift 6.3.3) —
    and `release.yml` gates publishing on this script, so CI could ship a broken build. test.sh now tees
    output and exits non-zero if any `✘` failure line appears OR swift test itself errors. Verified: clean
    → exit 0, deliberate failure → exit 1.
- **🪟 Settings UX pass (2026-07-05):** DXMT is now its own **runtime tab** (`DXMTManagerView`)
  alongside Wine + GPTK — Settings tabs are General · Wine · GPTK · DXMT. The whole DXMT concern
  (runtime download/import + its Steam bottle + repair tools) moved out of the General tab into the
  DXMT tab, so General is just the primary Steam bottle, bottle tools, bottle location, and updates.
  Trimmed explanatory captions across onboarding + settings (kept labels, status/error messages, and
  warnings) to cut visual clutter. 305 tests still green; app assembles + smoke ok.
- **🧩 DXMT as a second graphics backend — dual-bottle feature built end-to-end (2026-06-30, 267 tests green).**
  Reverses the GPTK-only stance (and M87's DXVK removal) per the user's design; `CLAUDE.md` "Graphics
  backends" rewritten to match. Branch `dxmt-dual-bottle-backend`. **Done + green:**
  - **Deterministic core (backend ⇔ runtime ⇔ bottle):** `GraphicsBackend{gptk,dxmt}` = single source of
    truth (per-backend `dllOverrides`/`overlaysExternalFramework`); `makePlan` emits exactly one backend's
    builtin set (determinism test: DXMT never leaks GPTK's). `GraphicsLinker.overlayDXMT`. `RuntimeVariants`
    (GPTK in place; DXMT = APFS clonefile clone + overlay) + `BottleResolver` (the one `(game,backend) →
    {prefix,wineBinary,graphics}` dispatch; refuses an unconfigured secondary backend).
  - **Models:** `ManualGame.backend` (tolerant decode) + `SteamApp.backend` (discovery-derived).
  - **Manual games:** `playManual` → resolver → a DXMT manual game runs on its cloned DXMT runtime in its
    own bottle. Backend picker in Add-a-Game + settings.
  - **Two Steam bottles:** `AppPaths.steamBottle(_:)` → `SteamBottle` (GPTK) / `SteamBottle-DXMT`.
    `SteamBottle` + `SteamClientSession` are backend-aware; `AppEnvironment` runs a GPTK + a DXMT bottle/
    session. `play/stop/openWinecfg` route by `game.backend` (DXMT Steam game → DXMT bottle on `/wine-dxmt`,
    only that bottle's client online). Discovery scans BOTH bottles, tags each game. Steam clients run on
    base wine (CEF; the co-resident game picks the variant — shared wineserver). **No login sync** (machine
    tokens are per-prefix → sign into each bottle once, by design).
  - **UI:** per-card backend tag on EVERY library card (Steam + manual); onboarding "Older games (DXMT) —
    optional" section + a General-settings DXMT section. `GraphicsFallback` backend-aware.
  - **DXMT runtime delivery:** **auto-download** from Silo's Releases (`AppEnvironment.downloadLatestDXMT`
    → `RuntimeManager.installDXMT`, reusing the Wine downloader engine — SHA-256 verify + extract +
    de-quarantine/ad-hoc-sign) OR manual folder import. One-click "Download…" in onboarding + Settings.
  - **Decision:** GPTK keeps the existing `SteamBottle` dir (no migration of the multi-GB prefix); DXMT is a
    sibling. Dropped the plan's `SteamBottle-GPTK` rename + `SteamLoginSync`.
  - **DXMT build — BUILDS on-device (macOS 26 Tahoe + Xcode 26.6, 2026-06-30):** `Scripts/build-dxmt.sh`
    (local) + `.github/workflows/build-dxmt.yml` (CI) build **DXMT v0.72 from upstream `3Shain/dxmt`** (the
    version CrossOver 26 bundles) against the published `wine-cx-*` CrossOver Wine, via DXMT's canonical
    Meson build, x86_64 to match the Wine. Full `meson compile` succeeds; `dxmt.tar.xz` (6.5 MB) ships
    `x86_64-windows/{d3d11,dxgi,d3d10core,winemetal}.dll` + `x86_64-unix/winemetal.so` (all builtin) — the
    exact tree `importDXMTRuntime`/`overlayDXMT` expect. Pins in `versions.env`. Real bugs fixed while
    validating:
    - **Toolchain:** llvm-mingw (clang) is REQUIRED — v0.72 doesn't compile with Homebrew GCC-mingw (tested:
      `std::setfill`/libc++ deps). It's DXMT's own pinned, intended toolchain.
    - **Native clang:** pin `/usr/bin/clang -arch x86_64` via a meson native file — llvm-mingw/llvm@15 both
      ship a bare `clang` that shadowed the Apple clang → `ld: library 'System' not found`.
    - **Metal:** Xcode 26 ships `metal` but its toolchain is a separate ~688 MB component; fetch it + probe
      an actual compile (a `-f metal` check is insufficient).
    - **Layout:** `-Dwine_builtin_dll=true` (v0.72 defaults false → d3d in system32); package the
      `x86_64-windows` + `x86_64-unix` sibling dirs.
  - **Decision:** GPTK keeps the existing `SteamBottle` dir (no migration of the multi-GB prefix); DXMT is a
    sibling. Dropped the plan's `SteamBottle-GPTK` rename + `SteamLoginSync`.
  - **PENDING (final on-device):** publish `dxmt-v0.72-cx26.2.0` (build-dxmt chained off wine-autoupdate, or
    `gh release`), Download it in Silo → Settings → DXMT, then confirm DXMT renders Overcooked 2.
- **✨ Tier-1 features from the Whisky study (2026-06-30, 239 tests green).** Five features mined from
  Whisky (the closest analog launcher) + Apple's GPTK materials, each with tests:
  1. **Retina/HiDPI toggle** for the Steam bottle (`WineTools.setRetinaMode` → `HKCU\…\Mac Driver\RetinaMode`;
     persisted in `BackendConfig.retinaMode` with a tolerant decoder so old config never wipes). Settings →
     General → "Bottle tools". The standard fix for wrong-sized game windows.
  2. **Wine repair tools** (winecfg / regedit / Control Panel + "Reveal Bottle in Finder") — escape hatch to
     fix a prefix by hand. Routes through the existing `LaunchOrchestrator.runWineTool`, which gained
     `WINEMSYNC=1` (shares the bottle's wineserver, no 2nd-server fork — also fixes the existing callers).
     `WineTools` is now registry-only (no duplicate tool-launcher).
  3. **Structured launch-log header** (`LaunchPlan.logHeader`, pure): every launch log opens with the
     resolved exe/args/cwd/env (sorted), written before spawn → a black-window report is self-explanatory.
  4. **Opt-in kill-on-quit** (Settings toggle, default off): `RootView`'s `willTerminate` hook →
     `GameLibraryViewModel.terminateAllSync` SIGTERMs only the games Silo launched, never the co-resident
     Steam client (test-verified).
  5. **PE icon extraction for manual games** (`PEIcon`, clean-room PE/.rsrc/.ico parser, bounds-checked):
     manual (non-Steam) games now show their `.exe`'s real icon in the grid (parsed off-main, cached). Steam
     games keep cover-art.
  6. **Game-Mode `.app` shortcut** for manual games (`GameAppShortcut`): "Create Desktop Shortcut" writes a
     standalone `.app` (categorized `public.app-category.games` → macOS Game Mode) that execs wine directly
     with a snapshot of the real launch env. Steam-game shortcuts deferred (need co-resident orchestration).
  Verified earlier vs Whisky: its `WINEESYNC`-under-msync quirk is GONE in GPTK 4 (NOT adopted); skipped
  DXVK/winetricks/custom-registry-UI/CLI per Silo's constraints.
- **🟢 GPTK D3DMetal CONFIRMED working — it IS Silo's active graphics path (2026-06-30).** Decisive
  on-device positive control: **We Were Here (582500)** launched co-resident under GPTK with verbose
  logging renders **D3D11 through D3DMetal**, proven by THREE independent signals (not a single-signal
  overclaim): (1) `d3d11.dll` + `dxgi.dll` load as **`builtin`** (GPTK's overlaid DLLs, not the native
  wined3d redist copies); (2) its Unity `Player.log` reports `Direct3D 11.0 [level 11.1]`, adapter
  **"AMD Compatibility Mode (ID=0x66af)"** — D3DMetal's signature fake adapter (wined3d-on-MoltenVK would
  report "Apple M4 Pro"); (3) **ZERO** wined3d/Vulkan/dlopen/feature-level signatures across 405 verbose
  lines (wined3d ALWAYS prints `err:winediag:…Using the Vulkan renderer` — absent). So the M83 "Bloons
  renders" gate is **vindicated**, the `GPTK-4.0_beta_1` + `wine-cx-26.2.0` pairing works, and the
  dlopen-layer fix (`linkD3DMetalFramework` symlink, self-repairing) holds.
  - **"How did wined3d slip in?" — it didn't.** wined3d lives *inside Apple's GPTK `d3d11.dll`* (built
    from wine d3d11 source + a D3DMetal backend + a `unix_call_fallback`). Silo is GPTK-only (DXVK removed
    M87) and never added a wined3d path. The fallback is GPTK's own, triggered only when a specific game's
    D3DMetal device-creation fails.
  - **Overcooked! 2 is a GAME-SPECIFIC exception, not a global failure.** Its `D3D11CreateDevice` via
    D3DMetal fails (opaque — inside closed GPTK; `d3dm_print`/os_log give nothing), so GPTK's d3d11 falls
    to its internal wined3d → `None of the requested D3D feature levels is supported` → "failed to
    initialize graphics." We Were Here (same Unity/D3D11 family) succeeds, so this is Overcooked-specific.
    **Prime lever: a different / non-beta GPTK version** (user can supply other `.dmg`s) — the beta likely
    matters for this class. RULED OUT for the global path: arch, native-redist shadowing, Metal-unavailable,
    dlopen. **Correction of my prior STATUS:** "device creation STILL fails (UNRESOLVED, casts doubt on
    whether GPTK renders ANYTHING)" was overgeneralized from Overcooked alone and is now disproven.
  - **Verbose wine logging for local builds (07c1c1e):** `Silo.wineDebug` = `+loaddll` locally, `-all`
    under CI (gated on `SILO_QUIET_WINE`, set by `build-app.sh` only when `$CI`). `WINEDEBUG=-all` had been
    *hiding* the very fallback `fixme:winediag` signatures the `GraphicsFallback` guardrail keys on — so the
    guardrail can now actually fire in dev. Shipped app stays silent automatically.
  - **Guardrail (shipped, working):** `GraphicsFallback` + `GraphicsFallbackMonitor` surface "GPTK didn't
    engage — fallback graphics" for the failing class instead of a silent "Launched". 224 tests green.
  - **GPTK 4 best-practice investigation (2026-06-30, read Apple's docs + cloned `apple/game-porting-toolkit`).**
    Key correction to the premise: **GPTK 4 is a NATIVE-Metal-porting toolkit** (AI agent skills + Metal
    Shader Converter + metal-cpp + native samples; prereqs macOS 27 / Xcode 27). The Windows-game
    "evaluation environment" (the D3DMetal that Silo overlays) is positioned as a **developer triage/eval
    tool**, not a documented end-user runtime. The repo has **ZERO** Wine/D3DMetal launcher-integration
    guidance (grepped the whole tree) — the only launch-env vars Apple documents are Metal-level
    (`MTL_HUD_ENABLED`, `MTL_HUD_LOG_ENABLED`, `MTL_CAPTURE_ENABLED`). So there is **no Apple reference
    implementation to "match"** for Silo's overlay-into-CrossOver-wine approach; Silo's launch env already
    matches the de-facto launcher standard (WINEPREFIX iso, WINEMSYNC, `ROSETTA_ADVERTISE_AVX=1` default-on,
    DYLD→lib/external, builtin d3d overrides, the D3DMetal.framework symlink) and is **proven working**
    (We Were Here). Overcooked-class device-creation failures are **D3DMetal's own feature/format limits**
    (Apple's `debugging-rendering-issues` skill flags Apple-GPU format gaps, e.g. `DXGI_FORMAT_D24_UNORM_S8_UINT`
    is not universally supported) — NOT a Silo implementation bug. Levers for that class: a different/non-beta
    **GPTK 4** build, or per-game Unity graphics args (`-force-feature-level-11-0` / `-force-d3d11-no-singlethreaded`).
- **🏷️ Release v0.2.1 (2026-06-29).** Patch over v0.2.0. (a) **Adversarial multi-agent quality audit**
  closed in four tiers — P0: readiness **TOCTOU** fixed (kqueue is edge-triggered; re-check after arming) +
  the M114 event-driven gate now tested **live** (`FileWatch` + readiness, previously never run with
  `readinessTimeout>0`); P1: `makePlan` exhaustiveness gaps (WINEDLLOVERRIDES `;`-merge, perf-flag
  propagation) + `BottleRelocator` failure paths (rollback, non-writable dest) covered, `play()` now
  surfaces a Steam-couldn't-start failure instead of launching against a dead client; P2: stale docs fixed +
  dead public surface removed (`installLocation`, `SteamBottle.isProvisioned`, `SteamStoreDetails.categories`
  /`.directXVersion`) + `KeyValuesParser` depth cap (no stack-overflow on hostile `.acf`) + manifest size
  guard; P3: PID maps encapsulated, denylist also strips `extra`, `..`-escape guard on relative exe, store
  fetch via `requireHTTPS`, new `RuntimeHardening`/`Filesystem` tests. **216 tests / 36 suites green; clean
  build.** (b) **GitHub Pages site** (`docs/`, Velox-style) — landing page at mikaelhug.github.io/Silo.
- **🏷️ Release v0.2.0 (2026-06-29).** Minor bump from 0.1.1 via `versions.env`. Highlights since 0.1.1:
  **manual non-Steam .exe games** (each in its **own isolated bottle**), **redistributables hidden**
  (`LastOwner==0`), **relocatable bottles** (move to another disk/external drive — % progress, exFAT guard),
  **versions.env single-source-of-truth**, **fully event-driven** (every sleep/poll removed; readiness via a
  kqueue watch on Steam's `ActiveProcess`), and a compact fixed-size **Settings** window. 202 tests / 32
  suites green; clean build (no warnings). Code/runtime production-quality (0% idle CPU, ~50 MB, no leaks);
  remaining ship-to-others gaps are on-device validation + notarization (human-gated), not code.
- **✅ M114 — removed every sleep/poll; readiness is now event-driven.** No fixed waits anywhere:
  - **Cold-start 10s grace → gone.** `SteamClientSession` now resolves the instant the co-resident Steam
    is ready via a **kqueue watch on the prefix's `user.reg`** for Steam's `ActiveProcess` pid (exactly what
    a game's `SteamAPI_Init` reads) — `SteamReadiness` (pure parse, unit-tested) + the reusable `FileWatch`.
    A cold launch waits only as long as Steam actually takes, not a flat 10s. The one remaining `Task.sleep`
    is a **bounded failsafe** (`readinessTimeout`, default 20s) that only fires if the signal never arrives
    (so a wrong signal can't hang a launch) — it is NOT the mechanism.
  - **Status auto-dismiss (6s) → gone:** the status bar shows the last action until replaced (no timer).
  - **Update-check spinner floor (700ms) → gone:** the spinner reflects the real check duration.
  - **Log-viewer throttle (150ms) → gone:** replaced with timer-free per-main-actor-turn coalescing (still
    event-driven, still coalesces bursts). Extracted `FileWatch` to `Support/` (shared by the log tailer +
    the readiness watch).
  - 202 tests / 32 suites green; clean build (no warnings); app reassembled.
- **✅ M112/M113 — single source of truth for versions (`versions.env`, Velox-style).** The app version was
  hard-coded in `Silo.swift` AND duplicated as a fallback in `build-app.sh`. Now `versions.env` (repo root)
  is the ONLY place a version is edited — `SILO_VERSION`, `SILO_GITHUB_REPO`, `CROSSOVER_VERSION` (the
  CrossOver FOSS wine-build input). `Scripts/gen-versions.sh` mirrors it into the committed (generated,
  DO-NOT-EDIT) `Sources/SiloKit/Versions.swift` (`Versions` enum); `Silo.version`/`updateRepo`/`wineRepo`
  read from it. `build-app.sh` regenerates + sources `versions.env` (dropped the grep + hard-coded version
  fallback); `build-wine.sh` defaults its CrossOver version to `CROSSOVER_VERSION`. A unit test fails if
  `Versions.swift` drifts from `versions.env` (verified). M113: scrubbed coincidental version literals from
  update test fixtures (arbitrary "current"/decoy-release versions that happened to equal the live one) so
  the live version lives ONLY in `versions.env` + its generated mirror. 197 tests / 31 suites green; clean
  build; app reassembled (the Info.plist version flows from the env).
- **✅ M111 — bottle move now has a progress bar + refuses exFAT/FAT.** Building on M109–M110:
  - **Progress bar.** `BottleRelocator` now does a byte-counting recursive copy for cross-volume moves
    (same-volume stays an instant rename) — preserves symlinks (a Wine prefix is full of them), sums total
    bytes up front, and reports a throttled `0...1` fraction. `AppEnvironment.bottlesProgress` drives a
    determinate `ProgressView` with a % label in Settings → Bottles (indeterminate spinner until the first
    fraction). Rollback unchanged (sources removed only after every dir copies).
  - **exFAT guard.** `Filesystem.isFATFamily` (via `statfs` `f_fstypename`) — `moveBottles` refuses an
    exFAT/`msdos`/`vfat` destination ("can't hold a Wine bottle, no symlink support — reformat as APFS / Mac
    OS Extended") rather than silently creating a broken prefix. Injectable check for tests.
  - 195 tests / 30 suites green; clean build (no warnings); app reassembled.
- **✅ M109–M110 — bottles are relocatable (move to another disk / external drive).** App state
  (config/logs/runtimes) stays under Application Support, but the **bottles** (Steam + every manual game's)
  now live under a configurable `AppPaths.bottlesRoot` (default = supportDir).
  - `BottlesLocation` persists the chosen root in a tiny file read SYNCHRONOUSLY at startup (`AppPaths.
    standard`), so every derived bottle path is correct from the first frame (M109).
  - `BottleRelocator` does a validated old→new move (writable + not-occupied checks; cross-volume
    copy+delete; best-effort rollback so it never half-relocates) (M109).
  - `AppEnvironment.moveBottles(to:)` / `resetBottlesLocation()`: refuse while anything's running, relocate
    off the main actor, persist, then **relaunch** to adopt the new root everywhere (AppPaths is injected
    by value). `anythingRunning` gate (M110).
  - UI: **Settings → General → Bottles** — shows the location (+ an "isn't reachable, is the drive
    connected?" warning when a relocated drive is ejected), **Move…** (folder picker → `<chosen>/Silo
    Bottles`), and **Reset to Default**; a spinner while moving (M110).
  - 193 tests / 30 suites green; clean build (no warnings); app reassembled.
- **✅ M107–M108 — each manual (non-Steam) game now runs in its OWN isolated bottle.** Steam games still
  share the one Steam bottle (Steamworks needs co-residency), but manual games no longer do — each gets a
  private Wine prefix at `~/Library/Application Support/Silo/ManualBottles/<uuid>` (own registry/drive_c/
  winecfg), so they can't pollute each other or Steam.
  - `WinePrefixProvisioner` (M107) = reusable `wineboot --init` for any prefix; `SteamBottle` delegates to
    it (DRY). `AppPaths.manualBottle(id)`.
  - VM (M108): `ensureManualBottle` (idempotent boot), play/install/stop/winecfg use `paths.manualBottle(id)`,
    `removeManual` deletes the bottle, `discardManualBottle` cleans up an unsaved draft.
  - UI: **Add Game** provisions the game's bottle (installer runs into it; a "Setting up…" spinner; Cancel
    discards a draft bottle). Manual settings sheet gains a **Bottle** section ("Run Installer in this
    bottle…", "Show bottle in Finder"); the tile's Wine Config opens the game's own bottle.
  - 187 tests / 29 suites green; clean build (no warnings); app reassembled.
- **✅ M101–M105 — non-Steam (.exe) games + hide Steam's redistributables.** Two core-app changes:
  - **Redistributables no longer surface as a game (M101).** Root cause: discovery parsed every
    `appmanifest_*.acf`; "Steamworks Common Redistributables" (228980) looks like a normal manifest. The
    principled signal (verified on-device): Steam auto-installs shared packages with `LastOwner == 0`,
    while user-owned games carry the owner's SteamID64. `SteamApp.isSharedSystemApp` + a DiscoveryEngine
    filter — not a name match. (An exe-presence heuristic would wrongly drop real games like Split Fiction,
    whose exe is nested.)
  - **Add non-Steam .exe games (M102–M105).** New `ManualGame` model persisted in `config.json`
    (backward-compatible tolerant decoder so a new key never wipes existing config); `LaunchOrchestrator.
    launchManualGame` + `runInstaller` (reuse `makePlan`, which lost its long-dead `app:` param); a
    UUID-keyed manual run-state in `GameLibraryViewModel` (Steam path untouched); and the UI: an
    **Add Game** wizard (Run Installer → Choose .exe → Add), `ManualGameTileView`, and a manual settings
    sheet. Manual games launch in the shared bottle prefix under GPTK without needing Steam.
  - 184 tests / 28 suites green; clean build (no warnings); app reassembled. Commits M101–M105.
- **✅ M100 — polished, stateful Updates UI in Settings → General.** Replaced the bare
  version/button/text rows with one self-contained status row that morphs between states (a `Phase` enum
  → icon + tint + title + subtitle + action): **Check Now** shows an animated spinner (held for a ~700 ms
  minimum so the loading always reads as deliberate), then the result cross-fades in — a green
  ✓ "You're on the latest version" or an accent ↓ "Version X is available" with a prominent **Update &
  Relaunch** button; install progress (downloading/installing) and a ⚠ failed+Retry state share the same
  row. Smooth (`.smooth(0.32)`) animation + `contentTransition(.opacity)` on the text + a scale/opacity
  transition on the icon. Mirrors the Wine tab's "load → result surfaces" flow. Dropped the now-redundant
  `AppEnvironment.updateMessage` (the view derives all copy from `updateCheck`). 175 tests green; clean build.
- **✅ M99 — code-rot sweep after the settings reshape (M94–M98).** Audited every file the settings
  reshaping touched. Removed **dead code**: `PathPickerRow` (the manual-paths picker, orphaned when the
  "Advanced (manual paths)" disclosure was dropped) and `BackendSettingsViewModel.isConfigured` (declared,
  never read). Fixed **stale references**: a user-visible onboarding string and a doc comment still said
  "Advanced → …" (now "Settings → General"); a leftover duplicate doc line called the Settings window "a
  sheet (Wine/GPTK paths)"; and "Wine Manager" / "GPTK Manager" doc mentions across `RuntimeViewModel`,
  `BackendSettingsViewModel`, `BackendConfig`, `WineInstall` (+ a test) now say "the Wine/GPTK settings
  tab". Dropped the stale "experimental" framing on `SteamBottleViewModel`. Verified all readiness flags,
  VM members, and picker helpers are still live. 175 tests green; clean build (no warnings).
- **✅ M98 — dropped settings explanatory footers + "already latest" update message.** Removed the
  descriptive footer `Text` under **Steam bottle**, **Updates** (General tab), **Wine**, and **GPTK** —
  the sections speak for themselves. Added an "already latest" confirmation to the app updater: a manual
  **Check for Updates** (or the bootstrap auto-check) now sets `AppEnvironment.updateMessage` to "You're on
  the latest version (X)" when current (nil when an update is available — the install button says it — or on
  offline), shown under the Check button. Mirrors the Wine tab's "already installed" message. 175 tests
  green; clean build (no warnings).
- **✅ M97 — Wine "install latest" no-op when current + a manual update check.** (1) `RuntimeViewModel.
  installLatest` now short-circuits when the newest published Wine is already installed — instead of
  re-downloading the ~250 MB build it reports "Latest Wine (X) is already installed" (and adopts it as
  default if none set). (2) Added a **"Check for Updates"** button to Settings → General → Updates
  (`AppEnvironment.checkForUpdate` + `isCheckingForUpdate`) so the user can re-check on demand, even though
  bootstrap still checks automatically. +2 tests → 175 / 28 suites green; clean build (no warnings).
- **✅ M96 — Settings tabs restructured to General / GPTK / Wine.** The Settings window now has three
  top-level tabs: **General** (the former Steam-bottle pane, with the app version + inline updater moved to
  a "Updates" section at the bottom — `GeneralSettingsView`, renamed from `BackendSettingsView`), **GPTK**
  (`GPTKManagerView`), and **Wine** (`WineDownloadView`). Removed the combined "Runtimes" tab + its
  `WineManagerView` wrapper (the GPTK/Wine segmented sub-tabs are now top-level tabs), and the standalone
  `UpdatesView` (folded into General). 173 tests / 28 suites green; clean build (no warnings).
- **✅ M95 — UI refinements (6 changes).** (1) Renamed "Advanced Settings" → **Settings** and made it the
  standard macOS **Settings window** (app-menu "Settings…" / ⌘, via a `Settings` scene + `openSettings`;
  the Library toolbar gear now opens it). Tabs: **Steam Bottle**, **Runtimes**, **Updates**. (2) Removed the
  Status section (Ready-to-launch / Default Wine / Default GPTK) and (3) the "Advanced (manual paths)"
  disclosure + the now-vestigial Save button from `BackendSettingsView` (it's just the Steam-bottle pane
  now). (4) **Removed the experimental HW-accelerated Steam UI** entirely (`cefHardwareArgs` /
  `hardwareAccelerated` everywhere) — on-device it only black-screened, confirming the ANGLE-D3D11-under-GPTK
  limit. (5) **Fixed the GPTK Runtimes list showing wine runtimes** — the M83 overlay copies
  `D3DMetal.framework` into the wine runtime's `lib/external`, so `GPTKImporter.installed()` matched it;
  now excludes any dir with a wine binary. (6) **Fixed the updater offering a Wine version as an app
  update** — it queried `/releases/latest` (often `wine-cx-*`); now fetches the release list and considers
  only the app's own `v*` releases (`isAppRelease`). 173 tests / 28 suites green; clean build.
- **✅ M94 — UI: single-pane Library + consolidated Advanced Settings.** Removed the sidebar entirely
  (`RootView` is now just `NavigationStack { LibraryGridView() }`); deleted `SidebarView`/`SidebarItem` and
  the **About** pane. **Advanced Settings** (Library toolbar → gear) is now a `TabView`: **Backend** (the
  former `BackendSettingsView`), **Runtimes** (the former Wine Manager — GPTK + Wine tabs), and **Updates**
  (new `UpdatesView` = version + the inline updater, replacing About). Update availability also surfaces as
  a small "· Update vX.Y.Z available" note to the right of the "X games" subtitle. 173 tests / 28 suites
  green; clean build. (Pending: a real Steam logo for the Steam button needs a bundled asset — SF Symbols
  has none and I won't fabricate Valve's mark; kept the SF Symbol for now.)
- **✅ M93 — unify the live Steam client under one owner (fixes the double-spawn bug).** The bottle's
  Steam client had TWO uncoordinated owners: `GameLibraryViewModel` tracked it (PID + coalescing +
  cold-start grace), while `SteamBottleViewModel.launchSteam` spawned its OWN untracked copy — so clicking
  Advanced → "Launch Steam" then Play on a game could start a second client (the Library's `steamPID` was
  still nil). Extracted **`SteamClientSession`** (`@MainActor @Observable`) as the single owner of the live
  client: PID tracking, launch coalescing, cold-start grace, the experimental HW-accel flag, and
  `ensureRunning()`/`sendURL()`. Both view models now route through it (Library `openSteam`/`play`/install/
  uninstall and settings `launchSteam` → `session.ensureRunning()`), keeping their distinct roles
  (operational library vs setup/admin) but with ONE tracked client. New test proves the cross-VM case
  (settings launch + Play → exactly one client). 173 tests / 28 suites green; clean build (no warnings).
  (This was the architecture finding I'd deferred at M88; safe to do now with M89's coalescing coverage.)
- **✅ M92 — Phase 5: hardware-accelerated Steam bottle (experimental opt-in path; on-device test needed).**
  Important framing first: **games launched from the bottle are ALREADY hardware-accelerated** — GPTK
  D3DMetal, proven on-device (Bloons TD 6, M83). Only the **2D Steam *client* UI** is software-rendered
  (SwiftShader), a deliberate CEF black-window workaround. That workaround predates the **M83 overlay** that
  made GPTK's D3D11 actually work, so CEF's GPU path (ANGLE→D3D11→D3DMetal) *might* now render where it
  couldn't before. Added an **opt-in experimental HW path** to test that:
  - `SteamBottle.cefHardwareArgs` + `steamEnvironment(hardwareAccelerated:)` — enables CEF's GPU process
    (`--use-gl=angle --use-angle=d3d11`, drops `--disable-gpu`/`--use-gl=swiftshader`/`STEAM_DISABLE_GPU_PROCESS`)
    and points the DYLD fallbacks at the runtime's overlaid D3DMetal (same wiring a game launch uses) so
    ANGLE's D3D11 can reach Metal. Default launch stays software (verified).
  - Toggle: **Advanced Settings → Steam bottle → "Hardware-accelerated UI (experimental)"**, then Launch Steam.
  - **Honest caveat:** our own GeoGuessr/Electron test showed ANGLE's D3D11 backend FAILS under GPTK
    (`eglInitialize D3D11 failed`) even post-overlay, so this may still black-screen; and even if it renders,
    the surface may not present. It's opt-in precisely so it can't break the working software default.
  - 172 tests / 28 suites green; clean build; `dist/Silo.app` reassembled.
- **✅ M91 — Phase 4 performance review (agentic).** 4 lenses (UI re-layout, main-actor blocking,
  redundant work, I/O) → skeptical verify → only 3 real worth-doing fixes (the codebase was already
  perf-clean since the 100%-CPU fix + polling removal): (1) roomier `URLCache.shared` (32 MB mem / 128 MB
  disk) so library cover-art is a cache hit on scroll-back, not a re-fetch; (2) hoisted `GameLibraryVM.
  filtered` to compute the filter+sort ONCE per `LibraryGridView` body (was twice — subtitle count + grid);
  (3) `LogTailer` now coalesces log-file write bursts to ~7×/sec (trailing throttle) so a noisy launch
  doesn't re-lay-out the 256 KB monospaced log Text on every kqueue event. No fix-now/high findings.
  171 tests / 28 suites green; clean build (no warnings).
- **✅ M90 — Phase 3 security hardening (agentic adversarial review, 14 findings).** 4 threat lenses
  (download/execute integrity, archive extraction, process-exec injection, error/failure modes) →
  exploitability verification → applied 8 hardenings:
  - **CRITICAL — in-app updater had ZERO integrity check** before replacing+executing the running app.
    Added fail-closed **SHA-256** verification of the release `.zip` against a published `<asset>.zip.sha256`
    (release.yml now ships it) + **https-only** download guard. (App is ad-hoc signed → no Developer-ID/spctl
    to pin; this defeats MITM/CDN tampering. **Defeating a *compromised release* needs notarization** — see
    BLOCKED.)
  - **HIGH — path traversal** via an attacker-named release tag flowing into a `Runtimes/` path: added
    `safeRuntimeComponent` sanitizer + a `runtimesDir`-containment assert; **HIGH — runtime SHA-256 now
    mandatory** (fail-closed) for the built-in `Silo.wineRepo` (was best-effort-skip).
  - https-only guard on all release-derived downloads (+ `NSAppTransportSecurity` ATS dict, default-deny);
    appmanifest `installdir` path-escape validation; **scrub `DYLD_INSERT_LIBRARIES`/`DYLD_FORCE_FLAT_NAMESPACE`**
    from inherited env for wine children; crash-safe staged GPTK import; honest checksum UI copy.
  - Shared `FileDigest.sha256` + `DownloadGuard.requireHTTPS`. +10 tests → **171 / 28 suites green**; clean build.
- **✅ M89 — Phase 2 test-coverage gaps (agentic, +49 tests → 161).** 4 domain mappers (orchestration,
  error/edge, graphics/runtime, parsing/models) → adversarial verify (real gap + catches a real bug, not
  coverage theater) → 25 verified gaps filled. New: `AppEnvironment.installUpdate` orchestration (no-bundle
  `.failed` + not-newer no-op), `applyBackend` fan-out, full `SteamBottleViewModel` suite, `GameLibraryVM`
  stop/uninstall-guard, and error branches across `Updater`/`RuntimeManager`/`GPTKImporter`/`ConfigStore`/
  `SteamBottle` (download/unpack/replace/wineboot/checksum failures + corrupt-config fallback), plus
  parser/Codable edges (`SteamPresenceStrategy` unknown-case, `EnvFlags` legacy migration + round-trip,
  `AppManifestDecoder`/`LibraryFoldersDecoder`). Test-infra only: `FakeProcessRunner` real terminate +
  incrementing PIDs; `FakeURLProtocol` per-session stub scoping (fixes a shared-registry race). No
  production code touched; **no production bugs found** (all assert existing behavior). 161 tests / 28
  suites green; clean build.
- **✅ M88 — Phase 1 architecture review (agentic, 8 verified fixes).** 4 cross-file lenses (boundaries,
  abstraction value, dependency direction, concurrency-fit) → adversarial verify → 12 actionable, applied
  the 8 safe ones: deleted the vestigial **`BackendResolver`** (it adopted an installed Whisky/CrossOver
  runtime — contradicts #8) + its `detectedSource`; `ProcessRunning.observeExit` now required (dropped the
  dead Noop default that could silently swallow game-exit); propagated the injected runner into `Updater`
  (closed a test-seam leak); removed `AppEnvironment.logTarget` view-type leak; added
  `ConfigStore.updateGame` field-scoped transaction (fixes a `lastPlayed` lost-update vs a concurrent
  settings save); consolidated the backend-config fan-out (`applyBackend` + `applyDefaultWine/GPTK`);
  extracted **`WineRuntimeLayout`** (one home for runtime FS-layout math, mirrors `PrefixLayout`). Stale
  CLAUDE.md actor list fixed. **Deferred** (flagged, regression-risky on validated CEF code): unify the
  Steam-client lifecycle (two VMs own it → possible double-spawn) and an `UpdaterViewModel` extraction.
  112 tests / 25 suites green; clean build (no warnings).
- **✅ M87 — removed the dead `.crossover`/DXVK backend (GPTK-only).** The CrossOver/DXVK fallback was
  advertised across config, UI, and policy but never wired (no DXVK download, no install path) — pure rot
  (decided with the user, 2026-06-28). Collapsed to a single graphics path: deleted `GraphicsBackend` +
  `BackendPolicy` (+ their tests), dropped `GameConfig.backend`,
  `BackendConfig.{crossoverWinePath,dxvkDLLDirPath,wineBinary(for:)}`, `EnvFlags.dxvkHUD`,
  `GraphicsLinker.linkDXVK`, the backend Picker + the CrossOver/DXVK path rows in Advanced Settings, the
  per-game DXVK-HUD field, the GameDetail backend recommendation, and the now-dead `applicationsDirectory`
  autodetect param (it only existed to find CrossOver.app). `makePlan`/`linkGraphics` are GPTK-only.
  Legit "CrossOver **source**" wine-build references (constraint #8) preserved; CLAUDE.md "Two runtime
  roles" updated to GPTK-only. 112 tests / 25 suites green; clean build (no warnings).
- **✅ M86 — agentic codebase audit (17 verified cleanups).** A 5-reviewer multi-agent audit
  (dedup → adversarial verify, 17 of 21 confirmed) → applied: dead code removed (`Asset.size`,
  `AppPaths.steamBottleWebHelper`, `BackendSettingsViewModel.paths`, `GameSettingsViewModel.appName`);
  duplication collapsed (`GPTKImporter.Result`→`GPTKInstall`, shared `deQuarantine()` +
  `RuntimeInstallRow`, generic `AppManifestDecoder.opt<T>`); `bootstrap()` re-entrancy fixed
  (`isBootstrapping`/`didBootstrap` split); **`BackendPolicy.effective` wired into `play()`** (gptk→
  crossover fallback — was dead code; covered by BackendPolicyTests); four stale M83 GPTK "system32"
  docs corrected to the overlay mechanism. 122 tests / 26 suites green; clean build (no warnings).
- **✅ M85 — inline in-app updater (Sparkle-style).** The updater now applies updates **inline**:
  download the release `.zip` → unpack beside `Silo.app` → atomic `replaceItemAt` → `lsregister` →
  relaunch — no browser hop / manual install, replacing the old check+download-Link. `Updater`.
  `downloadUpdate`/`installUpdate`/`relaunch` (binary exec via `ProcessRunning`);
  `AppEnvironment.installUpdate` + `UpdateState`; `AboutView` "Download & Relaunch" button + progress.
- **✅ CI(wine) — brew-link crash fixed (follow-up to M84 GnuTLS).** The x86_64-Homebrew step
  hard-failed on a transitive `python@3.14` link conflict (`idle3 already exists`). Now tolerates link
  failures (we reference every formula by `brew --prefix`, never the linked name) and asserts the needed
  formulae are installed. Validated in CI: "Build dependencies" + "Fetch CrossOver source" steps pass;
  the build proceeds into compiling Wine.
- **✅ M84 — Wine CI GnuTLS configure fix.**
  `build-wine.yml` now fails fast if x86_64 Homebrew dependencies do not install, installs `pkgconf`,
  and exports the x86_64 Homebrew `pkg-config` / include / library paths plus explicit x86_64 clang
  selection before Wine configure. This should unblock the GitHub runner failure:
  `libgnutls 64-bit development files not found` while keeping `--with-gnutls` required for schannel.
  Local verification: workflow YAML parses; `swift build --disable-sandbox` clean; `Scripts/test.sh
  --disable-sandbox` green (119 tests / 26 suites). The `--disable-sandbox` flag was only needed because
  this managed local session blocks SwiftPM's manifest sandbox.
- **✅ M83 — GPTK D3DMetal OVERLAY baked into Silo (native DX11 games render under GPTK on-device).**
  119 tests / 26 suites green; clean build (no warnings); `dist/Silo.app` reassembled. The load-bearing
  GPTK activation: Apple's d3d modules must be OVERLAID into the wine runtime's OWN `lib/wine` tree, not
  merely put on `WINEDLLPATH` (which loads GPTK's PE dll but pairs it with wine's own `wined3d`→OpenGL
  backend → `D3D11CreateDevice` 0x80004005). This **replaces the M29 WINEDLLPATH/system32-symlink wiring**.
  - **`GraphicsLinker.overlayGPTK(wineBinary:gptkLibDir:)`** copies GPTK's 6 graphics modules' PE `.dll`
    into `<wine>/lib/wine/x86_64-windows`, **recreates** each unix `.so` as a relative symlink in
    `x86_64-unix` (preserved, not dereferenced — keeps D3DMetal.framework's `@rpath` lookup working), and
    copies `lib/external` (libd3dshared.dylib + D3DMetal.framework) into `<wine>/lib/external`. The runtime
    is then self-contained for D3DMetal (GPTK not consulted at launch). Idempotent (byte-compares a witness
    module): no-op when current, re-applies on a runtime re-download or GPTK update — so it survives both.
  - **`makePlan` GPTK env** now points the DYLD fallbacks at the runtime's own `lib/external` and forces
    only the GPTK-translated modules builtin (`WINEDLLOVERRIDES=d3d10,d3d11,d3d12,dxgi=b`; no WINEDLLPATH;
    d3d9/wined3d untouched). Optimally-tuned set confirmed against Apple's GPTK README (documented env is
    just `ROSETTA_ADVERTISE_AVX` + `D3DM_SUPPORT_DXR`; MetalFX/DXR are per-game, off by default) — all
    already in `EnvFlags`. The overlay was the only substantive gap.
  - **Proven on-device:** Bloons TD 6 (native Unity D3D11) creates a real D3DMetal device
    (`Direct3D 11.0 level 10.1`), renders with sound + fullscreen, co-resident Steamworks connected.
  - Cleanup: old GPTK-into-`system32` path deleted; `link()`→`linkDXVK()` (crossover-only); dead
    `gptkExternalDirPath`/`gptkWineDLLDirPath`/`LinkError.backendNotConfigured` removed.
- **✅ M73–M81 — THE GATE IS CLEARED: bottle Steam RENDERS + LOGS IN on the from-source CrossOver wine
  (on-device, 2026-06-28).** 117 tests / 26 suites green; clean build. Three fixes, each found from live
  logs, finally got the Windows Steam client visible + signed in:
  - **winebus/SDL crash** (the recurring `NSWindow … main thread` abort): `winebus.so` dlopens libSDL2
    whose macOS init pops an off-main-thread NSAlert → Wine aborts. `WINEDLLOVERRIDES=winebus=` does NOT
    disable a PnP `.sys` driver; the reliable fix is removing the dylib. → build `--without-sdl` (M80) +
    `RuntimeManager.stripBundledSDL` auto-strips bundled `libSDL2*` (no rebuild needed).
    **⚠️ SUPERSEDED 2026-07-26 (controller support, see "Now"):** the crash was the *generic Homebrew*
    libSDL2, not SDL itself — CrossOver ships SDL 2.30.12 (same winebus source) and does NOT crash. SDL is
    now re-enabled: build `--with-sdl` + bundle a pinned SDL 2.30.12 built from source; `stripBundledSDL`
    removed.
  - **wrapper stranded** (M81): a Steam update switched the CEF dir `cef.win7x64`→`cef.win64`, leaving the
    single-dir wrapper orphaned while Steam ran the unwrapped webhelper → black. `installWebHelperWrapper`
    now wraps ALL `bin/cef/*/steamwebhelper.exe`. (Path was also wrongly `cef.win64`-hardcoded pre-M78.)
  - **presentation** (M79): Steam launches in a Wine virtual desktop (`explorer /desktop=`) so winemac.drv
    presents the CEF surface (rootless = black on CrossOver). CEF forced onto SwiftShader software GL via
    `STEAM_CEF_COMMAND_LINE` + the `--in-process-gpu` wrapper (M76).
  - Login via QR (Steam mobile) succeeded + cached (AllowAutoLogin=1). The Chromium `WSALookupServiceBegin`/
    `10045`/`Transport Error` log spam is NON-fatal background noise, not a login blocker.
  - **✅ CO-RESIDENT LAUNCH + STEAMWORKS VALIDATED:** GeoGuessr Steam Edition (3478870 — previously FAILED
    Steamworks with no logged-in Steam) launched via `launchInBottle` under GPTK and got
    `getAuthTicketForWebApi -> OK` from the co-resident Steam. The whole shared-bottle architecture works.
    Per-game polish left: GeoGuessr is Electron and its ANGLE/WebGL doesn't init under GPTK (map renders
    broken) — fixable per-game via software/SwiftShader GL, separate from the (working) architecture.
- **M68–M72 — REVERT to the Steam-bottle model + a 3-round agentic audit.** 115 tests / 26 suites green;
  clean build (no warnings). SteamCMD + macOS credential-seeding were removed and the app reverted to a
  single shared **Steam bottle**: one Wine prefix hosting a logged-in Windows Steam client; games install
  there and launch **co-resident** under GPTK/D3DMetal so Steamworks/DRM works (IPC is prefix-scoped). Then
  an agentic audit-fix loop (4 read-only audits → verify → apply → re-audit):
  - **M68:** the revert itself (bottle foundation, discovery from the bottle's `appmanifest`, launchInBottle).
  - **M69:** removed the dead isolated-prefix layer (PrefixProvisioner, GameLogStore, SteamBottle.launchGame,
    AppPaths.prefix/prefixesDir, RuntimeManager.installedRuntimes/availableAssets, SteamApp.downloadProgress/
    needsUpdate). Bottle now launches Steam in a Wine **virtual desktop** (`explorer /desktop=`) with
    overlay-disable overrides + msync; `play()` brings Steam up ONCE (tracked PID) with a cold-start grace.
    Wine build: add `CROSSCFLAGS=-fvisibility=default`; drop `/usr/local/lib` from the DYLD fallback (it
    leaked Homebrew's duplicate gtk → the "implemented in both" crash seen launching bottle Steam).
  - **M70:** removed the now-obsolete `.sharedSteamClient` strategy + unused `Receipt`/`revert` (the bottle
    IS the in-prefix Steam); `load()` surfaces real discovery errors instead of swallowing them.
  - **M71:** force msync for every bottle game launch (a per-game esync/none would fork a 2nd wineserver and
    break Steamworks); `steam://` install/uninstall deliver via single-instance forwarding (no 2nd Steam in
    a duplicate desktop); GraphicsLinker scoped to `d3d*`/`dxgi*` so it can't clobber the shared bottle;
    removed the orphaned `WineRuntime` type.
  - **M72:** `stop()` also `wine taskkill /F /IM <game exe>` in the bottle's msync wineserver so a
    child/relauncher game isn't orphaned (Steam untouched — different image names).
- **M58–M60 COMPLETE — spring cleaning.** 150 tests / 30 suites green; clean build (no warnings).
  Three parallel audits (dead code / duplication / post-pivot vestigial) → verified findings → acted.
  - **M58:** Uninstall also removes the game's isolated Wine prefix (full reclaim).
  - **M59 (dedup):** SteamAppInfo.headerArtURL/storePageURL (views stop hand-rolling URLs); one
    GameArtworkPlaceholder; one URL.tailString; shared .uninstallConfirmation modifier; LogTarget.windowID
    + AppEnvironment.logTarget(for:).
  - **M60 (removals):** deleted zero-ref dead symbols + post-pivot vestigial code (masterBottlePath/
    steamRoot/steamWineBinaryPath/isMasterBottleConfigured/steamWine, DiscoveryEngine.steamRoot(inBottle:),
    Silo.steamInstallerURL/steamLaunchArgs, AppPaths.masterBottleDefault, WineRuntime.wineserverBinary,
    PrefixLayout.syswow64/dosDevices, StateFlags.isDownloading, SteamApp URL helpers, requiresUserStub),
    removed CrashLoopGuard + orphaned ProcessRunning.processCount, hid the inert .sharedSteamClient from
    the picker, reworded stale Master-bottle docs. Net −156 lines (5045→4940 LOC) despite adding helpers.
- **M51–M57 COMPLETE — perf + reliability + UX pass.** 153 tests / 31 suites green; clean build (no
  warnings); .app assembles; verified running at **0.0% idle CPU** (was pinned at 100%).
  - **M51 (the energy bug):** sampled the live app → main thread pinned in SwiftUI layout driven by a
    CADisplayLink. Root cause: indeterminate `ProgressView()` spinners INSIDE the ScrollView (loading /
    "Updating" / AsyncImage placeholder) re-laid out the whole grid every frame. Moved spinners out of
    the scroll content; download bar `safeAreaInset`→VStack sibling; `filtered` no longer re-sorts.
    Verified 100%→0%.
  - **M52 (event-driven, no polling):** `ProcessRunning` gains `observeExit` (DispatchSource process) +
    `observeWrites` (file-system) + `firstPID`. Downloads read progress reactively from the SteamCMD log
    and detect completion/interruption from the process's real exit (no 2s poll, no flaky pgrep) — fixes
    the false "Resume"; manifest is authoritative on exit. Game-exit clears state via an exit observer.
  - **M53 (UX):** whole card opens details; detail view shows Disk size / Metacritic / Minimum
    requirements; status messages auto-dismiss (6s); refresh toolbar keeps button chrome while spinning.
    Fixed logged-in account "falling away" — `autodetect` was wiping `steamUsername`; now preserved + the
    account shows in the navigation subtitle.
  - **M54:** Uninstall (menu + details, confirmed) deletes the game's bucket files.
  - **M55:** fast refresh — incremental app-metadata cache (`ownedGames(known:)` only `app_info`s new
    apps; the cache persists the full owned catalog).
  - **M56:** `BackendPolicy` — GPTK default for DirectX 9–12, auto CrossOver fallback when GPTK absent;
    detail view shows the recommended backend + DirectX-derived rationale.
  - **M57:** log viewer is now a kqueue file-watcher (was a 1s poll). No timer/poll loops remain anywhere.
- **M0–M41 COMPLETE — pivot DONE.** 137 tests / 29 suites green; clean build (no warnings); .app assembles.
- **PIVOT COMPLETE (M36–M41):** Wine Steam-client GUI fully removed; replaced by native-macOS SteamCMD.
  - M37–M38: SteamCMDClient (install + force-windows download + capture) + SteamAppInfo metadata +
    ownedWindowsGames enumeration (licenses→packages→app_info, filtered to windows-only games).
  - M39: SyncMode enum, MSync default (Apple-Silicon best practice).
  - M40: GameLibraryViewModel + SteamLoginViewModel wired into AppEnvironment (account in BackendConfig).
  - M41 (UI swap + rip-out): new SteamLoginView + SteamGameTileView; LibraryGridView lists owned
    Windows-only games (Download→SteamCMD, Play→GPTK bucket); OnboardingView step 3 = "Sign in to Steam";
    readiness = wineReady && gptkReady && steamLoggedIn. DELETED: SteamBottleInstaller, SteamCardView,
    GameCardView, LibraryViewModel, SteamLibraryInstaller, OwnedAppsReader (+ their tests). ViewModelTests
    pruned to the surviving VMs. CrashLoopGuard retained (available; no longer wired to Steam GUI).
  - REMAINING (human-gated): real SteamCMD login + a real Windows-only game download → launch in a GPTK
    bucket (needs the user's Steam credentials). All headless-testable logic is done + green.
- **>>> ARCHITECTURE PIVOT (2026-06-27, user decision) <<<** The Wine **Steam-client GUI** does not
  render under our self-built wine on macOS 26 (CEF black window; verified that -no-cef-sandbox fixes the
  crash-loop but neither GPU-on nor GPU-off nor RetinaMode nor virtual-desktop renders it — this is the
  industry-wide problem that got Whisky archived). New model **"Native Steam library → SteamCMD → GPTK
  buckets"**: (1) DROP the Wine Steam bottle entirely (SteamBottleInstaller/openSteam/CEF flags/shared-
  client presence); (2) library = the user's owned games filtered to **Windows-only** (no native mac
  build); (3) download via **native macOS SteamCMD** `@sSteamCmdForcePlatformType windows` (no Wine/CEF);
  (4) launch each in a per-game **GPTK bucket** configured from the game's Steam metadata (DirectX→backend)
  else sensible default. Owned-list + metadata via SteamCMD itself (licenses_print / app_info_print) — no
  Web API key needed.
  - P0 DONE: native macOS SteamCMD **verified on macOS 26** (bootstraps, accepts force-windows, returns
    app_info platforms for appID 70).
  - M36 / P1-foundation DONE: `SteamCMD` pure command builders (download / app_info / licenses) + tests.
  - TODO: P1 `SteamCMDClient` (install steamcmd + run download/login via ProcessRunning); P2 owned
    Windows-only library + metadata; P3 metadata-driven GPTK bucket; P4 rip out old Steam-bottle code + UI rework.
- M35 = bundler no longer bundles glib/gstreamer/ffmpeg media stack (killed the "implemented in both" +
  glib-type dup warnings); 44→21 libs; clean wineboot = 0 freetype + 0 dup. RetinaMode reverted (broke windowing).
- M33 (user UX/bug fixes): (1) Steam card now has a right-click context menu + always-visible ellipsis
  (Open Steam, Reinstall, View Log…, Wine Config…, Reveal Bottle, Settings…). (2) Log viewer opens as a
  STANDALONE WINDOW (WindowGroup id "silo-log" + openWindow), not a modal sheet, so it live-tails while
  you drive the main window; generalized to any file (title+url), added an Autoscroll toggle. (3) (b)
  CrashLoopGuard + ProcessRunning.processCount: auto `wineserver -k` if a `winedbg` storm appears, wired
  behind openSteam. (4) (a) gstreamer dedup: reorder to bundled-LAST was tried but BREAKS FreeType
  (wine only finds its dlopen'd freetype from the bundle), so kept bundled-FIRST; proper dedup = don't
  bundle the glib/gstreamer/ffmpeg media stack (TODO in bundler; only manifests during video playback).
- **OPEN (windowing):** Steam launches but renders as two blank/black rootless windows (steam + CEF
  steamwebhelper). Testing a wine VIRTUAL DESKTOP (HKCU\Software\Wine\Explorer Desktop=Default) to
  composite into one window — enabled on the user's bottle; awaiting visual confirmation it renders.
- M32 (bug: "Open Steam" opens nothing): Steam WAS launching but its CEF UI renderer went
  "unresponsive" and Steam killed+relaunched it every ~90s forever, so the window stayed 0x0/blank.
  Root cause: the CEF sandbox under wine. Fix: `Silo.steamLaunchArgs` now passes `-no-cef-sandbox`
  (+ `-cef-disable-gpu -allosarches`; dropped obsolete `-cef-force-32bit`). EMPIRICALLY VERIFIED on
  the user's machine: 0 "unresponsive" events after relaunch and a real 705x440 Steam login window appeared.
- M31 (bug: can't right-click library cards): GameCardView had only the ellipsis `Menu`, no
  `.contextMenu`. Added a right-click menu (Play/Stop, Isolate, Settings…, View Log…, Reveal Prefix,
  Wine Config…, View on Steam Store, Reset Prefix) via a shared `managementMenu()` builder reused by
  the ellipsis menu, which is now always visible (even while running). Per-game settings pane gained
  **Launch options** (`GameConfig.launchOptionsString` ↔ `customArgs`, Steam-style) and a DXVK HUD
  field (CrossOver backend only). `SteamApp.storePageURL` added. +3 tests.
- M30 (bug: Install Steam hung + crash storm): the silent `SteamSetup.exe /S` auto-launches Steam.exe,
  which crash-loops under wine (Steam CEF) and spawns *hundreds* of `winedbg --auto` processes, so the
  installer NEVER returns → app stuck "Installing…", `masterBottlePath` never set. Fix: `SteamBottleInstaller`
  now SPAWNS the installer detached, polls for `Steam.exe` to appear (≤180s), then `wineserver -k`s the
  bottle so the crash-loop can't accumulate; full client downloads on first real run via "Open Steam"
  (which passes CEF-safe flags). Verified on the user's machine: bottle + Steam.exe present; storm killed.
- M29 (D3DMetal path wiring): GPTK game launches now (a) put GPTK's `lib/external` on
  `DYLD_FALLBACK_LIBRARY_PATH` + `DYLD_FALLBACK_FRAMEWORK_PATH` so `d3d11.so` resolves
  `@rpath/libd3dshared.dylib` and `D3DMetal.framework`; (b) add GPTK's `lib/wine` to `WINEDLLPATH`
  and force d3d/dxgi `=b` (builtin) so wine loads GPTK's d3d instead of the base wine's. New
  `BackendConfig.gptkExternalDirPath` / `gptkWineDLLDirPath` derive these from `gptkLibDirPath`.
  STATICALLY VERIFIED on the real GPTK-4.0_beta_1: D3DMetal.framework loads under x86_64; converter
  libs (libmetalirconverter/libdxccontainer) resolve via the framework's own rpath; wine honors
  DYLD_FALLBACK (proven by the freetype fix). **E2E activation is human-gated** (see BLOCKED).
- M28 (self-contained wine): `Scripts/bundle-wine-dylibs.sh` copies the transitive closure of wine's
  non-system dylib deps (arch-filtered to the wine's arch — x86_64) into `<wine>/lib/silo-bundled`;
  the app launches wine with `DYLD_FALLBACK_LIBRARY_PATH=<…>/lib/silo-bundled` (URL.siloDyldFallback)
  so freetype/gstreamer/etc. resolve without Homebrew. Wired into build-wine (CI + local) + install-
  local-wine. **VERIFIED**: wineboot with the app's exact env → 0 FreeType warnings, prefix boots.
- M27 (bug: "Install Steam does nothing"): first-run `wineboot` was hanging on blocking wine-mono/
  wine-gecko install dialogs. Now `wineboot` (SteamBottleInstaller + PrefixProvisioner) sets
  `WINEDLLOVERRIDES=mscoree,mshtml=` (`Silo.winePrefixInitOverrides`) so it completes headlessly.
  Verified: the user's wine-cx-26.2.0 boots a home-dir prefix cleanly with the override.
- **KNOWN (build follow-up):** the locally-built wine logs "cannot find the FreeType font library" —
  the self-built wine depends on Homebrew dylibs (freetype/gstreamer/…) not bundled/relocated, so it's
  not fully self-contained. Prefix creation still works; fonts won't render until deps are bundled.
- CI FIX: `Scripts/test.sh` crashed on the runner (bash 3.2 + `set -u` + empty `FLAGS` array →
  "unbound variable"); now guards the empty-array expansion. (This was failing every CI run.)
- M26 = game artwork: `SteamApp.headerArtURL` (Steam CDN header.jpg); GameCardView shows the cover
  via AsyncImage with a gradient placeholder fallback.
- M25 (Wine Manager fixes from user report): `locateWineBinary` now excludes directories, so GPTK
  installs (`lib/wine` dir) no longer masquerade as Wine in the Wine tab; Wine tab simplified to a
  single "Install latest Wine" (dropped the broken multi-version refresh — CI publishes the canonical
  latest); removed a stray `Runtimes/GPTK` left by the M15 verification import.
- M24 = downloaded-Wine SHA-256 verification (build-wine publishes `.sha256`; RuntimeManager verifies).
- M23 = audit robustness + UX: downloaded Wine is
  de-quarantined + ad-hoc re-signed (Gatekeeper), extraction cleans up on failure; GPTK de-quarantined
  (no re-sign — keeps Apple's signature); live log tail; library recently-played sort + installed/updates
  filter; prefix management (reveal / Wine config / reset); CI concurrency + ccache + timeouts + read perms.
  **Perf levers (msync default, DXMT, rosettax87, DXVK install) still deferred — say "do perf" to start.**

- M22 = launch feedback + UX wins: Running/exited
  state + Stop button (`ProcessRunning.isRunning`, `LaunchOrchestrator.stop` via `wineserver -k`,
  `LibraryViewModel` PID monitor); `lastPlayed` stamped; `Updater` wired (bootstrap check → About
  "Update available"); exe **picker** in GameSettingsSheet (`ExecutableResolver.allExecutables`);
  library auto-refresh on app re-activation (scenePhase).

## Fork port ledger — Dino0005/Silo (2026-11-28)

Every change in the fork (508 commits on top of upstream 0.4.1, read via `gh` and a fetched
`refs/remotes/fork/main`) was put through the gate: real improvement? fits the architecture + hard
constraints? quality/efficient? builds for macOS 27 under CLT? The fork relicensed LGPL-2.1-or-later →
GPL-3.0-or-later at `2eccf7e` (2026-11-24). The first pass stopped there; the user then cleared the
post-relicense commits too, and their re-gate (below) adds no adoptions. Fork shas are the fork's; the
upstream commit is in brackets.

### Adopted / adapted (`706d66b`…`c727bb6`, then the review fixes `9b67ff5`…`0f3c3dc`)

An independent review of the whole diff before the 0.6.0 release found six defects, all addressed. Play
failed closed on the inferred sign-in signal, so it now fails open (the a727ef2 lesson). The `d3d12`
disable was reverted. The web-helper repair left a stale pid behind. Log rotation stranded an open log
window. Wine Config… lost its disabled state. The readiness probe did I/O on the main actor.
| Fork change | Verdict | Why / how |
|---|---|---|
| 6f2c22c platform-version + vtool guard (+49cc23f ToolbarItems) | adopted [706d66b, cfc99e4] | Binary recorded `sdk 15.0` → macOS 27 drew the pre-Liquid-Glass look. Verified: `sdk 27.2` now. |
| Steam logo `steam.pdf` (c7d2ff5, aa74bc1, b3613d8) | adapted [cfc99e4] | User-requested. Non-trapping lookup fixed for Swift 6.4's `Contents/Resources` bundle layout; build fails if missing. ⚠️ It is Valve's official logo (trademark), used to label "Open Steam". |
| 3204c78 + 020aace Steam button spinner + status lines | adapted [cfc99e4] | Silent click on a slow start; dropped the MF-session half. |
| cb38174 + b7ac343/94dccd0 wineserver lock probe, 0700 fixture | adopted [47acf92] | Crashed server's socket made a bottle live forever. Fixture tracks holders. Relic sweep (106c6f9) not taken. |
| c7d2ff5 (discovery) + 4b56238 external libraries + appinfo from Steam root | adapted [310c0ee] | `E:\SteamLibrary` via `dosdevices`; appinfo.vdf only exists in the Steam install. |
| b9d6400, bcc304e, 4f81bd2, 1da1384 PEIcon | adopted [b034bff] | Icons never extracted (extra tree level). Verified on real PEs (distlib `*.exe` → 48×48). |
| 2221a9c (+d12b082) fallback monitor off-main, coalesced | adopted [109db04] | 98% CPU main-actor flood on chatty logs. |
| a5a4140 (rest) GPTK default + staging-dir filter | adopted [667566a] | Deleted GPTK stayed "ready"; `.gptk-import-*` listed as an install. |
| 7c0a2da-style test hardening | adapted [4530052] | DX8 control case polled instead of a fixed 200 ms beat (flaked under load). |
| ca2cf2a keep last 5 launch logs | adapted [8ebf8c5, 3a94abf] | Backend report skips rotated logs; rotation copies the current log, so an open log window keeps following. |
| 9314f46 + daaadd6 strip inherited DYLD_LIBRARY_PATH / CA debug vars | adapted [0981027] | Inherited-only denylist, so `EnvFlags.extra` still wins. |
| 2f00796, 05864d2, ae339af, b1869d8 Steam readiness | adapted [24582a0, 9b67ff5, 0f3c3dc] | Rename-blind kqueue, elapsed-time failsafe, stale pid. Adapted: Play waits for sign-in only while Steam is visibly busy and **fails open** (the a727ef2 lesson: never gate Play on an inferred signal); Open Steam waits for the process only; 300 s ceiling, 35 s idle window. ⚠️ `ActiveUser` semantics need on-device proof (offline mode). |
| a33bd3d warm-up force-quit fallback | adopted [3d1d33c] | Re-exec'd client survived a timed-out warm-up. |
| ff2821d (patch only) DXMT 0001 Xcode 27 atomic_fetch_add + apply loop | adopted [fecab93] | Next DXMT CI build on xcode-27 would fail. Applies to v0.72 (checked); compile is CI-only. |
| 3aab656 release.yml dispatches pages.yml | adopted [c2e2db1] | Download counter showed the previous version. |
| 658d883 + 7ea4c2f DXMT clone gets D3DMetal's d3d12 | **deferred** (92694e4, reverted in d25b362) | Disabling `d3d12,d3d12core` for DXMT/DXVK was tried; review found it stops a game that HARD-imports d3d12 next to d3d11 from loading at all. Needs a per-game rule or wine's d3d12 restored into the variant, plus an on-device check. |
| b563281 Game Controllers (joy.cpl) | adapted [a9e4432, efa6813] | Manual bottles had no way to reach it; MF variant dropped. |
| cba3f53 update badge | adapted [329fa12] | Badge only; the subtitle already shows the version. |
| 363afc7 + 2e7d1a7 Steam header art on disk + header_image fallback | adapted [4569e5e] | Offline blank tiles; 404 `header.jpg`. Header only, no portrait covers. |
| 5c450f1 (Classic no-crop only) | adapted [8370c68] | 92 pt band cropped titles; box keeps 460:215. |
| caa9f6c LibraryEntry merged order + kind filter | adopted [c727bb6] | One alphabetical grid, All/Steam/Non-Steam. |

### Deferred — real, but needs CI + a new runtime + on-device proof (good follow-up)
- **Runtime build without x86_64 Homebrew** (113c6c3, 0119530, 5ecc396, a65f456, 4629447, ff2821d's LLVM
  15 / venv meson, 2b63dfc, 49f1fd1): upstream's `bootstrap-x86-brew.sh` path fails on current runners
  (Homebrew now refuses Intel installs); the fork's pipeline is green there. Must keep the xcode-27 runner.
- **GStreamer 1.24.4 built into the runtime** (ed5fd60, d78b554, 6d4af0e, 6715576, 518145a): no game video
  on a clean Mac today (bundler excludes the media stack). Open legal question: FFmpeg with all decoders.
- **Wine patches** — adopt candidates 0002 (cfgmgr32 exit crash), 0004 (Highball msync leak), 0006
  (winegstreamer user-data), 0012 (wait on current process), 0016 (app icon once per process); adapt 0005,
  0007/0017/0018 (audio), 0009 (NV12), 0015 (IPv6 sockets; clean-room claim to review). Keep in
  `Scripts/wine-patches/` (`Scripts/patches/` already holds a DXVK patch).
- `sign-wine-tree.sh` (00aa7c0), `CX_APPLEGPTK_LIBD3DSHARED_PATH` for GPTK launches (f6e316f — verify the
  string in our ntdll first), nvapi64 Wine placeholder for Streamline DLSS (064c5e6/b418144), DXMT 0004/0006
  (Mavrik frame latency), DLSS under DXMT (4f0bf91), in-session Steam self-update re-wrap
  (96bb55d/881dbe5/9549ed8), `STEAM_CEF_COMMAND_LINE` removal (b8801c7 — contradicts our 2026-06-28 note).
- UI/product choices: Liquid Glass `AppIcon.icon` (a51b2c7, needs actool/full Xcode), keep-display-awake
  (4249211 idea), "Stop bottle processes" menu (caef57c — vs the Phase 4 no-lifecycle contract), SteamThrobber
  (711b5b6), custom manual covers (9f0a81d+df9acf7), shortcut exe icon + squircle (3eb22bc, bd2d14c,
  f5577a9), shortcut location (af88286), dimmed unreachable manual games (fac7b5e), backend tag on Steam
  tiles (72c4040), release-notes sheet (ee357d2), DXMT/D3D12 mismatch note, settings row descriptions
  (7aebbc4, b241dc0, b0270a4), Liquid Glass status bar (37590d3), Italian localization.

### Rejected
- **Post-relicense commits (re-gated on merit once the user lifted the licence filter):**
  - The relicense itself (2eccf7e): not applicable upstream.
  - Pipeline cache (9f28e9b, 3078118, 3362e16, 7b751d9, f711f25, 74639f7): third-party MacGameFix code
    (Mathias Kowoll, GPL-3.0), experimental and off by default, and it is written only for launches from
    the rejected Steam-for-Mac path.
  - Shader-cache UI (7470b2d, 630715c, 4b1c210, cfb02af): keyed on the fork's per-game host and game-app
    bundle ids, which give each game its own Metal cache; upstream runs every game as one plain `wine`
    process. Only D3DMetal's per-exe cache (`<DARWIN_USER_CACHE_DIR>/d3dm/<exe>/`, multi-GB, never removed
    on uninstall) would carry over. **Deferred:** a rewrite for that cache alone, once on-device checks show
    where D3DMetal writes under Silo's wine.
  - Apple-Games-style icon view (9605492, e78b6c8): needs the rejected host apps.
  - DualSense Wine patches 0019–0036 and their options (d5ad7a1, 9c522d9, ad38940, 92d543f, ce54176,
    883a820, dac6911, da4ec19): MacGameFix code, on top of the rejected Steam-for-Mac controller stack
    (`SteamInputControllers`), with Wine patches that would join the deferred runtime pipeline.
  - 2b00ef2/eba5ed5: reverted in the fork itself.
  - TEKKEN glyphs (14205fc, f62d084): single-game and Steam-Input-specific.
- **Constraint #8:** CrossOverWineImporter / import-from-CrossOver (3088431, install-local-crossover-wine.sh),
  GStreamerAddOn for imports (55f743e), CX `lib64/apple_gptk` overlay (866e4d3), webhelper restore for an
  imported Wine (b7297f5), `fix-cx-lib64-env.py`, `CX_ROOT`.
- **Alt-loader host / Dock-tile ownership** (GameHostBundle, AltLoader*, game-loader, 24c441a, LaunchLeftovers
  6501fa3/502e16c/943db4b/1633661/de22870, HostSystemServices 1ec1a6d, cb82940, 12ddde0, GameLauncherExe,
  UnrealLauncher, 3075a04): the complexity this contract removed on 2026-07-13; also watches game exit and
  kills by name (Phase 4).
- **NativeSteam / Steam-for-Mac integration** (~4.4k lines: appinfo.vdf patching, CEF debug-port injection,
  compat tool, second bottle, steam-hook, lsteamclient + Wine 0003/0008): breaks the one-shared-bottle
  topology, modifies a third-party client, fragile across Steam updates.
- **Media Foundation bottle + shared saves** (MediaFoundation*, SharedSave*, BottleCloner, 9f1fc8e): a second
  Steam bottle plus user-imported Microsoft DLLs (legal/product ambiguity).
- **Per-game hacks with committed prebuilt DLL blobs:** depth fix (c967553, c7dc437, 070f86c), Spider-Man 2
  T-pose + CShaderFix + DXC (035f50a, 12c198e), Uncharted quit fix (44d6ccc), DXMT 0002/0003/0005 (God of
  War), Metal 4 overlay dylib (89e2a45).
- **SteamOverlayDXGIPatch** (d79d840): byte-patches Apple's GPTK `dxgi.dll` (GPTK licence question; exact to
  one build).
- Wine 0010/0011/0013/0014 (no measured benefit); relic sweep 106c6f9/5fb1e13 (inert after the lock probe);
  bundle-id change / LegacyIdentifiers; `SILO_GITHUB_REPO` → fork (946f1b4, 62133c4); website `docs/`;
  Italian-only `isItalianLocale` branches; Icons/Portrait tile styles; ManualGameDetailView + steamAppID
  link (676b5cc, 66b1d26); hidden `userIcon` file (1588979); debug knob b889402; 2ffd770 (alt-loader only);
  cf1c35a (not reproducible: `appdetails` is keyed by the requested id today); a06381b/fc5d921 (fork
  reverted them); Developer ID option in sign.sh (optional, low value).

### Already upstream
4f42231, ae36d51 (NVIDIA shims), ae31852 (Metal 3/4), 97d4090 (d3dcompiler_47), 270258a (pagination),
fe0fc52, 4b7e4a8, 3b23580, b011ae6 (tolerant decode), 12626b5 (≈ #10 fix), d7590a2/0e2752a (Rosetta;
upstream's file-marker probe is better), 772cb10/fa968b8 (readable errors), LaunchArgumentMerge, 7449c3c /
a753dcf (Xcode 27.2), isolated-bottle msync, Steamworks redistributables filter (upstream's explicit list is
better), 83b22e6 (upstream fixes), the AMD→NVIDIA vendor fix (`activateNVNGX`).

### Not verified here
No Silo runtime or bottle on this box. Readiness `ActiveUser`, the d3d12 disable, the Steam-button and
library-filter UI, the uncropped tile art and the Steam logo rendering all need an on-device / visual pass.
**Environment change mid-session:** `/Applications/Xcode.app` appeared at 10:47 and `xcode-select` now
points at it with its licence not accepted, so plain `git`/`swift`/`python3` refuse to run. This work ran
with `DEVELOPER_DIR=/Library/Developer/CommandLineTools`. Under that override every build (an untouched
`caf0990` too) adds one `ld` warning, "unable to find Objective-C runtime support library 'arclite'". It is
environmental, like the three search-path ones.

## Review backlog (remaining)
- PERF (deferred per user — say "do perf"): msync default-on (esync/msync mutually-exclusive enum);
  DXMT backend; rosettax87 fast x86; DXVK install path (the `.crossover` backend is unreachable on a clean install).
- HUMAN-GATED: notarization in release.yml (needs your Apple Developer ID + secrets).
- D3DMETAL PATH: DONE (M29). Runtime env wired + statically verified. Real activation needs a game launch (BLOCKED).
- NICE-TO-HAVE: pin GitHub Actions by commit SHA (clears Node-20 deprecation notice).
- All other audit findings (correctness, robustness, UX) are DONE (M21–M24). Wine sourcing architecture settled (see
  WINE-BUILD.md): self-hosted CrossOver-based Wine built in our own CI (`build-wine.yml`,
  workflow_dispatch) → published to our Releases → app pulls from `Silo.wineRepo` (= mikaelhug/Silo);
  no third-party prebuilt dependency. D3DMetal still imported from Apple's `.dmg`. Steam launches with
  CEF crash-workaround flags. **Perf work (DXMT/rosettax87/msync) deferred per user.**

## Wine strategy decision (2026-06-26) — see WINE-BUILD.md
- CrossOver's Wine is LGPL open source (what Apple's GPTK formula compiles). We build it ourselves in
  CI and host it, rather than depend on Gcenx/Sikarugir prebuilts (which can go stale). Don't build
  upstream Wine from scratch — perf comes from translation layers (D3DMetal/DXMT/DXVK) + x86 translator.
- **CI-gated:** `build-wine.yml` is a best-effort recipe NOT yet validated end-to-end; until the first
  `wine-*` release exists, the Wine tab is empty — use CrossOver (auto-detected) or override the path.
- **Pivot (user, 2026-06-26):** GPTK acquisition is "Browse to Apple `.dmg`" → Silo mounts + extracts
  `redist/lib`. VERIFIED against the real `Game_Porting_Toolkit_4.0_beta_1.dmg` (gitignored) via
  `silo --import-gptk <dmg>`: extracts D3DMetal.framework + 6 DLLs to Runtimes/GPTK (68M), clean detach.

## Research findings (2026-06-26, grounds M13–M16)
- `apple/game-porting-toolkit` is a **resources repo, no binary releases**; official GPTK = a DMG
  behind Apple-ID login (not automatable). **`Gcenx/game-porting-toolkit/releases`** has prebuilt
  GPTK binaries (no login) → use as the 1-click default; link Apple's repo for the manual route.
- Steam Windows installer: `https://cdn.cloudflare.steamstatic.com/client/installer/SteamSetup.exe`
  (akamai mirror: `https://steamcdn-a.akamaihd.net/client/installer/SteamSetup.exe`), silent flag `/S`.
- No single "install whole library" command. Mechanism = `steam://install/<appid>` per owned app via
  the running Steam client; owned appids parsed from `userdata/*/config/localconfig.vdf`.
- "wine-mirror/wine" is source-only (no mac binaries) → it means "use a vanilla Wine runtime" as the
  Steam-bottle fallback when GPTK can't run the Steam client.

## Build/test snapshot
- `swift build`: ✅ clean (no warnings)
- `swift test`:  ✅ 88 tests / 19 suites passing (run via `Scripts/test.sh`)
- `Scripts/build-app.sh`: ✅ produces ad-hoc-signed `dist/Silo.app` (com.mikael.silo, min OS 26.0); bundled binary smoke-runs
- CI/Release: ✅ `.github/workflows/{ci,release}.yml` valid YAML
- Last green commit: M12 CI + release + README

## Task board

### DOING
- _(none)_

### TODO (in order; each ends in a green commit)
- _(none — all milestones complete)_

### DONE
- M0 — Scaffold SPM project + harness docs (Package.swift, silo/SiloKit/SiloKitTests, CLAUDE.md, STATUS.md, README, .gitignore, Scripts/test.sh).
- M1 — KeyValues tokenizer + parser + KVNode (`Discovery/{ACFTokenizer,KeyValuesParser,KVNode}.swift`; 14 parser/tokenizer tests).
- M2 — Models (`SteamApp`, `StateFlags`, `LibraryFolder`) + decoders (`AppManifestDecoder`, `LibraryFoldersDecoder`) + fixtures + `FixtureLoader`; 10 decoder tests.
- M3 — `DiscoveryEngine` (actor): scans primary + extra libraries, skips bad manifests; `TempDir` helper; 5 tests.
- M4 — Config models (`GraphicsBackend`, `SteamPresenceStrategy`, `EnvFlags`, `WineRuntime`, `BackendConfig`, `GameConfig`) + `AppPaths` + `AppState` + `ConfigStore` actor (JSON); 8 tests.
- M5 — `ProcessRunning` protocol + `ProcessResult` + `SystemProcessRunner` (temp-file redirect, env merge, detached spawn) + `FakeProcessRunner` (lock-guarded); 8 tests incl real subprocesses.
- M6 — `PrefixLayout`, `PrefixProvisioner` actor (idempotent wineboot --init), `GraphicsLinker` (symlink/copy GPTK or DXVK into system32); 9 tests. Note: Sendable structs use computed `FileManager.default` (can't store non-Sendable); actors may store it.
- M7 — `LaunchPlan`, pure `LaunchOrchestrator.makePlan` (static; isolated WINEPREFIX, backend env, DXVK overrides), `launch` pipeline (provision→link→log→spawn), `ExecutableResolver`, `GameLogStore`; GameConfig gained `executableRelativePath`; 12 tests.
- M8 — `BackendResolver` (Whisky/Kegworks/CrossOver detection, .none on clean machine) + `SteamPresenceInstaller` (none/appIDFile/sharedClient/emulatorStub with backup+revert), wired into launch pipeline; 10 tests.
- M9 — `GitHubRelease` model, `Updater` (GH Releases version check, numeric compare), `RuntimeManager` actor (list/fetch/download+tar-extract/remove); `FakeURLProtocol` test support; 9 tests. Note: Swift Testing runs in parallel — network tests use unique stub URLs (no shared-state reset).
- M10 — `AppEnvironment` composition root + `SiloApp` (SwiftUI App); view models (`LibraryViewModel`, `BackendSettingsViewModel`, `GameSettingsViewModel`, `RuntimeViewModel`); views (Root/Sidebar/LibraryGrid/GameCard/Badge/BackendSettings/RuntimeManager/GameSettingsSheet/LogViewer/About/PathPickerRow); `silo --smoke` headless path; 7 VM tests.
- M11 — `Resources/{Info.plist.template,silo.entitlements (no sandbox)}` + `Scripts/{build-app,sign,run,dev,clean}.sh`; assembles + ad-hoc signs `dist/Silo.app`, strips quarantine. Verified bundle valid + bundled binary smoke-runs.
- M12 — `.github/workflows/{ci,release}.yml` (build+test+bundle on push/PR; tag → ad-hoc-signed Silo.zip release) + README (build, first-run setup, sandbox, legal).
- M13 — App icon: CoreGraphics generator (`Scripts/make-icon.swift`) + `make-icon.sh` (sips/iconutil) -> `Resources/AppIcon.icns`; wired via `CFBundleIconFile`; bundled by build-app.sh.
- M14 — `SteamBottleInstaller` (boot bottle → download SteamSetup.exe → silent `/S` install) + `BackendConfig.steamWine` (vanilla fallback) + AppPaths.masterBottleDefault; "Create Master Steam Bottle (1-click)" button + VM; 4 tests.
- M15 — `GPTKImporter` (browse Apple .dmg → `hdiutil attach` outer+nested via plist → copy `redist/lib` → Runtimes/GPTK, set `gptkLibDirPath`); RuntimeVM.importGPTK + "Import GPTK from .dmg…" UI + Apple link; `silo --import-gptk` CLI; **verified on real GPTK 4.0 DMG**; 4 tests. Decision log: GPTK has no wine binary (overlay only); base wine still from CrossOver/download.
- M16 — `OwnedAppsReader` (parse userdata/*/config/localconfig.vdf owned appids) + `SteamLibraryInstaller` (queue `steam://install/<appid>` per owned app via wine); LibraryVM.installEntireLibrary + "Install entire library" toolbar button; localconfig.vdf fixture; 6 tests.
- M17 — GPTK Manager: versioned installs (`Runtimes/GPTK-<version>` from DMG name) via `GPTKImporter.runtimeName/installed/remove`; `GPTKInstall` model; `BackendConfig.gptkRuntimeName`; `GPTKManagerViewModel` (import/remove/set-default, auto-default on first import) + `GPTKManagerView` + sidebar "GPTK Manager". Moved GPTK import out of Wine Runtimes view. 5 new tests.
- M18 — Wine Manager (`WineManagerView` segmented GPTK|Wine tabs): GPTK tab = `GPTKManagerView`; Wine tab = `WineDownloadView` driven by rewritten `RuntimeViewModel` (latest 3 Gcenx releases, 1-click install, set-default, remove). `WineInstall` model; `RuntimeManager.availableReleases/preferredAsset/installWine/installedWines/locateWineBinary`; `BackendConfig.wineRuntimeName`; `Silo.wineRepo` (Gcenx, .tar.xz ~250MB). Backend view → "Setup" with Advanced disclosure for manual paths; deleted RuntimeManagerView; sidebar Library/Setup/Wine Manager/About. 3 new tests (109 total).
- M23 — Audit robustness+UX: RuntimeManager `harden` (xattr de-quarantine + ad-hoc codesign) + extraction cleanup; GPTKImporter de-quarantine; LogViewer live tail+autoscroll; LibraryViewModel SortOrder/Filter + lastPlayed map; PrefixProvisioner.remove + LaunchOrchestrator.runWineTool (winecfg) + GameCard prefix menu; CI concurrency/ccache/timeouts/read-perms; 3 tests (117 total).
- M22 — Launch feedback + UX: `ProcessRunning.isRunning(pid:)` (kill(pid,0)); `LaunchOrchestrator.stop` (wineserver -k); `LibraryViewModel` runningPIDs + monitor + Stop + `lastPlayed`; Updater wired into AppEnvironment/About; exe picker (`ExecutableResolver.allExecutables`); scenePhase auto-refresh; 3 new tests (116 total).
- M21 — Post-review correctness hardening (see git log).
- M20 — Wine sourcing architecture: `Silo.wineRepo` → self-hosted `mikaelhug/Silo` (removed stale Gcenx `defaultRuntimeRepo`/`gptkRepo`); `WINE-BUILD.md` decision doc; `.github/workflows/build-wine.yml` (CI builds CrossOver-base Wine from open source → our Releases; workflow_dispatch, needs CI iteration). Steam launches with `Silo.steamLaunchArgs` CEF flags (`openSteam`). 1 new test (112 total). Perf (DXMT/rosettax87/msync) deferred.
- M19 — Library-as-home: removed Setup sidebar pane. `OnboardingView` (3 StepRows: Install Wine/Import GPTK/Install Steam) shown when `AppEnvironment.setupComplete` is false; `SteamCardView` (Open Steam via `AppEnvironment.openSteam`) pinned first in the grid when complete. `RuntimeViewModel.installLatest`; setup-readiness computed on AppEnvironment; Advanced settings via Library toolbar gear → `AdvancedSettingsSheet`(BackendSettingsView). Sidebar Library/Wine Manager/About. 2 new tests (111 total).

## Decision log
- 2026-06-26 — Use Swift Testing (`import Testing`) not XCTest: bundled in toolchain, keeps zero deps. XCTest is NOT available under Command Line Tools (no Xcode), Testing is.
- 2026-06-26 — Testing under CLT needs framework search paths: `Testing.framework` lives in `$(xcode-select -p)/Library/Developer/Frameworks` and `lib_TestingInterop.dylib` in `.../Library/Developer/usr/lib`. `Scripts/test.sh` adds both via `-F` + `-rpath`. Plain `swift test` fails with "no such module 'Testing'".
- 2026-06-26 — Package `platforms: .macOS(.v15)`; real min OS enforced via Info.plist `LSMinimumSystemVersion=26.0`.
- 2026-06-26 — Custom `URLSession` GitHub-Releases updater instead of Sparkle to keep `Package.swift` dependency-free.

## Known follow-ups (non-blocking)
- DiscoveryEngine skips Windows-style (`C:\...`) library paths in `libraryfolders.vdf`; only host-absolute (`/...`) extra libraries are scanned. In the single-downloader model games land in the primary C: library (always scanned), so this is sufficient for v1. Add Wine `dosdevices` drive-letter translation if cross-drive libraries are needed.
- Co-resident logged-in Steam: the real "Steam client in the game's prefix" answer is now the **shared Steam bottle** (`SteamBottle` + `SteamClientSession` run one logged-in Windows Steam client that all co-resident Steam games reach). The old per-game presence strategies `.sharedSteamClient` and `.emulatorStub` are **removed** — `SteamPresenceStrategy` has only `.none` + `.steamAppIDFile` (unknown/legacy raw values decode to `.none`). Constraint #7 still bars bundling any emulator.

## BLOCKED
- **HW-accelerated Steam *UI* (M92, on-device test):** flip Advanced → Steam bottle → "Hardware-accelerated
  UI (experimental)" → Launch Steam. If the CEF window renders (not black) and the GPU log shows ANGLE/D3D11
  (not SwiftShader), GPTK now drives the Steam UI on Metal — report back and it can become the default. If it
  black-screens / `eglInitialize D3D11 failed`, the ANGLE-D3D11-under-GPTK limit still holds and software GL
  stays the path (the 2D UI is fine on software; games are HW regardless). Only the user can run this gate.
- _(none for the build — the items below need a real Wine runtime + on-device launch, not code changes)_
- **Bottle Steam CEF render + login (M76, verified recipe applied — needs on-device confirm):** deep-research
  (→ MelonForAll/vineport, confirmed working macOS 2026) found the root cause of BOTH the black window AND
  the `Transport Error 2` login failure: the steamwebhelper wrapper injected `--single-process`, which also
  breaks Chromium's network service under Wine. Fixed to `--in-process-gpu` + SwiftShader software GL
  (`STEAM_CEF_COMMAND_LINE`/`STEAM_DISABLE_GPU_PROCESS`/`GALLIUM_DRIVER=llvmpipe`) + rootless launch +
  Vineport's steam.exe flags. **To verify:** rebuild wine (`Scripts/build-wine.sh <ver>` — corrected
  wrapper) + rebuild the app, Advanced → Reset Steam login → Launch Steam → confirm the UI paints + login
  completes. If still failing, the research's fallback is kaon's model (native macOS Steam primary).
- **`explorer /desktop=` program-path form:** `launchSteam` passes the macOS **unix** path of `steam.exe`
  as the program arg to `wine explorer /desktop=Silo,<geom>`. If wine's explorer needs a Windows path
  (`C:\Program Files (x86)\Steam\steam.exe`) instead, Steam won't launch — verify on-device and switch if so.
- **~~stop() under real Wine~~ + ~~cold-start 10s grace~~ — REMOVED as stale (reconciled 2026-07-12).**
  Neither exists in the code: Phase 4 dropped the per-game `stop()`/`taskkill` teardown (Silo launches
  detached and never stops a game), and the flat-10s `play()` grace was replaced by the event-driven
  readiness gate (`SteamClientSession.ensureRunning` → kqueue on `user.reg`, 20s failsafe; `isRunning` now
  also cross-checks the wineserver socket so a stale reg pid can't read as "up"). Delisted, not a gate.
- **GPTK E2E activation — RESOLVED (M83).** Confirmed from a real D3D game (Bloons TD 6): `WINEDLLPATH`
  alone does NOT activate GPTK (wine keeps its own wined3d backend → device-creation failure); the overlay
  copy into wine's own `lib/wine` (Whisky's method) is required and now automated by
  `GraphicsLinker.overlayGPTK`. D3DMetal device creation + render verified on-device.
- **~~Confirm the default Wine/GPTK runtime repo~~ — RESOLVED (reconciled 2026-07-12).** No
  `Silo.defaultRuntimeRepo`/`Kegworks` symbol exists; the runtime repo is `Silo.wineRepo` =
  `Versions.githubRepo` = `mikaelhug/Silo` (Silo ships its own from-CrossOver-source Wine). Delisted.
- **Remaining items below are genuine on-device HARDWARE gates** (not code drift) — they need a real Wine
  runtime + a Mac to run, and are a human on-device pass, not a code change.

## Handoff checklist (for human, post-loop E2E)
- [ ] Build the patched wine: `Scripts/build-wine.sh 26.2.0` (adds `-fvisibility=default` + the
      steamwebhelper wrapper). Download/point Silo at a GPTK runtime.
- [ ] Onboarding: import GPTK `.dmg`, then **Set up** (chains Wine → DXMT → Steam → wineboot → components →
      warm-up) → **Launch Steam**. Confirm the CEF login window actually PAINTS (the gate above); sign in
      once (Steam caches it).
- [ ] Confirm the library lists games installed in the bottle; **Install** routes a `steam://` URL to the
      running Steam.
- [ ] **Play** → game launches co-resident in the bottle under its chosen backend (GPTK by default, DXMT
      per game); Steamworks/online works. (There is NO Stop — Silo launches detached and leaves games
      running, like CrossOver; quitting Silo doesn't kill them.)
- [ ] (Distribution) provide Apple Developer ID + notarization secrets for signed releases.
