import Foundation

/// Composition root: constructs every service + the long-lived view models, and wires them together.
@MainActor
@Observable
public final class AppEnvironment {
    public let paths: AppPaths
    let configStore: ConfigStore
    let runner: ProcessRunning
    let linker: GraphicsLinker
    let orchestrator: LaunchOrchestrator
    let discovery: DiscoveryEngine
    let runtimeManager: RuntimeManager
    /// Runs Wine maintenance tools + registry tweaks (Retina) against the shared Steam bottle.
    let wineTools: WineTools

    public let gameLibrary: GameLibraryViewModel
    public let backendSettings: BackendSettingsViewModel
    public let runtime: RuntimeViewModel
    /// The DXMT settings tab / onboarding step — the SAME install flow as `runtime`, parameterized for
    /// DXMT (its own releases, its own default persisted to `BackendConfig.dxmtLibDirPath`).
    public let dxmtRuntime: RuntimeViewModel
    /// The DXVK settings tab / onboarding step — same install flow, parameterized for DXVK (its own releases,
    /// its own default persisted to `BackendConfig.dxvkLibDirPath`). Enables the DirectX 9 backend.
    public let dxvkRuntime: RuntimeViewModel
    public let gptkManager: GPTKManagerViewModel
    /// The Steam bottle's settings VM (setup / launch), shared by the Library + the settings pane.
    public let steamBottleVM: SteamBottleViewModel
    /// The owner of the Steam bottle's live client (shared by the Library + the settings pane).
    public let steamClientSession: SteamClientSession
    public let steamStore = SteamStoreClient()

    private let updater: Updater
    /// The inline self-update flow (check / download / relaunch) — Settings → General → Updates.
    public let updates: UpdateCoordinator
    /// The bottles-location move flow (Settings → General → Bottles).
    public let bottles: BottlesRelocationCoordinator
    public private(set) var didBootstrap = false
    private var isBootstrapping = false
    /// A deep link (from a Desktop shortcut) that arrived before the app finished bootstrapping — the library
    /// isn't loaded yet, so we hold it and route it the moment `bootstrap()` completes. At most one is kept
    /// (the newest click wins); a link that arrives once bootstrapped routes immediately, never queued.
    private var pendingDeepLink: SiloDeepLink?
    /// Re-entrancy guard for the guided setup chain (the onboarding "Set up" button) — a double-tap in the
    /// sub-millisecond window before the runtime/bottle busy flags flip would otherwise start two chains.
    private var isRunningFullSetup = false

    public init(
        paths: AppPaths = .standard(),
        runner: ProcessRunning = SystemProcessRunner(),
        updater: Updater? = nil,
        runtimeSession: URLSession = .shared,
        rosettaInstalled: @escaping @Sendable () -> Bool = { Rosetta.isInstalled() }
    ) {
        self.paths = paths
        self.runner = runner
        self.rosettaProbe = rosettaInstalled
        let rosettaReady = rosettaInstalled()
        self.rosettaReady = rosettaReady
        self.rosettaWasMissing = !rosettaReady
        self.wineTools = WineTools(runner: runner)
        let updater = updater ?? Updater(runner: runner)
        self.updater = updater
        self.updates = UpdateCoordinator(updater: updater, updatesDir: paths.updatesDir)
        self.bottles = BottlesRelocationCoordinator(paths: paths, updater: updater)

        let configStore = ConfigStore(paths: paths)
        let linker = GraphicsLinker()
        let discovery = DiscoveryEngine()
        let orchestrator = LaunchOrchestrator(runner: runner, linker: linker,
                                              steamClientRoot: paths.steamBottleClientDir)
        let runtimeManager = RuntimeManager(paths: paths, runner: runner, session: runtimeSession)

        self.configStore = configStore
        self.linker = linker
        self.discovery = discovery
        self.orchestrator = orchestrator
        self.runtimeManager = runtimeManager

        let initialBackend = BackendConfig()
        self.backendSettings = BackendSettingsViewModel(
            config: initialBackend, configStore: configStore)
        self.runtime = RuntimeViewModel(manager: runtimeManager, repo: Silo.wineRepo)
        let backendSettings = self.backendSettings
        self.dxmtRuntime = RuntimeViewModel(
            kind: .dxmt(manager: runtimeManager,
                        wineRuntimeName: { backendSettings.config.wineRuntimeName }),
            manager: runtimeManager, repo: Silo.wineRepo)
        self.dxvkRuntime = RuntimeViewModel(
            kind: .dxvk(manager: runtimeManager,
                        wineRuntimeName: { backendSettings.config.wineRuntimeName }),
            manager: runtimeManager, repo: Silo.wineRepo)
        self.gptkManager = GPTKManagerViewModel(importer: GPTKImporter(runner: runner, paths: paths))

        // The single Steam bottle + its live client session + settings VM. The client runs on the base wine
        // (CEF needs no d3d; a co-resident game picks the variant runtime — shared wineserver).
        // `runtimeSession` is threaded in so the bottle's own artifact downloads (core fonts, the SDK
        // cabinets, Steam) are stubbable — without it they went to `URLSession.shared`, i.e. the real
        // network, from inside the setup tests.
        let steamBottle = SteamBottle(runner: runner, session: runtimeSession, paths: paths,
                                      rosettaInstalled: rosettaInstalled)
        let steamClientSession = SteamClientSession(bottle: steamBottle, orchestrator: orchestrator)
        let steamBottleVM = SteamBottleViewModel(
            bottle: steamBottle, session: steamClientSession)
        self.steamClientSession = steamClientSession
        self.steamBottleVM = steamBottleVM

        let gameLibrary = GameLibraryViewModel(
            bottle: steamBottle, discovery: discovery, orchestrator: orchestrator,
            configStore: configStore, paths: paths, backend: initialBackend,
            session: steamClientSession,
            provisioner: WinePrefixProvisioner(runner: runner))
        self.gameLibrary = gameLibrary

        backendSettings.onChange = { [weak self] in self?.applyBackend($0) }
        gptkManager.onDefaultChanged = { [weak self] install in
            Task { await self?.backendSettings.applyDefaultGPTK(install) }
        }
        runtime.onDefaultChanged = { [weak self] install in
            Task { await self?.backendSettings.applyDefaultWine(install) }
        }
        // The DXMT default persists to a different config field (the DXMT lib dir); an unusable install
        // (no module dir) is ignored so the config never adopts a broken runtime.
        dxmtRuntime.onDefaultChanged = { [weak self] install in
            guard let lib = install.artifact else { return }
            Task { await self?.backendSettings.applyDXMTLibDir(lib, name: install.name) }
        }
        dxvkRuntime.onDefaultChanged = { [weak self] install in
            guard let lib = install.artifact else { return }
            Task { await self?.backendSettings.applyDXVKLibDir(lib, name: install.name) }
        }
        // Removing the CURRENT default runtime clears its persisted config path, so the readiness gates
        // (all `!= nil` checks) don't stick true against a deleted runtime — every launch would otherwise
        // fail with a dangling path, and onboarding would keep showing the step "Done".
        // Deleting/replacing a runtime while a game or the Steam client is live would yank the wine tree
        // out from under a running wineserver — the same corruption the bottle-move guard exists for.
        for vm in [runtime, dxmtRuntime, dxvkRuntime] {
            vm.blockedReason = { [weak self] in
                guard self?.blockedForBottleWork() == true else { return nil }
                return "Quit any running games and Steam first."
            }
        }
        runtime.onDefaultRemoved = { [weak self] in Task { await self?.backendSettings.clearWineDefault() } }
        gptkManager.onDefaultRemoved = { [weak self] in Task { await self?.backendSettings.clearGPTKDefault() } }
        dxmtRuntime.onDefaultRemoved = { [weak self] in Task { await self?.backendSettings.clearDXMTDefault() } }
        dxvkRuntime.onDefaultRemoved = { [weak self] in Task { await self?.backendSettings.clearDXVKDefault() } }
        // A fresh Steam install must flip the library's cached `steamReady` gate (it drives onboarding);
        // load() re-probes the cache off-main. Without this, onboarding would stall until a relaunch.
        steamBottleVM.onSteamInstalled = { [weak self] in Task { await self?.gameLibrary.load() } }
        // Relocation must refuse while anything runs in a bottle (see `anythingRunning`). Both gates probe
        // the wineserver socket at the decision point (a button press — not a hot path), so an orphan left by
        // a prior run's hard crash still blocks a move/update over its live prefix.
        bottles.isBlocked = { [weak self] in self?.blockedForBottleWork() ?? true }
        // A self-update relaunches Silo (tearing everything down), so refuse it while a game/client is live.
        updates.isBlocked = { [weak self] in self?.blockedForBottleWork() ?? true }
        // Refuse launches while bottles are being moved (the prefixes are being copied off-volume + deleted).
        gameLibrary.isRelocating = { [weak self] in self?.bottles.busy ?? false }
        // …and while a self-update is downloading/installing (it relaunches Silo via exit(0), which would
        // otherwise orphan a game started in that window).
        gameLibrary.isUpdating = { [weak self] in self?.updates.isInstalling ?? false }
    }

    /// Fan out a backend-config change to the view models that depend on it.
    private func applyBackend(_ config: BackendConfig) {
        refreshWineIntegrity(config)
        gameLibrary.updateBackend(config)
        // The Steam client runs on the base wine (CEF; a co-resident game picks the variant runtime).
        // updateWine on the bottle VM also updates its session's wine.
        steamBottleVM.updateWine(config.wineBinaryPath)
    }

    /// Load persisted config and populate the UI. Idempotent.
    public func bootstrap() async {
        guard !didBootstrap, !isBootstrapping else { return }
        isBootstrapping = true
        rosettaReady = rosettaReady || rosettaProbe()   // installed outside Silo since launch
        let state = await configStore.load()
        backendSettings.config = state.backend
        applyBackend(state.backend)
        gptkManager.defaultName = state.backend.gptkRuntimeName
        gptkManager.refresh()
        runtime.defaultName = state.backend.wineRuntimeName
        await runtime.refresh()
        dxmtRuntime.defaultName = state.backend.dxmtRuntimeName
        await dxmtRuntime.refresh()
        dxvkRuntime.defaultName = state.backend.dxvkRuntimeName
        await dxvkRuntime.refresh()
        // Populate the bottle VM's cached installed-flag (settings buttons gate on it).
        await steamBottleVM.refreshInstalled()
        // Library = games installed in the Steam bottle.
        await gameLibrary.load()
        await updates.checkForUpdate()   // best-effort; nil updateCheck on offline
        didBootstrap = true
        isBootstrapping = false
        // A shortcut may have cold-launched the app: route the link now that the library is loaded. Read +
        // clear synchronously (no await between the flip above and here) so a link arriving in this instant
        // routes itself via `handleDeepLink` instead of being double-processed.
        if let link = pendingDeepLink { pendingDeepLink = nil; await route(link) }
    }

    // MARK: - Deep links (Desktop game shortcuts)

    /// Handle an incoming `silo://play/…` deep link (from `SiloApp.onOpenURL`). If the app is still
    /// bootstrapping the library isn't loaded yet, so the link is held and routed when `bootstrap()` finishes;
    /// otherwise it routes immediately.
    public func handleDeepLink(_ link: SiloDeepLink) async {
        guard didBootstrap else { pendingDeepLink = link; return }
        await route(link)
    }

    /// Look the game up in the loaded library and play it via the SAME path the Play button uses — so the
    /// backend (Automatic/learned-DXMT), prefix, and Steam-client requirement are all resolved fresh. A single
    /// `load()` retry covers a game installed/added since the last scan; a still-missing target is ignored
    /// (uninstalled/removed) rather than surfaced from a background-launched shortcut.
    private func route(_ link: SiloDeepLink) async {
        switch link {
        case .playSteam(let appID):
            if gameLibrary.games.first(where: { $0.appID == appID }) == nil { await gameLibrary.load() }
            guard let game = gameLibrary.games.first(where: { $0.appID == appID }) else { return }
            await gameLibrary.play(game)
        case .playManual(let id):
            if gameLibrary.manualGames.first(where: { $0.id == id }) == nil { await gameLibrary.load() }
            guard let game = gameLibrary.manualGames.first(where: { $0.id == id }) else { return }
            await gameLibrary.playManual(game)
        }
    }

    /// Reload the bottle's game library (e.g. on app re-activation).
    public func refreshLibraryIfReady() async {
        // Reload on every re-activation once bootstrapped — NOT gated on the last-known `steamReady`, which
        // would block the very reload that would notice a bottle deleted (or restored) out-of-band. `load()`
        // re-probes readiness off-main, so the cache re-syncs both directions.
        guard didBootstrap else { return }
        await gameLibrary.load()
    }

    // MARK: - Bottles location

    /// "Is anything running in a bottle right now" — a launch in flight, a bottle mid-setup, or ANY bottle
    /// with a live `wineserver` (a running game/Steam, detected PID-free by `WineServerProbe`, even one
    /// orphaned by a prior crash). Relocation/update refuse then (moving a prefix out from under its live
    /// server corrupts it). It reads a `stat` per bottle — cheap enough for the Move/Update button's disabled
    /// state, though it won't reactively re-render when a server appears/disappears; the action gate
    /// (`blockedForBottleWork`) re-checks at the moment the user acts, so correctness never depends on the
    /// body being current.
    public var anythingRunning: Bool {
        gameLibrary.launchInFlight
            || steamBottleVM.busy
            || WineServerProbe.isAnyBottleLive(paths: paths)
    }

    /// The relocation/update gate — evaluated at the moment the user acts (a button press, never a hot path).
    /// Refuse while: anything runs in a bottle now (incl. an in-flight launch, a bottle mid-setup, or a live
    /// wineserver — even a crash orphan); or the OTHER relaunching operation is already in flight (a move and
    /// a self-update must not overlap — both end in a relaunch/exit).
    func blockedForBottleWork() -> Bool {
        anythingRunning || bottles.busy || updates.isInstalling
    }

    // MARK: - Rosetta 2 (issue #7 — the x86_64 wine runtime can't run without it)

    private let rosettaProbe: @Sendable () -> Bool
    public private(set) var rosettaReady: Bool
    /// Rosetta was missing when Silo started — keeps its onboarding step on screen (ticked "Done") after the
    /// install, rather than making the step list shift under the user.
    public let rosettaWasMissing: Bool
    public private(set) var rosettaInstalling = false
    public private(set) var rosettaMessage: String?

    /// Install Rosetta via `softwareupdate` (no admin prompt). A successful install counts as ready even if
    /// the probe disagrees — the probe is an inferred signal, and a false "missing" must never lock setup.
    public func installRosetta() async {
        guard !rosettaInstalling else { return }
        rosettaInstalling = true
        defer { rosettaInstalling = false }
        do {
            try await Rosetta.install(runner: runner)
            rosettaReady = true
            rosettaMessage = nil
        } catch {
            rosettaReady = rosettaProbe()
            rosettaMessage = error.localizedDescription
        }
    }

    // MARK: - Wine runtime repair (a pre-0.5.3 GPTK overlay stubbed wine's d3d10 — see RuntimeIntegrity)

    /// The default wine runtime (or a clone derived from it) carries GPTK's stub `d3d10.dll`, so D3D10
    /// games fail on every backend until it's re-downloaded. Only raised when the runtime has a name to
    /// re-download by.
    public private(set) var wineRuntimeNeedsRepair = false
    public private(set) var wineRepairing = false
    /// Why the last repair attempt failed, shown on the repair prompt; nil after a success.
    public private(set) var wineRepairMessage: String?

    /// Re-probe the configured wine runtime. One small file read per tree, so it's cheap to run on every
    /// backend-config change: switching to a fresh runtime clears the prompt at once.
    private func refreshWineIntegrity(_ config: BackendConfig) {
        guard let wine = config.wineBinaryPath, config.wineRuntimeName != nil else {
            wineRuntimeNeedsRepair = false
            return
        }
        wineRuntimeNeedsRepair = RuntimeIntegrity.needsRepair(wineBinary: wine)
    }

    /// Re-download the default wine runtime (same release) and drop its stale clones. Refused, with the
    /// reason as the message, while a game or Steam is running in a bottle.
    public func repairWineRuntime() async {
        guard !wineRepairing else { return }
        wineRepairing = true
        await runWineRepair()
    }

    /// `repairWineRuntime` for a button: flips `wineRepairing` before returning, so a prompt gated on it
    /// hides in the same update instead of re-presenting until the task gets scheduled.
    public func startWineRepair() {
        guard !wineRepairing else { return }
        wineRepairing = true
        Task { await runWineRepair() }
    }

    private func runWineRepair() async {
        defer { wineRepairing = false }
        guard let name = backendSettings.config.wineRuntimeName else { return }
        let repaired = await runtime.reinstall(name)
        refreshWineIntegrity(backendSettings.config)
        wineRepairMessage = repaired && !wineRuntimeNeedsRepair ? nil : runtime.statusMessage
    }

    // MARK: - Setup readiness (drives the Library onboarding)

    public var wineReady: Bool { backendSettings.config.wineBinaryPath != nil }
    public var gptkReady: Bool { backendSettings.config.gptkLibDirPath != nil }
    /// The Steam bottle has a warmed client — drives the library's onboarding-vs-content gate.
    public var steamReady: Bool { gameLibrary.steamReady }
    public var setupComplete: Bool { wineReady && gptkReady && steamReady }

    /// The bottles live on a relocated drive that isn't currently mounted — a distinct "reconnect the drive"
    /// state, NOT first-run onboarding (the app would otherwise fall back to onboarding when it finds no
    /// bottle on the missing volume). Cheap: a couple of stats, fast even when the volume is absent.
    public var bottlesDisconnected: Bool { paths.bottlesRelocated && !paths.bottlesRootReachable }

    // MARK: - DXMT (graphics backend for manual games)

    /// The DXMT runtime (its module dir) is configured — enables the DXMT graphics backend for manual
    /// (non-Steam) games.
    public var dxmtReady: Bool { backendSettings.config.dxmtLibDirPath != nil }

    /// The DXVK runtime (its module dir) is configured — enables the DXVK backend, incl. the Automatic DX9
    /// path (a DX9 game routed to DXVK needs this, else `play` surfaces `backendNotConfigured`).
    public var dxvkReady: Bool { backendSettings.config.dxvkLibDirPath != nil }

    // MARK: - Guided setup (the onboarding "Set up" chain)

    /// True while any part of the guided setup is running (a Wine/DXMT/DXVK runtime download, or the
    /// Steam-bottle setUp) — drives the onboarding "Set up" step's spinner.
    public var setupBusy: Bool {
        runtime.isInstalling || dxmtRuntime.isInstalling || dxvkRuntime.isInstalling || steamBottleVM.busy
    }

    /// The full ordered onboarding setup, chained from a single "Set up" click: download the latest Wine
    /// runtime (if missing) → download the latest DXMT runtime (if missing) → set up the Steam bottle
    /// (download Steam → create the bottle → install the game-dependency component set, user-guided where a
    /// license is shown → warm up the client). GPTK is imported separately (its own onboarding step).
    public func runFullSetup() async {
        guard !isRunningFullSetup else { return }
        isRunningFullSetup = true
        defer { isRunningFullSetup = false }

        // 1. Wine — then apply the freshly-installed runtime to the backend config HERE, awaited, so the
        //    bottle VM has its wine binary before setUp. `installLatest` also adopts it via `onDefaultChanged`
        //    (a fire-and-forget Task), but we can't await that; applying it directly is deterministic (no poll)
        //    and idempotent with the Task. If the download failed, `wineReady` stays false — bail so the real
        //    error (`runtime.statusMessage`) surfaces instead of setUp masking it with "Set up Wine first."
        if !wineReady {
            await runtime.installLatest()
            if let wine = runtime.installed.first(where: { $0.name == runtime.defaultName }) {
                await backendSettings.applyDefaultWine(wine)
            }
            guard wineReady else { return }
        }
        // 2. DXMT runtime (best-effort — readies the future auto-backend; not a prerequisite for the bottle).
        //    Matched to the configured wine, so it must run AFTER the wine default is applied (step 1).
        if !dxmtReady {
            await dxmtRuntime.installLatest()
            // Apply the freshly-installed default HERE, awaited — `onDefaultChanged` is a fire-and-forget
            // Task, so without this `dxmtReady` can still read false right after setup returns and the
            // onboarding hint claims DXMT isn't installed on a run that just installed it (same reason
            // step 1 applies the wine default explicitly).
            if let lib = dxmtRuntime.installed.first(where: { $0.name == dxmtRuntime.defaultName })?.artifact {
                await backendSettings.applyDXMTLibDir(lib, name: dxmtRuntime.defaultName)
            }
        }
        // 2b. DXVK runtime (best-effort — readies the Automatic DirectX 9 path, which neither GPTK nor DXMT
        //     can serve; not a prerequisite for the bottle).
        if !dxvkReady {
            await dxvkRuntime.installLatest()
            if let lib = dxvkRuntime.installed.first(where: { $0.name == dxvkRuntime.defaultName })?.artifact {
                await backendSettings.applyDXVKLibDir(lib, name: dxvkRuntime.defaultName)
            }
        }
        // 3. The Steam bottle: download → create → components → user-guided Steam → warm-up + wrap.
        await steamBottleVM.setUp()
    }

    // MARK: - Steam-bottle Wine tools (Settings → General)

    /// Last result of a bottle-tool action (Retina toggle / winecfg / regedit), shown in Settings.
    public private(set) var bottleToolsMessage: String?
    public private(set) var bottleToolsBusy = false

    /// The wine binary games launch with (nil until Wine is configured).
    public var wineBinary: URL? { backendSettings.config.wineBinaryPath }

    /// Toggle macOS Retina/HiDPI ("High Resolution Mode") for the Steam bottle: persist the preference, then
    /// write the coupled `RetinaMode` + `LogPixels` (DPI companion) registry keys into the bottle's prefix.
    /// Takes effect on the next game launch.
    public func setSteamBottleRetina(_ on: Bool) async {
        guard let ctx = try? BottleResolver(paths: paths).steamTool(config: backendSettings.config) else {
            bottleToolsMessage = "Set up Wine first."; return
        }
        guard !bottleToolsBusy else { return }
        bottleToolsBusy = true; defer { bottleToolsBusy = false }
        backendSettings.config.retinaMode = on
        await backendSettings.save()
        // Retina is a prefix-wide registry pair — it needs a BOOTED prefix (`system.reg` present), NOT the
        // fully-downloaded Steam client. Gate on that so a booted-but-not-yet-warmed bottle still applies it,
        // and only claim it took effect when the write actually ran (the old `steamInstalled` gate silently
        // skipped the write yet still reported success).
        let booted = FileManager.default.fileExists(
            atPath: ctx.prefix.appendingPathComponent("system.reg").path)
        guard booted else {
            bottleToolsMessage = "Set up the Steam bottle first."
            return
        }
        do {
            try await wineTools.setRetinaMode(on, prefix: ctx.prefix, wine: ctx.wineBinary)
            bottleToolsMessage = "Retina mode \(on ? "on" : "off") — applies on next launch."
        } catch {
            bottleToolsMessage = "Couldn't update Retina mode: \((error as NSError).localizedDescription)"
        }
    }

    /// Open a Wine maintenance tool (winecfg / regedit / control) on the Steam bottle so the user can fix
    /// the prefix by hand. Routes through the shared `runWineTool` (single tool-launch path). The tool's own
    /// window IS the feedback — it deliberately posts NO status (the UI's status line lives in a different,
    /// Retina-preferences section, where an "Opened winecfg" toast just reads as misplaced).
    public func openWineTool(_ tool: String, arguments: [String] = []) async {
        guard let ctx = try? BottleResolver(paths: paths).steamTool(config: backendSettings.config) else { return }
        await orchestrator.runWineTool(tool, arguments: arguments, prefix: ctx.prefix, wine: ctx.wineBinary)
    }

    /// Build a per-game settings view model with the game's persisted config, keyed by appID.
    public func makeGameSettings(appID: Int) async -> GameSettingsViewModel {
        let state = await configStore.load()
        return GameSettingsViewModel(config: state.config(for: appID), configStore: configStore,
                                     gptkRuntimeName: state.backend.gptkRuntimeName)
    }

    /// A game's launch log (`<appID>.log`).
    public nonisolated func logURL(forAppID appID: Int) -> URL {
        paths.log(forAppID: appID)
    }
}
