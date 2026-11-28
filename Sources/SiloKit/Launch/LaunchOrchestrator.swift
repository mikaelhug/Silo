import Foundation

/// Builds launch plans and runs the launch pipeline for a game in the Steam bottle.
///
/// `makePlan` is a **pure** function (exhaustively tested); `launchInBottle` is the thin async wrapper
/// that injects graphics libraries into the (already-provisioned) bottle prefix and spawns the game.
public struct LaunchOrchestrator: Sendable {
    private let runner: ProcessRunning
    private let linker: GraphicsLinker
    private let presenceInstaller: SteamPresenceInstaller
    /// The bottle's Windows Steam install. Steam's launch configuration (`appcache/appinfo.vdf`) lives there
    /// and ONLY there — not in a secondary library folder — so it's asked before `app.libraryPath`.
    private let steamClientRoot: URL?

    public init(
        runner: ProcessRunning,
        linker: GraphicsLinker,
        presenceInstaller: SteamPresenceInstaller = SteamPresenceInstaller(),
        steamClientRoot: URL? = nil
    ) {
        self.runner = runner
        self.linker = linker
        self.presenceInstaller = presenceInstaller
        self.steamClientRoot = steamClientRoot
    }

    /// Steam's own launch entry for `app`: the Steam install first, then the game's library (which IS the
    /// install for a primary-library game). With the library alone, a game in a second library (an external
    /// drive) never found `appinfo.vdf`: it lost Steam's launch arguments and fell back to the biggest-exe
    /// heuristic.
    func steamLaunchEntry(for app: SteamApp) -> SteamAppInfo.LaunchEntry? {
        var roots: [URL] = []
        for root in [steamClientRoot, app.libraryPath].compactMap({ $0 })
        where !roots.contains(where: { $0.standardizedFileURL == root.standardizedFileURL }) {
            roots.append(root)
        }
        for root in roots {
            if let entry = SteamAppInfo.windowsLaunch(steamRoot: root, appID: app.appID) { return entry }
        }
        return nil
    }

    public enum LaunchError: Error, Sendable, Equatable {
        case wineNotConfigured
        case executableNotFound(URL)
        /// A 32-bit (i386) game was launched under GPTK, which is 64-bit-only (Apple ships no 32-bit
        /// D3DMetal) — it could only fall back to wined3d and fail. The caller steers the user to DXMT.
        case unsupported32BitOnGPTK(URL)
    }

    /// GPTK / D3DMetal is 64-bit-only, so a 32-bit game under it can only fall back to wined3d and fail.
    /// Refuse it up front (the caller surfaces an honest "use DXMT" message) rather than launching into a
    /// guaranteed graphics-init failure. Fails **open**: only a CONFIRMED i386 PE is refused — an
    /// unreadable/unknown executable is allowed through. DXMT (32-bit-capable) is never refused here.
    private func check32BitSupported(_ exe: URL, graphics: GraphicsBackend) throws {
        if graphics == .gptk, WindowsExecutable.is32Bit(exe) {
            throw LaunchError.unsupported32BitOnGPTK(exe)
        }
    }

    // MARK: - Pure plan builder

    /// Build the launch plan for ANY executable in the bottle (a Steam game's resolved exe or a manual
    /// game's `.exe`) — it's keyed off `gameExe` + `config`, not the app identity, so it serves both.
    /// - Parameter wine: the resolved launch binary — the per-backend variant runtime `BottleResolver`
    ///   hands back (the DXMT clone, or the base for GPTK). Defaults to `backend.wineBinaryPath` when a
    ///   caller has no variant to inject, so `backend` still gates the graphics overrides via `libDir(for:)`.
    /// - Parameter coResidentWithSteamClient: whether `prefix` is the SHARED Steam bottle, where a running
    ///   Steam client serves Steamworks over the one wineserver. Defaults to `true` because that is the
    ///   **conservative** answer, not the common one: over-applying msync to an isolated prefix costs a user
    ///   setting, whereas under-applying it in the shared bottle splits the wineserver and silently breaks
    ///   Steamworks IPC. A new launch path that forgets this parameter therefore fails safe.
    /// - Parameter desktopGeometry: `"<width>x<height>"` in real screen pixels (see `DesktopGeometry`) for
    ///   the virtual desktop, when one is used. Nil falls back to `fallbackGameDesktopGeometry` — this stays
    ///   a plain `String?` rather than reaching for `NSScreen` here so `makePlan` remains pure and testable.
    /// - Parameter routeD3D10Helpers: the caller found a known D3D10 helper (`ProcessRouting`) installed in
    ///   `prefix` and wrote its `AppDefaults` entry. Honored only for a backend without D3D10 (GPTK) and only
    ///   when DXVK is configured — the routed helper runs on DXVK's seeded natives. It then (a) emits the
    ///   routed modules in wine's `*module` form so the per-exe entry can win for that one helper, and (b)
    ///   puts DXVK's MoltenVK on the DYLD path. Off by default: a launch with no such helper is unchanged.
    public static func makePlan(
        config: GameConfig,
        backend: BackendConfig,
        graphics: GraphicsBackend = .gptk,
        wine: URL? = nil,
        gameExe: URL,
        workingDirectory: URL? = nil,
        prefix: URL,
        logURL: URL,
        steamArguments: [String] = [],
        virtualDesktop: Bool = false,
        desktopGeometry: String? = nil,
        coResidentWithSteamClient: Bool = true,
        routeD3D10Helpers: Bool = false,
        disableD3D12: Bool = false
    ) throws -> LaunchPlan {
        guard let wine = wine ?? backend.wineBinaryPath else {
            throw LaunchError.wineNotConfigured
        }

        var environment = config.envFlags.environment(graphics: graphics)
        // Layer the base wine env (WINEDEBUG, DYLD bundled deps) under the user's flags, then force the
        // shared Steam-bottle WINEPREFIX (so the game is co-resident with the Steam client), regardless of
        // any user override.
        for (key, value) in Silo.wineEnvironment(prefix: prefix, wine: wine) where environment[key] == nil {
            environment[key] = value
        }
        environment["WINEPREFIX"] = prefix.path
        // The game shares ONE wineserver with the co-resident Steam client (see `Silo.enforceMsync`).
        // This deliberately overrides whatever EnvFlags.syncMode (and any WINEMSYNC/WINEESYNC in
        // envFlags.extra) produced — an esync/none per-game override would split the wineserver and
        // silently break Steamworks IPC, the exact failure the shared bottle exists to avoid.
        //
        // ONLY in the shared bottle, though. A manual game gets its OWN isolated prefix with no Steam
        // client in it, so there is no shared wineserver to protect — and forcing msync there silently
        // discarded the Sync picker that `PerformanceFlagsSection` shows in the manual game's own settings
        // sheet. A control that visibly does nothing is worse than no control, so the isolated case now
        // honors `EnvFlags.syncMode` exactly as the user set it.
        if coResidentWithSteamClient { Silo.enforceMsync(&environment) }

        // The active backend's translated d3d modules are overlaid into the wine runtime's own lib/wine
        // tree (GraphicsLinker.overlayGPTK / overlayDXMT), so wine loads them directly — no WINEDLLPATH.
        // Force exactly that backend's module set to builtin (`GraphicsBackend.dllOverrides`) so the
        // overlaid versions beat the native wined3d copies the in-bottle Steam client's redist (Steamworks
        // Common Redistributables) drops into system32. Each backend's runtime carries only its own builtin
        // d3d set, so the override resolves deterministically to that one layer. GPTK additionally ships
        // D3DMetal.framework + libd3dshared in the runtime's lib/external, which dyld must find; DXMT's
        // winemetal.so links the system Metal.framework, so it needs no extra DYLD path. Gated on the
        // backend being configured — an unconfigured backend means the game falls back to wine's wined3d.
        if backend.libDir(for: graphics) != nil {
            if graphics.overlaysExternalFramework {
                let external = wine.wineRuntimeExternalDir
                environment["DYLD_FALLBACK_LIBRARY_PATH"] = "\(external.path):\(wine.siloDyldFallback)"
                environment["DYLD_FALLBACK_FRAMEWORK_PATH"] = external.path
            }
            // DXVK reaches Metal via wine's winevulkan → MoltenVK. **The Vulkan driver is selected by dyld
            // NAME resolution** (`libMoltenVK.dylib` on the DYLD fallback path) — verified on-device
            // 2026-08-04 with `DYLD_PRINT_LIBRARIES`: an absolute `CX_LIBVULKAN` was IGNORED and wine loaded
            // whichever `libMoltenVK.dylib` the fallback path resolved first. So DXVK's driver is chosen by
            // putting the right dylib dir FIRST here. The DXVK runtime ships its own (patched) MoltenVK —
            // stock MoltenVK cannot create a D3D device at any feature level (Phase 0) — so its dir leads,
            // ahead of the wine runtime's bundled stock one.
            if graphics == .dxvk, let dxvkLib = backend.libDir(for: .dxvk) {
                environment["DYLD_FALLBACK_LIBRARY_PATH"] =
                    "\(dxvkLib.dxvkMoltenVKDir.path):\(wine.siloDyldFallback)"
                // Left alone, DXVK writes `<exe>_d3d11.log`, `<exe>_dxgi.log` AND its `<exe>.dxvk-cache`
                // shader cache into the WORKING DIRECTORY — i.e. straight into the user's game install
                // folder (verified on-device). Redirect both:
                // - Logs → Silo's own log dir. Setting `DXVK_LOG_PATH` does NOT silence stderr (verified),
                //   so `GraphicsFallback`'s engagement/failure signatures still reach the per-game log.
                // - The state cache → the game's PREFIX (seeded by `installDXVKPrefixLoaders`). This is the
                //   pipeline-state cache that avoids recompilation stutter on later runs, so it must PERSIST:
                //   in the prefix it survives a game reinstall/verify, travels when bottles are relocated,
                //   and is always writable (a read-only game dir would otherwise silently lose it).
                environment["DXVK_LOG_PATH"] = logURL.deletingLastPathComponent().path
                environment["DXVK_STATE_CACHE_PATH"] = prefix.appendingPathComponent(Silo.dxvkCacheDirName).path
            }
            // Per-process routing (issue #9) — see `ProcessRouting`. Only a backend that can't do D3D10, and
            // only with DXVK installed: a routed helper runs on DXVK's natives, which need DXVK's MoltenVK
            // (dyld picks it by NAME, so its dir goes on the fallback path — after D3DMetal's lib/external,
            // which carries no libMoltenVK, and ahead of wine's own bundled libs).
            var backendOverrides = DllOverrideList(parsing: graphics.dllOverrides)
            // A DXMT/DXVK launch of a game that only PROBES D3D12 — see `D3DProfile.disablesD3D12(under:)`.
            if disableD3D12, graphics != .gptk {
                backendOverrides.entries += ["d3d12", "d3d12core"].map { .init(module: $0, mode: "") }
            }
            if routeD3D10Helpers, !graphics.supportsD3D10, let dxvkLib = backend.libDir(for: .dxvk) {
                backendOverrides = backendOverrides.wildcarding(ProcessRouting.routedModules)
                let leading = graphics.overlaysExternalFramework ? ["\(wine.wineRuntimeExternalDir.path)"] : []
                environment["DYLD_FALLBACK_LIBRARY_PATH"] =
                    (leading + [dxvkLib.dxvkMoltenVKDir.path, wine.siloDyldFallback]).joined(separator: ":")
            }
            // The user's own `WINEDLLOVERRIDES` (from `EnvFlags.extra`) wins PER MODULE: any module it names is
            // dropped from the backend set, so it is the only entry wine sees for that module. Plain
            // concatenation let the backend's later entry silently win (issue #9). Modules the user doesn't
            // name keep the backend's coherence overrides.
            environment["WINEDLLOVERRIDES"] = DllOverrideList.merged(
                base: backendOverrides,
                overriding: DllOverrideList(parsing: environment["WINEDLLOVERRIDES"])).rendered
        }

        return LaunchPlan(
            executable: wine,
            // Steam's own launch options first, then the user's — so a hand-added `-windowed` extends the
            // `-game dab` the game cannot start without, rather than replacing it. Anything the user already
            // typed WINS and is not re-added (see `mergeArguments`).
            arguments: Self.invocation(for: gameExe,
                                       virtualDesktop: config.needsVirtualDesktop || virtualDesktop,
                                       geometry: desktopGeometry)
                + Self.mergeArguments(steam: steamArguments, user: config.customArgs),
            environment: environment,
            // A game may resolve its data relative to a "start in" dir that isn't the exe's own folder
            // (e.g. an installer shortcut's WORKING_DIR). Honor it when set; otherwise default to the exe dir.
            currentDirectory: workingDirectory ?? gameExe.deletingLastPathComponent(),
            logURL: logURL
        )
    }

    /// Wine desktop name for a GAME's virtual desktop — deliberately NOT the `Silo` desktop
    /// `SteamBottle.launchSteam` runs the Steam client in. `explorer` scopes a desktop by NAME, so a game
    /// launched under `/desktop=Silo,…` while the client is up would join the client's EXISTING desktop and
    /// inherit its size, making the geometry below a no-op in the shared bottle — the one place it matters
    /// most. A distinct name gets the game its own desktop at its own size. Reusing this one name across
    /// sequential game launches is fine: Silo never runs two games at once in a bottle.
    static let gameDesktopName = "SiloGame"

    /// Geometry for a game's virtual desktop when the caller couldn't resolve the real screen (a headless
    /// test, or an off-main call). Explicitly NOT `SteamBottle.fallbackDesktopGeometry`: that 1440x900 is the
    /// Steam client's no-screen CEF-window fallback, and inheriting it for a GAME capped it at a fraction of
    /// a Retina panel — the fallback was making the display worse in the very path meant to fix it.
    static let fallbackGameDesktopGeometry = "1920x1080"

    /// The wine argument vector that runs `target`. Wine can exec a PE image (`.exe`) directly, but a
    /// Windows Installer package (`.msi`) is data, not a PE — it must be handed to the bottle's builtin
    /// `msiexec /i`. Everything else runs directly. (Steam/manual game targets are always `.exe`; only the
    /// "run installer" path feeds an `.msi` here.)
    /// - Parameter geometry: the desktop size in real screen pixels; nil uses `fallbackGameDesktopGeometry`.
    static func invocation(
        for target: URL, virtualDesktop: Bool = false, geometry: String? = nil
    ) -> [String] {
        // `explorer /desktop=` runs the target inside a wine-managed desktop window. Wine then satisfies a
        // display-mode change ITSELF instead of asking macOS for a mode it may not have — which is the whole
        // fix for a game that saved a resolution this display cannot produce (see
        // `GameConfig.needsVirtualDesktop`). Same mechanism Silo already uses for the Steam client.
        let base: [String]
        if target.pathExtension.lowercased() == "msi" {
            base = ["msiexec", "/i", dosPath(for: target)]
        } else {
            base = [target.path]
        }
        guard virtualDesktop else { return base }
        let size = (geometry?.isEmpty == false ? geometry! : fallbackGameDesktopGeometry)
        return ["explorer", "/desktop=\(gameDesktopName),\(size)"] + base
    }

    /// Map a unix path to its `Z:` DOS equivalent (wine's default unix-root drive), e.g.
    /// `/a/b c.msi` → `Z:\a\b c.msi`. `msiexec` needs a DOS path; the child gets the argv element verbatim
    /// (no shell), so spaces need no quoting.
    static func dosPath(for url: URL) -> String {
        "Z:" + url.path.replacingOccurrences(of: "/", with: "\\")
    }

    // MARK: - Full pipeline

    /// Launch a game **co-resident in a shared prefix** (the Steam bottle) under GPTK, where a running
    /// Steam client serves Steamworks. Links graphics into the shared prefix, writes `steam_appid.txt`,
    /// and spawns with `WINEPREFIX` forced to `prefix`. The prefix must already be provisioned (by
    /// `SteamBottle`). Returns the child PID.
    /// - Parameter desktopGeometry: forwarded to `makePlan` — the real screen's pixel size, resolved by the
    ///   caller (`DesktopGeometry.mainScreen()` on the main actor). Only consulted when the game actually
    ///   runs in a virtual desktop.
    @discardableResult
    public func launchInBottle(
        app: SteamApp, config: GameConfig, backend: BackendConfig,
        graphics: GraphicsBackend, wine: URL? = nil, prefix: URL, logURL: URL,
        gameExe: URL? = nil, desktopGeometry: String? = nil, profile: D3DProfile? = nil
    ) async throws -> Int32 {
        guard let launchWine = wine ?? backend.wineBinaryPath else { throw LaunchError.wineNotConfigured }
        // Reuse the exe the caller already resolved (the VM resolves it once to pick the backend), else
        // resolve it here — avoids a second full install-dir walk AND guarantees the launched binary is the
        // one the backend decision was made against.
        let gameExe = try gameExe ?? resolveExecutable(app: app, config: config)
        try check32BitSupported(gameExe, graphics: graphics)
        try linkGraphics(backendConfig: backend, graphics: graphics, wine: launchWine, prefix: prefix)
        try presenceInstaller.apply(strategy: config.presence, appID: app.appID, gameExe: gameExe)
        // Self-healing: the PREVIOUS run's log is the memory. If the game quit because it asked for a
        // display mode this Mac cannot switch to, run it inside wine's virtual desktop this time — no
        // setting to find, no guess before the fact, and it costs a single read of a file already on hand.
        // Only the LAST launch — Silo's logs append, so scanning the whole file would pin a game to the
        // virtual desktop forever after a single failure, even once its saved resolution is fixed.
        let priorLog = LaunchPlan.lastLaunchSection(
            of: (try? String(contentsOf: logURL, encoding: .utf8)) ?? "")
        let disableD3D12 = Self.shouldDisableD3D12(profile: profile, graphics: graphics, installRoot: app.installURL)
        func plan(routing: Bool) throws -> LaunchPlan {
            try Self.makePlan(
                config: config, backend: backend, graphics: graphics, wine: launchWine,
                gameExe: gameExe, prefix: prefix, logURL: logURL,
                steamArguments: steamLaunchEntry(for: app)?.arguments ?? [],
                virtualDesktop: GraphicsFallback.requestedUnavailableDisplayMode(priorLog),
                desktopGeometry: desktopGeometry,
                coResidentWithSteamClient: true,   // the shared Steam bottle — msync is mandatory here
                routeD3D10Helpers: routing,
                disableD3D12: disableD3D12)
        }
        let routed = await routeD3D10Helpers(
            backend: backend, graphics: graphics, wine: launchWine, prefix: prefix,
            toolEnvironment: try plan(routing: false).environment)
        return try await spawn(try plan(routing: routed))
    }

    /// Whether this DXMT/DXVK launch disables `d3d12`: the profile must allow it AND a walk of the whole
    /// install must prove no PE imports it (a launcher's real game exe, a deep renderer DLL). Anything
    /// unproven fails open. See `D3DProfile.disablesD3D12(under:)`.
    static func shouldDisableD3D12(profile: D3DProfile?, graphics: GraphicsBackend, installRoot: URL) -> Bool {
        guard let profile, profile.disablesD3D12(under: graphics) else { return false }
        return D3DProfile.anyPEImportsD3D12(under: installRoot) == false
    }

    // MARK: - Manual (non-Steam) games

    /// Launch a user-added non-Steam game in the bottle prefix under GPTK. No Steam presence (these don't
    /// use Steamworks) and no Steam client requirement — just wine + the absolute `.exe` path. Returns PID.
    /// - Parameter desktopGeometry: forwarded to `makePlan` — see `launchInBottle`.
    @discardableResult
    public func launchManualGame(
        _ game: ManualGame, backend: BackendConfig,
        graphics: GraphicsBackend, wine: URL? = nil, prefix: URL, logURL: URL,
        desktopGeometry: String? = nil, profile: D3DProfile? = nil
    ) async throws -> Int32 {
        guard let launchWine = wine ?? backend.wineBinaryPath else { throw LaunchError.wineNotConfigured }
        guard FileManager.default.fileExists(atPath: game.executablePath.path) else {
            throw LaunchError.executableNotFound(game.executablePath)
        }
        try check32BitSupported(game.executablePath, graphics: graphics)
        try linkGraphics(backendConfig: backend, graphics: graphics, wine: launchWine, prefix: prefix)
        // A manual game's install root is unknown; its exe's folder (and everything under it) is the tree.
        let disableD3D12 = Self.shouldDisableD3D12(
            profile: profile, graphics: graphics, installRoot: game.executablePath.deletingLastPathComponent())
        func plan(routing: Bool) throws -> LaunchPlan {
            try Self.makePlan(
                config: game.gameConfig, backend: backend, graphics: graphics, wine: launchWine,
                gameExe: game.executablePath, workingDirectory: game.workingDirectory, prefix: prefix,
                logURL: logURL, desktopGeometry: desktopGeometry,
                // Its OWN isolated prefix — no Steam client, no shared wineserver, so the Sync picker stands.
                coResidentWithSteamClient: false,
                routeD3D10Helpers: routing,
                disableD3D12: disableD3D12)
        }
        // A standalone Rockstar Games Launcher install is a manual game too — same routing.
        let routed = await routeD3D10Helpers(
            backend: backend, graphics: graphics, wine: launchWine, prefix: prefix,
            toolEnvironment: try plan(routing: false).environment)
        return try await spawn(try plan(routing: routed))
    }

    /// Run an installer (`.exe` or `.msi`) in the bottle prefix and **WAIT for it to finish**. Unlike a game
    /// launch (detached — Silo never owns a game's lifecycle), an installer is transient setup, like the
    /// license-bearing component installers: it runs blocking, so this returns when the user closes its
    /// window. That exit is the deterministic "install finished" signal the caller uses to scan for the
    /// shortcuts it wrote — no polling, no focus heuristics. Installs into the bottle's `drive_c`.
    @discardableResult
    public func runInstaller(
        exe: URL, backend: BackendConfig, graphics: GraphicsBackend = .gptk, prefix: URL, logURL: URL
    ) async throws -> ProcessResult {
        guard let wine = backend.wineBinaryPath else { throw LaunchError.wineNotConfigured }
        guard FileManager.default.fileExists(atPath: exe.path) else {
            throw LaunchError.executableNotFound(exe)
        }
        try linkGraphics(backendConfig: backend, graphics: graphics, wine: wine, prefix: prefix)
        let plan = try Self.makePlan(
            config: GameConfig(appID: 0, presence: .none), backend: backend, graphics: graphics,
            wine: wine, gameExe: exe, prefix: prefix, logURL: logURL,
            // Only ever a MANUAL game's own bottle (`GameLibraryViewModel.runInstaller(_:forBottle:)`
            // resolves `paths.manualBottle(id)`); the Steam bottle's own component installers go through
            // `SteamBottle.provisionComponents`, not here.
            coResidentWithSteamClient: false)
        writeLogHeader(for: plan)
        let result = try await runner.run(
            executable: plan.executable, arguments: plan.arguments,
            environment: plan.environment, currentDirectory: plan.currentDirectory)
        // Best-effort: append the installer's output under the header (the log viewer shows manual logs).
        if let handle = try? FileHandle(forWritingTo: logURL) {
            defer { try? handle.close() }
            _ = try? handle.seekToEnd()
            try? handle.write(contentsOf: result.standardOutput)
            try? handle.write(contentsOf: result.standardError)
        }
        return result
    }

    /// Route the known D3D10 helper processes (`ProcessRouting`) installed in `prefix` off D3DMetal, for a
    /// launch whose backend has no D3D10 (GPTK). Seeds DXVK's natives into the prefix (what the helper runs
    /// on) and writes each helper's `AppDefaults\<exe>\DllOverrides` entry via `regedit` — skipped when
    /// `user.reg` already carries it, so a steady-state launch costs one file read. Returns whether routing
    /// is in effect, i.e. whether `makePlan` should emit the routed modules in `*module` form.
    ///
    /// The registry entry is per-EXECUTABLE prefix state, not per-backend state: it is the same whichever
    /// backend a co-resident game uses, and DXMT/DXVK launches keep the plain override form that beats it —
    /// so it never changes what a non-GPTK launch loads. Fails soft: if the registry write fails the launch
    /// proceeds unrouted (the helper keeps today's behavior) rather than being blocked.
    /// - Parameter toolEnvironment: the launch's own environment (prefix, sync mode, DYLD), so `regedit`
    ///   attaches to the same wineserver the game is about to use instead of forking a second one.
    private func routeD3D10Helpers(
        backend: BackendConfig, graphics: GraphicsBackend, wine: URL, prefix: URL,
        toolEnvironment: [String: String]
    ) async -> Bool {
        guard !graphics.supportsD3D10, backend.libDir(for: graphics) != nil,
              let dxvkLib = backend.libDir(for: .dxvk) else { return false }
        let helpers = ProcessRouting.installedHelpers(in: prefix)
        guard !helpers.isEmpty else { return false }
        // Fail soft like the registry write below: routing is an improvement for one helper, never a reason
        // to block the game itself.
        guard (try? linker.installDXVKPrefixLoaders(prefix: prefix, dxvkLibDir: dxvkLib)) != nil else { return false }

        let userReg = (try? String(contentsOf: prefix.appendingPathComponent("user.reg"), encoding: .utf8)) ?? ""
        if ProcessRouting.isApplied(for: helpers, userReg: userReg) { return true }
        let regFile = prefix.appendingPathComponent("drive_c/silo-process-routing.reg")
        guard (try? ProcessRouting.registryScript(for: helpers)
                .write(to: regFile, atomically: true, encoding: .utf8)) != nil else { return false }
        defer { try? FileManager.default.removeItem(at: regFile) }
        var environment = toolEnvironment
        environment["WINEDLLOVERRIDES"] = nil   // regedit needs no graphics overrides
        let result = try? await runner.run(
            executable: wine, arguments: ["regedit", "/S", "C:\\silo-process-routing.reg"],
            environment: environment, currentDirectory: prefix)
        return result?.succeeded == true
    }

    private func spawn(_ plan: LaunchPlan) async throws -> Int32 {
        writeLogHeader(for: plan)
        return try await runner.spawnDetached(
            executable: plan.executable, arguments: plan.arguments,
            environment: plan.environment, currentDirectory: plan.currentDirectory, logURL: plan.logURL)
    }

    /// Truncate the log and write the resolved launch context at the top (a fresh log per launch); the
    /// child's stdout/stderr then appends after it (`spawnDetached` seeks to end). Best-effort — a failed
    /// header write never blocks the launch.
    private func writeLogHeader(for plan: LaunchPlan) {
        try? FileManager.default.createDirectory(
            at: plan.logURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        LogRotation.rotate(plan.logURL)   // keep the previous launches as <id>.1.log … — see `LogRotation`
        try? Data(plan.logHeader(at: Date()).utf8).write(to: plan.logURL)
    }

    /// Whether a launched process is still alive (best-effort). Used only by the first-run Steam WARM-UP,
    /// which owns its transient client PID locally to drive the download/relaunch loop; Silo does NOT track
    /// user-launched games or the running Steam client this way (it launches them detached and lets them
    /// outlive the app — see `WineServerProbe` for PID-free bottle liveness).
    public func isRunning(pid: Int32) -> Bool { runner.isRunning(pid: pid) }

    /// SIGTERM a process (best-effort) — used only by the warm-up to shut its transient download client down
    /// so setup can wrap the steamwebhelper. Not a user-facing "stop": Silo doesn't stop running games.
    public func terminate(pid: Int32) { runner.terminate(pid: pid) }

    /// The absolute path of the executable a Steam game would launch (from `config.executableRelativePath`
    /// or an auto-scan of its install dir), or nil if it can't be resolved. Used by `BackendChooser` to pick
    /// the Automatic backend from the game binary. Does a directory walk when auto-detecting — call off-main.
    public func resolvedExecutable(app: SteamApp, config: GameConfig) -> URL? {
        try? resolveExecutable(app: app, config: config)
    }

    /// Run a built-in wine tool (e.g. `winecfg`) against `prefix` with the resolved `wine`, detached. The
    /// caller resolves `{prefix, wine}` through `BottleResolver` (never hard-codes them). Msync env so the
    /// tool shares the bottle's wineserver instead of forking a second one on the same prefix.
    public func runWineTool(_ tool: String, arguments: [String] = [], prefix: URL, wine: URL) async {
        _ = try? await runner.spawnDetached(
            executable: wine, arguments: [tool] + arguments,
            environment: Silo.msyncWineEnvironment(prefix: prefix, wine: wine), currentDirectory: nil,
            logURL: prefix.appendingPathComponent("winetool.log"))
    }

    /// Combine Steam's launch options with the user's own, without duplicating a switch the user already
    /// set by hand.
    ///
    /// **Backwards compatibility, and the reason this is not a plain concatenation.** Before Silo read
    /// `appinfo.vdf`, the only way to start a Source game was to type its arguments into the game's settings —
    /// so existing configs already contain `-game dab`, `-game te120`, and so on. Appending Steam's copy would
    /// produce `-game dab -windowed -game dab`, and Source takes the LAST `-game`, which quietly changes which
    /// mod loads. A switch present in `user` therefore suppresses Steam's copy of it, along with the values
    /// that follow it. Values are matched by switch (a token starting with `-` or `+`), which is how both
    /// Source and Steam's own options are written.
    static func mergeArguments(steam: [String], user: [String]) -> [String] {
        guard !user.isEmpty else { return steam }
        func isSwitch(_ token: String) -> Bool { token.hasPrefix("-") || token.hasPrefix("+") }
        let userSwitches = Set(user.filter(isSwitch))
        var out: [String] = []
        var dropping = false
        for token in steam {
            if isSwitch(token) { dropping = userSwitches.contains(token) }
            if !dropping { out.append(token) }
        }
        return out + user
    }

    // MARK: - Helpers

    private func resolveExecutable(app: SteamApp, config: GameConfig) throws -> URL {
        let installURL = app.installURL
        if let relative = config.executableRelativePath {
            // A user-entered relative exe must stay inside the install dir — reject a path that climbs out.
            guard !relative.split(separator: "/").contains("..") else {
                throw LaunchError.executableNotFound(installURL)
            }
            // The pinned path must still EXIST. A game update that renames or moves its exe (routine for UE
            // and Unity titles) otherwise left us spawning `wine <gone.exe>`: the process starts, writes an
            // error into the log, exits — and the user is told "Launched <game>." `launchManualGame` already
            // checks; this path didn't.
            let pinned = installURL.appendingPathComponent(relative)
            guard FileManager.default.fileExists(atPath: pinned.path) else {
                throw LaunchError.executableNotFound(pinned)
            }
            return pinned
        }
        // Steam knows exactly which binary it would run — use that before guessing. `hl2.exe` is the case
        // that matters: the heuristic picked the biggest exe in the tree (`bin/elementviewer.exe`, a 3 MB
        // model viewer) over a 250 KB launcher at the root.
        if let entry = steamLaunchEntry(for: app) {
            let exe = installURL.appendingPathComponent(entry.executable)
            if FileManager.default.fileExists(atPath: exe.path) { return exe }
        }
        if let found = ExecutableResolver.firstExecutable(in: installURL) { return found }
        throw LaunchError.executableNotFound(installURL)
    }

    /// Wire up the selected backend's graphics translation before launch: overlay D3DMetal (GPTK) or DXMT
    /// into the wine RUNTIME (idempotent, shared by every co-resident game in that backend's bottle). Both
    /// Metal backends ALSO seed the prefix with the modules wine can't otherwise resolve by name: DXMT's
    /// `winemetal.dll` (see `installDXMTPrefixLoaders`) and GPTK's `nvapi64`/`nvngx` (see
    /// `installGPTKPrefixLoaders`). Skipped when that backend is unconfigured — the game then falls back to
    /// wine's own wined3d.
    private func linkGraphics(
        backendConfig: BackendConfig, graphics: GraphicsBackend, wine: URL, prefix: URL
    ) throws {
        guard let libDir = backendConfig.libDir(for: graphics) else { return }
        switch graphics {
        case .gptk:
            try linker.overlayGPTK(wineBinary: wine, gptkLibDir: libDir)
            // Seed nvapi64/nvngx into the prefix so wine can resolve those names at all — without it the
            // `=b` override has nothing to bind (see `installGPTKPrefixLoaders`; same trap as winemetal).
            try linker.installGPTKPrefixLoaders(prefix: prefix, gptkLibDir: libDir)
        case .dxmt:
            try linker.overlayDXMT(wineBinary: wine, dxmtLibDir: libDir)
            try linker.installDXMTPrefixLoaders(prefix: prefix, dxmtLibDir: libDir)
        case .dxvk:
            // Native DXVK overlays nothing into the runtime — seed its d3d9/10core/11 into the prefix's
            // system32/syswow64, where the `=n` override loads them (mirrors DXMT's winemetal seed).
            try linker.installDXVKPrefixLoaders(prefix: prefix, dxvkLibDir: libDir)
        }
    }

}
