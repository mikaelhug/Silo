import Foundation

/// Identity of a launched game across both kinds — the key for the per-launch graphics-fallback monitors.
/// A Steam game is identified by its appID; a manual (non-Steam) game by its stable id.
enum GameID: Hashable, Sendable {
    case steam(appID: Int)
    case manual(UUID)
}

/// The library: Steam games installed in the shared **Steam bottle** (a Wine prefix running a logged-in
/// Windows Steam client) — discovered from the bottle's `appmanifest_*.acf` and launched **co-resident**
/// with the Steam client (so Steamworks/DRM works) under GPTK/D3DMetal — plus user-added **manual**
/// non-Steam `.exe` games, which run in the same bottle prefix under GPTK without needing Steam. No
/// SteamCMD: the bottle's Steam is the downloader for Steam titles.
@MainActor
@Observable
public final class GameLibraryViewModel {
    public enum LoadState: Equatable { case idle, notReady, loaded, empty, error(String) }

    /// Games installed in the Steam bottle (parsed from its `appmanifest_*.acf`).
    public private(set) var games: [SteamApp] = []
    /// Non-Steam games the user added by hand (persisted in `config.json`; launched in the same bottle
    /// prefix under GPTK, without Steamworks).
    public private(set) var manualGames: [ManualGame] = []
    public private(set) var loadState: LoadState = .idle
    /// Steam games mid-launch, keyed by appID so only the launching card's button spins.
    public private(set) var busyGames: Set<Int> = []
    public private(set) var manualBusyIDs: Set<UUID> = []

    public var searchText: String = ""
    /// The most recent action result, shown in the library's status bar. Transient: it self-clears a few
    /// seconds after it's set (see `setStatus`), so a stale "Launched …" doesn't linger once the game's
    /// closed. The next action replaces it immediately (and resets the timer).
    public private(set) var statusMessage: String?
    /// The pending auto-dismiss of `statusMessage` — cancelled/replaced by the next `setStatus` so a stale
    /// timer can never wipe a newer message.
    private var statusDismissal: Task<Void, Never>?
    /// How long a status line stays before it self-clears. A transient confirmation, not a persistent
    /// banner. Overridable so tests assert the auto-dismiss without a real-time wait.
    var statusVisibleDuration: Duration = .seconds(5)

    private let bottle: SteamBottle
    private let discovery: DiscoveryEngine
    private let orchestrator: LaunchOrchestrator
    private let configStore: ConfigStore
    private let paths: AppPaths
    private var backend: BackendConfig
    /// The owner of the Steam bottle's live client (shared with the settings pane).
    private let session: SteamClientSession
    /// Boots the per-game isolated bottles that manual (non-Steam) games run in.
    private let provisioner: WinePrefixProvisioner
    /// Per-launch watchers that surface a silent backend→wined3d graphics fallback, keyed by `GameID`. Silo
    /// does NOT track launched games' PIDs (it launches them detached and lets them — and Steam — outlive the
    /// app, like CrossOver); this is the only per-launch state it keeps, and each monitor self-drops after it
    /// fires (or is superseded by a relaunch of the same game).
    private var monitors: [GameID: GraphicsFallbackMonitor] = [:]

    public init(
        bottle: SteamBottle,
        discovery: DiscoveryEngine,
        orchestrator: LaunchOrchestrator,
        configStore: ConfigStore,
        paths: AppPaths,
        backend: BackendConfig,
        session: SteamClientSession,
        provisioner: WinePrefixProvisioner
    ) {
        self.bottle = bottle
        self.discovery = discovery
        self.orchestrator = orchestrator
        self.configStore = configStore
        self.paths = paths
        self.backend = backend
        self.session = session
        self.provisioner = provisioner
    }

    /// Cancel any live graphics monitors so they can't outlive the VM (a process-lifetime singleton, so this
    /// normally never fires). `isolated` to touch `@MainActor` state.
    isolated deinit { monitors.values.forEach { $0.stop() } }

    public func updateBackend(_ backend: BackendConfig) { self.backend = backend }

    /// True while a bottles-location move is in progress (AppEnvironment wires this to `bottles.busy`).
    /// Launches are refused then — the move copies the prefixes off-volume and deletes the originals, so
    /// launching into the old root would orphan the process onto deleted files and corrupt the copy.
    var isRelocating: () -> Bool = { false }
    /// True while an inline self-update is downloading/installing (AppEnvironment wires this to
    /// `updates.isInstalling`). The update ends in `exit(0)` with no teardown, so a game launched during it
    /// would be orphaned — refuse launches for the duration.
    var isUpdating: () -> Bool = { false }

    /// Refuse a launch when the bottles are unavailable — a move in progress, a relocated drive unplugged
    /// (launching into an unmounted prefix would silently fail, or worse write to a phantom path), or an
    /// app self-update in flight (it relaunches Silo). Sets the status and returns true if refused.
    private func launchBlockedByBottles() -> Bool {
        if isRelocating() {
            setStatus("Silo is moving your bottles — try again shortly.")
            return true
        }
        if isUpdating() {
            setStatus("Installing an update — Silo will relaunch shortly.")
            return true
        }
        if paths.bottlesRelocated, !paths.bottlesRootReachable {
            setStatus("Bottles drive not connected.")
            return true
        }
        return false
    }

    /// Whether a launch is currently in flight — a Play that has claimed a bottle but not yet spawned. Feeds
    /// the relocation/update gate so a move started in that window can't copy/delete the prefix out from under
    /// an arriving game. Games that are actually RUNNING are detected PID-free by `WineServerProbe` (a live
    /// wineserver on the bottle), NOT tracked here — Silo launches detached and lets them outlive the app.
    public var launchInFlight: Bool { !busyGames.isEmpty || !manualBusyIDs.isEmpty }

    public var canLaunch: Bool { backend.isWineConfigured }
    /// The Steam bottle has its Steam client installed.
    public var steamReady: Bool { steamInstalled }

    /// Whether the Steam bottle has a Windows Steam client installed. Cached (probed OFF the main actor by
    /// `refreshSteamInstalled`) because `bottlesRoot` can live on a slow or disconnected external volume,
    /// and `steamReady` gates SwiftUI body evaluation — a blocking `fileExists` there can stall the UI for
    /// seconds. Refreshed by every `load()` and after the bottle's Steam install.
    public private(set) var steamInstalled = false

    /// Re-probe whether the bottle has a WARMED Steam client (off the main actor), updating the cache. Keys
    /// on `hasWarmedClient` (steamui.dll + a CEF webhelper), NOT the ~2 MB bootstrapper — so a failed
    /// first-run warm-up can't read as "ready" and let onboarding finish over a non-functional bottle.
    public func refreshSteamInstalled() async {
        let paths = self.paths
        steamInstalled = await Task.detached { SteamBottle.hasWarmedClient(paths: paths) }.value
    }

    /// Search filter over the installed Steam games (already name-sorted by `DiscoveryEngine`).
    public var filtered: [SteamApp] {
        searchText.isEmpty ? games
            : games.filter { $0.name.localizedCaseInsensitiveContains(searchText) }
    }

    /// Search filter over the manual (non-Steam) games (kept name-sorted).
    public var filteredManual: [ManualGame] {
        searchText.isEmpty ? manualGames
            : manualGames.filter { $0.name.localizedCaseInsensitiveContains(searchText) }
    }

    public func isBusy(_ game: SteamApp) -> Bool { busyGames.contains(game.appID) }
    public func isBusy(_ game: ManualGame) -> Bool { manualBusyIDs.contains(game.id) }

    /// The graphics-monitor key for a Steam game.
    private func gameID(_ game: SteamApp) -> GameID { .steam(appID: game.appID) }

    public func sizeString(_ game: SteamApp) -> String? {
        guard game.sizeOnDisk > 0 else { return nil }
        return ByteCountFormatter.string(fromByteCount: game.sizeOnDisk, countStyle: .file)
    }

    /// Show a transient status line, then auto-clear it after `statusVisibleDuration`. Each call cancels the
    /// previous message's dismissal, so a fresh status resets the timer and a stale timer can never clear a
    /// newer message. Passing nil clears immediately. `sticky`: a "…in progress" message, replaced by
    /// whatever reports the outcome rather than by a timer — a slow Steam start can outlast any fixed duration.
    func setStatus(_ message: String?, sticky: Bool = false) {
        statusDismissal?.cancel()
        statusMessage = message
        guard message != nil, !sticky else { statusDismissal = nil; return }
        let duration = statusVisibleDuration
        statusDismissal = Task { [weak self] in
            try? await Task.sleep(for: duration)
            guard !Task.isCancelled else { return }   // superseded by a newer status → leave it be
            self?.statusMessage = nil
            self?.statusDismissal = nil
        }
    }

    // MARK: - Library

    /// Re-scan the Steam bottle for installed games, plus the persisted manual games.
    public func load() async {
        await refreshSteamInstalled()
        manualGames = sortedManual(await configStore.load().manualGames)
        // Manual games also live in a bottle, so the library still gates on the Steam bottle existing
        // (notReady drives the onboarding until Steam is set up).
        guard steamReady else { loadState = .notReady; return }
        var failure: String?
        do {
            games = try await discovery.discoverGames(steamRoot: paths.steamBottleClientDir,
                                                     bottlePrefix: paths.steamBottle)
                .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
        } catch DiscoveryEngine.DiscoveryError.steamDirNotFound {
            games = []   // Steam installed but no library yet — drives onboarding, not alarms.
        } catch DiscoveryEngine.DiscoveryError.libraryUnreadable(let url) {
            games = []; failure = "Couldn't read the Steam library — \(url.path) isn't readable."
        } catch {
            games = []; failure = "Couldn't read the Steam library: \((error as NSError).localizedDescription)"
        }
        if let failure {
            // The library couldn't be READ (permissions/IO). With nothing else to show that's the load's
            // error state; if manual games exist, keep the library up and surface the failure as a status.
            guard !manualGames.isEmpty else { loadState = .error(failure); return }
            setStatus(failure)
        }
        loadState = (games.isEmpty && manualGames.isEmpty) ? .empty : .loaded
    }

    private func sortedManual(_ list: [ManualGame]) -> [ManualGame] {
        list.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    public func refresh() async { await load() }

    // MARK: - Install / uninstall (routed through the shared Steam client)

    /// Open the bottle's Steam so the user can browse + install games.
    public func openSteam() async {
        if launchBlockedByBottles() { return }
        // Always say what the click did: silently, a click on a slow start (or on a Steam already up) can't
        // be told from a missed one. The toolbar spinner (`isSteamLaunching`) is the same signal at the button.
        if session.isRunning {
            setStatus("Steam is already open.")
            try? await session.sendURL("steam://open/main")   // bring its window to the front
            return
        }
        setStatus("Starting Steam…", sticky: true)
        if await session.ensureRunning() {
            setStatus("Steam is open.")
        } else {
            setStatus("Couldn't start Steam: \(session.launchError ?? "unknown error")")
        }
    }

    /// Whether the bottle's Steam is being brought up — the Library's Steam button shows a spinner (and
    /// ignores further clicks) meanwhile. A Play that starts the client counts too: it's the same wait.
    public var isSteamLaunching: Bool { session.isLaunching }

    /// Ask the bottle's Steam to uninstall the game, then refresh. (Steam itself declines to uninstall a
    /// title that's running, so no separate guard is needed now that Silo doesn't track game PIDs.)
    public func uninstall(_ game: SteamApp) async {
        do {
            try await session.sendURL("steam://uninstall/\(game.appID)")
            setStatus("Told Steam to uninstall \(game.name).")
        } catch { setStatus("Couldn't reach Steam: \((error as NSError).localizedDescription)") }
    }

    // MARK: - Launch (co-resident in the bottle)

    /// Launch a game co-resident in the Steam bottle, with the Steam client up so Steamworks works. Routes
    /// prefix + runtime through `BottleResolver`.
    public func play(_ game: SteamApp) async {
        // No-op if it's already mid-launch (its button spins) or already running.
        guard backend.isWineConfigured, !busyGames.contains(game.appID) else { return }
        if launchBlockedByBottles() { return }
        busyGames.insert(game.appID); defer { busyGames.remove(game.appID) }
        let config = await configStore.load().config(for: game.appID)
        let cfg = backend
        let dxmtConfigured = backend.libDir(for: .dxmt) != nil
        let dxvkConfigured = backend.libDir(for: .dxvk) != nil
        let choice = config.graphics
        // Resolve the exe ONCE off-main (the install-dir scan can be a large walk), read its bitness, and
        // build the game's `D3DProfile` — the single signal BOTH the forward choice and the reactive ladder
        // use, so they can't disagree. The SAME exe is handed to `launchInBottle` (so the decision and the
        // launch can't disagree either). The profile scan is skipped for an explicit pin (nothing reads it).
        let (exe, is32, profile): (URL?, Bool, D3DProfile) = await Task.detached { [orchestrator] in
            let exe = orchestrator.resolvedExecutable(app: game, config: config)
            let is32 = exe.map { WindowsExecutable.is32Bit($0) } ?? false
            // Scanned for EVERY launch, not just Automatic: an explicit pin ignores it for routing, but the
            // fallback message still needs it to avoid steering a pinned game to a backend that can't help
            // (e.g. suggesting DXMT for a D3D12 title). Bounded + off-main, so it's noise next to a launch.
            let profile = exe.map { D3DProfile.scan(executable: $0) } ?? D3DProfile()
            return (exe, is32, profile)
        }.value
        // A learned hint only counts if it was learned under the CURRENT GPTK runtime — a GPTK upgrade may
        // fix the title, so a stale hint is dropped (passed as nil) and GPTK is re-probed. A hint pointing at
        // a backend whose runtime is GONE (the user removed DXMT/DXVK in Settings) is dropped too — otherwise
        // Automatic would keep routing to a missing runtime and fail every launch with "…isn't installed"
        // even though another backend could serve the game. Dropping it degrades to the normal forward
        // choice; if that backend also can't drive the game, the reactive path re-learns an installed one.
        var learned = config.learnedUnderRuntime == cfg.gptkRuntimeName ? config.learnedBackend : nil
        if let hint = learned, cfg.libDir(for: hint) == nil { learned = nil }
        let chosen = BackendChooser.choose(choice, is32Bit: is32, profile: profile, learned: learned)
        if let refusal = Self.bitnessRefusal(
            name: game.name, choice: choice, chosen: chosen, is32: is32,
            dxmtConfigured: dxmtConfigured, dxmtSupports32Bit: cfg.dxmtSupports32Bit,
            dxvkConfigured: dxvkConfigured, dxvkSupports32Bit: cfg.dxvkSupports32Bit) {
            setStatus(refusal)
            return
        }
        do {
            // Resolve the bottle prefix + prepared runtime for the chosen backend (off-main). An unconfigured
            // DXMT throws here (before Steam is brought up), surfaced via `resolveMessage`.
            let context = try await Task.detached { [paths] in
                try BottleResolver(paths: paths).steam(backend: chosen, config: cfg)
            }.value
            // Steamworks IPC is prefix-scoped: the client must be up + logged in first. If it can't start,
            // surface why rather than launching against a dead Steam (which fails SteamAPI_Init silently).
            // Say so while it comes up: a cold start takes tens of seconds, and an empty status bar reads as
            // "Silo is doing nothing". Every path below replaces this message with the outcome.
            if !session.isRunning || session.isLaunching {
                setStatus("Starting Steam for \(game.name)…", sticky: true)
            } else if !session.isSignedIn {
                // Up but not (yet) signed in: Play may wait briefly for the sign-in to land (it never refuses).
                setStatus("Waiting for Steam to finish signing in…", sticky: true)
            }
            guard await session.ensureReadyForGame() else {
                let why = session.launchError.map { ": \($0)" } ?? ""
                setStatus("\(game.name) needs Steam, which couldn't start\(why).")
                return
            }
            // PERSIST the virtual-desktop decision before launching. Deriving it from the previous log
            // alone oscillates: a wrapped launch runs the game under `explorer /desktop=`, whose child's
            // output never reaches Silo's log, so the next launch sees no failure, runs UNWRAPPED, and fails
            // again. Once the failure has been seen, the flag is the memory.
            let logURL = paths.log(forAppID: game.appID)
            var launchConfig = config
            if !launchConfig.needsVirtualDesktop {
                let previous = LaunchPlan.lastLaunchSection(
                    of: (try? String(contentsOf: logURL, encoding: .utf8)) ?? "")
                if GraphicsFallback.requestedUnavailableDisplayMode(previous) {
                    launchConfig.needsVirtualDesktop = true
                    _ = try? await configStore.updateGame(appID: game.appID) { $0.needsVirtualDesktop = true }
                }
            }
            try await orchestrator.launchInBottle(
                app: game, config: launchConfig, backend: backend, graphics: chosen,
                wine: context.wineBinary, prefix: context.prefix,
                logURL: logURL,
                gameExe: exe,
                // Resolved HERE because this is the main actor: `NSScreen` can't be reached from the
                // orchestrator (a nonisolated struct), and `makePlan` stays pure by taking the string.
                desktopGeometry: DesktopGeometry.mainScreen(),
                profile: profile)
            do {
                _ = try await configStore.updateGame(appID: game.appID) { $0.lastPlayed = Date() }
                setStatus("Launched \(game.name).")
            } catch {
                // The game IS running, but config.json is unwritable — say so (settings won't stick either).
                setStatus("Launched \(game.name) — play date not saved.")
            }
            // Automatic learns a reactive reroute: an AUTO game the chosen Metal backend can't drive gets
            // remembered as the next backend (GPTK → DXMT → DXVK) for next time. Eligible for a GPTK or DXMT
            // launch (DXVK is the terminal fallback — never re-learned). Eligibility is RE-checked with fresh
            // state when the failure fires (see `watchGraphics`), so a pin/uninstall can't clobber the user.
            // Last, so a detected fallback overrides the "Launched" status.
            let learnAppID = config.graphics == .auto && (chosen == .gptk || chosen == .dxmt) ? game.appID : nil
            watchGraphics(gameID(game), log: paths.log(forAppID: game.appID), name: game.name,
                          backend: chosen, profile: profile, autoLearnAppID: learnAppID)
        } catch {
            setStatus("\(game.name): \(Self.resolveMessage(error))")
        }
    }

    /// Open `winecfg` for the Steam bottle prefix (prefix-wide, so not per-game).
    public func openWinecfg() async { await openSteamBottleTool("winecfg") }

    /// Open Wine's Game Controllers panel (`control joy.cpl`) for the Steam bottle: see which pads wine
    /// detects, test buttons/axes, and disable one a game mis-reads (prefix-wide, so not per-game).
    public func openGameControllers() async { await openSteamBottleTool("control", arguments: ["joy.cpl"]) }

    private func openSteamBottleTool(_ tool: String, arguments: [String] = []) async {
        guard let ctx = try? BottleResolver(paths: paths).steamTool(config: backend) else {
            setStatus("No Wine configured."); return
        }
        await orchestrator.runWineTool(tool, arguments: arguments, prefix: ctx.prefix, wine: ctx.wineBinary)
    }

    // MARK: - Manual (non-Steam) games — each in its OWN isolated bottle (paths.manualBottle(id))

    /// Boot a manual game's private bottle (idempotent — fast once booted). Returns whether it's ready.
    @discardableResult
    public func ensureManualBottle(_ id: UUID) async -> Bool {
        // The choke point for all manual-bottle provisioning (add/install/winecfg/play). Refuse while bottles
        // are moving or the drive is unplugged — provisioning writes into a prefix under `bottlesRoot`.
        if launchBlockedByBottles() { return false }
        guard let wine = backend.wineBinaryPath else { setStatus("Set up Wine first."); return false }
        do {
            try await provisioner.provision(prefix: paths.manualBottle(id), wine: wine)
            return true
        } catch {
            setStatus("Couldn't set up the game's bottle: \(Self.resolveMessage(error))")
            return false
        }
    }

    /// Delete a draft bottle that was provisioned but never added to the library (Add sheet cancel).
    public func discardManualBottle(_ id: UUID) async {
        if await !deleteBottle(id) {
            setStatus("Couldn't remove the bottle. Delete it in Finder: \(paths.manualBottle(id).path)")
        }
    }

    /// Run an installer `.exe` in a specific game's bottle (detached) so it installs into THAT bottle's
    /// `drive_c`. The bottle is booted first if needed. The user then picks the installed game `.exe`.
    public func runInstaller(_ installer: URL, forBottle id: UUID) async {
        if launchBlockedByBottles() { return }
        guard await ensureManualBottle(id) else { return }
        do {
            _ = try await orchestrator.runInstaller(
                exe: installer, backend: backend, prefix: paths.manualBottle(id), logURL: paths.manualLog(id))
            // `runInstaller` blocks until the installer window closes, so we're here once setup is done.
            setStatus("Installer finished.")
        } catch { setStatus("Couldn't run the installer: \(Self.resolveMessage(error))") }
    }

    /// The launchable shortcuts an installer wrote into a manual bottle (off-main FS scan). Empty until the
    /// user finishes the installer's wizard — it runs detached, so nothing exists the instant `runInstaller`
    /// returns. Powers the post-install "add these games" picker so an entry inherits the installer's own
    /// correct target + args + working dir instead of the user guessing an `.exe`.
    public func installedShortcuts(inBottle id: UUID) async -> [DiscoveredShortcut] {
        let prefix = paths.manualBottle(id)
        return await Task.detached { BottleShortcuts.discover(inBottle: prefix) }.value
    }

    /// Add a non-Steam game pointing at an absolute `.exe`, provisioning its bottle. `bottleID` defaults to
    /// the game's own `id` (a portable game owns its bottle 1:1); pass a shared `bottleID` when several games
    /// come from ONE installer so they co-reside in that install's prefix. Pass the pre-Add installer's draft
    /// `id` as `bottleID` so the game adopts the already-booted bottle. `workingDirectory`/`customArgs` come
    /// from an installer shortcut when inferred. Name defaults to the exe's filename.
    @discardableResult
    public func addManualGame(
        id: UUID = UUID(), bottleID: UUID? = nil, name: String, executable: URL,
        workingDirectory: URL? = nil, graphics: GraphicsChoice = .auto, customArgs: [String] = []
    ) async -> ManualGame? {
        let bottle = bottleID ?? id
        guard await ensureManualBottle(bottle) else { return nil }
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let finalName = trimmed.isEmpty ? executable.deletingPathExtension().lastPathComponent : trimmed
        let game = ManualGame(
            id: id, bottleID: bottle, name: finalName, executablePath: executable,
            workingDirectory: workingDirectory, graphics: graphics, customArgs: customArgs)
        do {
            _ = try await configStore.saveManualGame(game)
            manualGames = sortedManual(manualGames + [game])
            if loadState == .empty { loadState = .loaded }
            setStatus("Added \(finalName).")
            return game
        } catch {
            setStatus("Couldn't add game: \((error as NSError).localizedDescription)")
            return nil
        }
    }

    /// Persist edits to a manual game (rename, change exe, launch options, perf flags).
    public func updateManual(_ game: ManualGame) async {
        do {
            _ = try await configStore.saveManualGame(game)
            manualGames = sortedManual(manualGames.filter { $0.id != game.id } + [game])
        } catch { setStatus("Couldn't save: \((error as NSError).localizedDescription)") }
    }

    /// Remove a manual game from the library AND delete its isolated bottle. A portable game's original
    /// files on disk (outside the bottle) are left untouched. Refuses while the game's bottle is live (a live
    /// wineserver ⇒ the game is running; deleting the prefix under it would corrupt/orphan it).
    public func removeManual(_ game: ManualGame) async {
        guard !WineServerProbe.isLive(prefix: paths.manualBottle(game.bottleID)) else {
            setStatus("\(game.name) is running — quit it first.")
            return
        }
        _ = try? await configStore.removeManualGame(id: game.id)
        manualGames.removeAll { $0.id == game.id }
        if games.isEmpty && manualGames.isEmpty { loadState = .empty }
        // Ref-counted: entries installed together share a bottle — only delete the prefix when this was the
        // last entry using it. A portable game's original files (outside the bottle) are never touched.
        if manualGames.contains(where: { $0.bottleID == game.bottleID }) {
            setStatus("Removed \(game.name).")
        } else if await deleteBottle(game.bottleID) {
            setStatus("Removed \(game.name).")
        } else {
            setStatus("Removed \(game.name), but couldn't delete its bottle — remove it in Finder: "
                      + paths.manualBottle(game.bottleID).path)
        }
    }

    /// Launch a manual game in its OWN bottle under its resolved backend (Automatic / GPTK / DXMT; no Steam
    /// needed). Resolves the `graphics` choice with `BackendChooser` exactly like `play` does for Steam games
    /// (32-bit → DXMT, else GPTK), boots the bottle, then routes through `BottleResolver` so the game runs on
    /// the right runtime — GPTK in place, or DXMT's cloned+overlaid variant. The clone/overlay runs off-main.
    public func playManual(_ game: ManualGame) async {
        guard backend.isWineConfigured, !manualBusyIDs.contains(game.id) else { return }
        if launchBlockedByBottles() { return }
        manualBusyIDs.insert(game.id); defer { manualBusyIDs.remove(game.id) }
        let cfg = backend
        // Read the exe's bitness off-main — a PE-header read on a possibly-slow/external volume must not block
        // the UI (mirrors `play`). Manual games carry no learned hint (that reactive machinery is Steam-only),
        // so Automatic here is the pure forward choice: 32-bit → DXMT, else GPTK.
        let choice = game.graphics
        let (is32, profile) = await Task.detached {
            // Scanned for every launch — a pin ignores it for routing, but the fallback message needs it.
            (WindowsExecutable.is32Bit(game.executablePath),
             D3DProfile.scan(executable: game.executablePath))
        }.value
        let dxmtConfigured = cfg.libDir(for: .dxmt) != nil
        let dxvkConfigured = cfg.libDir(for: .dxvk) != nil
        let chosen = BackendChooser.choose(choice, is32Bit: is32, profile: profile)
        if let refusal = Self.bitnessRefusal(
            name: game.name, choice: choice, chosen: chosen, is32: is32,
            dxmtConfigured: dxmtConfigured, dxmtSupports32Bit: cfg.dxmtSupports32Bit,
            dxvkConfigured: dxvkConfigured, dxvkSupports32Bit: cfg.dxvkSupports32Bit) {
            setStatus(refusal)
            return
        }
        guard await ensureManualBottle(game.bottleID) else { return }
        let context: LaunchContext
        do {
            context = try await Task.detached { [paths] in
                try BottleResolver(paths: paths).manual(game, backend: chosen, config: cfg)
            }.value
        } catch {
            setStatus("\(game.name): \(Self.resolveMessage(error))")
            return
        }
        do {
            // The resolved runtime is the chosen backend's variant; feed it to the orchestrator as the launch wine.
            try await orchestrator.launchManualGame(
                game, backend: backend, graphics: context.graphics,
                wine: context.wineBinary, prefix: context.prefix, logURL: paths.manualLog(game.id),
                desktopGeometry: DesktopGeometry.mainScreen(), profile: profile)
            do {
                _ = try await configStore.updateManualGame(id: game.id) { $0.lastPlayed = Date() }
                setStatus("Launched \(game.name).")
            } catch {
                // The game IS running, but config.json is unwritable — say so (settings won't stick either).
                setStatus("Launched \(game.name) — play date not saved.")
            }
            // Watch the ACTUALLY-chosen backend engage; manual games never auto-learn (no reactive reroute) —
            // an Automatic manual game GPTK can't drive surfaces the honest "switch to X" fallback message,
            // steered by the same profile the forward choice used.
            watchGraphics(.manual(game.id), log: paths.manualLog(game.id),
                          name: game.name, backend: chosen, profile: profile)
        } catch {
            setStatus("\(game.name): \(Self.resolveMessage(error))")
        }
    }

    /// Human-readable, actionable text for the errors the launch/provision paths throw. (Steam-client
    /// startup failures don't reach here — `SteamClientSession.launchError` surfaces those.) Falls back
    /// to the system description for anything unmapped.
    static func resolveMessage(_ error: Error) -> String {
        switch error {
        case BottleResolver.ResolveError.backendNotConfigured(let graphics):
            "\(graphics.displayName) runtime isn't installed — set it up in Settings first."
        case BottleResolver.ResolveError.wineNotConfigured,
             LaunchOrchestrator.LaunchError.wineNotConfigured,
             WinePrefixProvisioner.ProvisionError.wineNotConfigured:
            "No Wine configured."
        case LaunchOrchestrator.LaunchError.executableNotFound(let url):
            "couldn't find the game's program in \(url.path) — choose the correct .exe in the game's settings."
        case LaunchOrchestrator.LaunchError.unsupported32BitOnGPTK:
            // Backstop: the UI refuses 32-bit-on-GPTK earlier with a richer, DXMT-steering message
            // (unsupported32BitMessage); this covers any launch path that reaches the orchestrator directly.
            "this is a 32-bit game — GPTK / D3DMetal is 64-bit-only. Use DXMT (Settings → DXMT)."
        case WinePrefixProvisioner.ProvisionError.winebootFailed:
            "couldn't initialize the game's Wine bottle — check your Wine setup in Settings."
        case RuntimeVariants.VariantError.cloneFailed:
            "couldn't prepare the DXMT runtime — you may be low on disk space."
        case GraphicsLinker.LinkError.sourceMissing:
            "the graphics runtime is incomplete — re-download it in Settings."
        default:
            (error as NSError).localizedDescription
        }
    }

    // MARK: - Desktop shortcuts

    /// Create a Desktop shortcut for a Steam game (default location: the Desktop). The shortcut is a small
    /// `.app` that opens a `silo://play/steam/<appID>` deep link — so clicking it plays the game through Silo
    /// with the co-resident Steam client and the game's Automatic/chosen backend, resolved fresh each time.
    /// Returns the bundle URL (for the caller to stamp an icon + reveal in Finder), or nil with the failure in
    /// the status bar.
    @discardableResult
    public func makeShortcut(for game: SteamApp, into directory: URL? = nil) async -> URL? {
        await writeShortcut(name: game.name, link: .playSteam(appID: game.appID), into: directory)
    }

    /// Create a Desktop shortcut for a manual (non-Steam) game — a `.app` opening `silo://play/manual/<id>`,
    /// which plays it through Silo under its chosen backend, in its own isolated bottle.
    @discardableResult
    public func makeShortcut(for game: ManualGame, into directory: URL? = nil) async -> URL? {
        await writeShortcut(name: game.name, link: .playManual(id: game.id), into: directory)
    }

    /// Shared writer: build the shortcut `.app` off the main actor (small FS I/O) and set a status. Creating a
    /// shortcut touches only the destination folder (never a bottle or Wine), so it's allowed anytime — even
    /// before setup; a click before setup just lands on onboarding, exactly as pressing Play would.
    private func writeShortcut(name: String, link: SiloDeepLink, into directory: URL?) async -> URL? {
        guard let dir = directory
            ?? FileManager.default.urls(for: .desktopDirectory, in: .userDomainMask).first else {
            setStatus("Couldn't find your Desktop folder."); return nil
        }
        do {
            let app = try await Task.detached { try GameShortcut(name: name, link: link).write(into: dir) }.value
            setStatus("Created a Desktop shortcut for \(name).")
            return app
        } catch GameShortcut.ShortcutError.destinationOccupied(let filename) {
            // Something the user owns already has that name — never silently delete it.
            setStatus("Couldn't create the shortcut — “\(filename)” already exists there. Rename or remove it first.")
            return nil
        } catch {
            setStatus("Couldn't create the shortcut: \((error as NSError).localizedDescription)")
            return nil
        }
    }

    /// Open `winecfg` for a manual game's OWN bottle (Windows version, libraries — isolated per game).
    public func openManualWinecfg(_ game: ManualGame) async { await openManualBottleTool(game, "winecfg") }

    /// Open Wine's Game Controllers panel (`control joy.cpl`) in a manual game's OWN bottle — its only way
    /// to reach it, since each manual game has an isolated prefix.
    public func openManualGameControllers(_ game: ManualGame) async {
        await openManualBottleTool(game, "control", arguments: ["joy.cpl"])
    }

    private func openManualBottleTool(_ game: ManualGame, _ tool: String, arguments: [String] = []) async {
        guard await ensureManualBottle(game.id) else { return }
        guard let ctx = try? BottleResolver(paths: paths).manualTool(game.id, config: backend) else {
            setStatus("No Wine configured."); return
        }
        await orchestrator.runWineTool(tool, arguments: arguments, prefix: ctx.prefix, wine: ctx.wineBinary)
    }

    /// Remove a manual game's bottle directory off the main actor (it can be large once a game is
    /// installed). Returns whether the bottle is gone — an already-absent dir counts as success (the Add
    /// sheet can cancel before its draft bottle ever provisioned).
    private func deleteBottle(_ id: UUID) async -> Bool {
        let url = paths.manualBottle(id)
        return await Task.detached(priority: .utility) {
            do { try FileManager.default.removeItem(at: url) } catch {
                let nsError = error as NSError
                return nsError.domain == NSCocoaErrorDomain && nsError.code == NSFileNoSuchFileError
            }
            return true
        }.value
    }

    /// Watch a launched game's log; surface an actionable status if its backend never engaged (the log shows
    /// wine's own wined3d driving d3d1x, which for the titles this happens to then fails to create a device).
    /// For an `.auto` Steam game under GPTK (`autoLearnAppID` set) Silo REROUTES: it persists `.dxmt` so the
    /// next launch uses it. Nothing happens until a failure fires, so the failure-only work (reading the exe's
    /// imports, a fresh config read) is deferred to `handleGraphicsFallback` rather than done on every launch.
    private func watchGraphics(_ id: GameID, log: URL, name: String, backend graphics: GraphicsBackend,
                               profile: D3DProfile, autoLearnAppID: Int? = nil) {
        monitors[id]?.stop()   // supersede any prior launch's monitor for the same game
        let monitor = GraphicsFallbackMonitor()
        monitors[id] = monitor
        monitor.start(url: log, backend: graphics) { [weak self] in
            guard let self else { return }
            self.monitors[id] = nil          // fires at most once, then drops itself
            Task { @MainActor in
                await self.handleGraphicsFallback(
                    name: name, backend: graphics, profile: profile, autoLearnAppID: autoLearnAppID)
            }
        }
    }

    /// React to a detected backend non-engagement. Uses the SAME `D3DProfile` the forward choice was made
    /// from (scanned once at launch), so the ladder can't contradict the initial routing — and no file I/O
    /// happens on this path at all. An `.auto` Steam game whose failed backend has an INSTALLED alternative
    /// that could help is REROUTED (`learn`) along GPTK → DXMT → DXVK; everything else (a pin, a manual game,
    /// or no installed alternative) gets an honest message.
    private func handleGraphicsFallback(
        name: String, backend graphics: GraphicsBackend, profile: D3DProfile, autoLearnAppID: Int?) async {
        // A DirectX 8 title runs on wine's own wined3d BY DESIGN (no backend translates d3d8, and wine's
        // builtin d3d8 sits directly on wined3d). wined3d announces its renderer for d3d8 too, which trips
        // the generic fallback signature — so for these games the "signal" is expected, correct behaviour.
        // Say nothing rather than claim graphics failed and drag the game through a reroute that can't help.
        guard !profile.isD3D8Only else { return }
        let alt = Self.fallbackAlternative(
            after: graphics,
            dxmtMightHelp: BackendChooser.dxmtMightHelp(profile: profile),
            dxvkMightHelp: BackendChooser.dxvkMightHelp(profile: profile))
        let altInstalled = alt.map { backend.libDir(for: $0) != nil } ?? false
        if let appID = autoLearnAppID, let alt, altInstalled {
            await learn(appID: appID, name: name, from: graphics, target: alt)
        } else {
            setStatus(Self.graphicsFallbackMessage(
                name: name, backend: graphics, alternative: alt, alternativeInstalled: altInstalled))
        }
    }

    /// Record a LEARNED reroute hint (not the user's `graphics`) for an `.auto` game the `from` backend
    /// couldn't drive, so the next launch uses `target` while `.auto` — and the settings UI — stay intact. The
    /// hint is stamped with the current GPTK runtime so a later GPTK upgrade re-probes GPTK from scratch.
    /// Re-reads current state first, so a backend the user pinned (or a `target` uninstalled) since launch is
    /// never clobbered, and the "will use X next launch" line is shown only if the write actually stuck.
    private func learn(appID: Int, name: String, from graphics: GraphicsBackend, target: GraphicsBackend) async {
        guard await configStore.load().config(for: appID).graphics == .auto, backend.libDir(for: target) != nil
        else {
            setStatus(Self.graphicsFallbackMessage(name: name, backend: graphics, alternative: target,
                alternativeInstalled: backend.libDir(for: target) != nil))
            return
        }
        let runtime = backend.gptkRuntimeName   // captured out of the @Sendable mutate closure
        do {
            _ = try await configStore.updateGame(appID: appID) {
                $0.learnedBackend = target
                $0.learnedUnderRuntime = runtime
            }
            setStatus("\(name): \(graphics.displayName) couldn't run this game — Silo will use \(target.badge) next launch.")
        } catch {   // persist failed — don't promise a switch that didn't stick
            setStatus("\(name): \(graphics.displayName) couldn't run this game. Set its graphics to \(target.badge).")
        }
    }

    /// The best alternative backend that could plausibly drive a game `graphics` failed on (ignoring whether
    /// it's installed — a message can tell the user to set it up). GPTK → DXMT (if it can translate) → DXVK
    /// (broadest); DXMT → DXVK; DXVK → nil (the last resort). Pure + table-tested.
    static func fallbackAlternative(
        after graphics: GraphicsBackend, dxmtMightHelp: Bool, dxvkMightHelp: Bool
    ) -> GraphicsBackend? {
        switch graphics {
        case .gptk: return dxmtMightHelp ? .dxmt : (dxvkMightHelp ? .dxvk : nil)
        case .dxmt: return dxvkMightHelp ? .dxvk : nil
        case .dxvk: return nil
        }
    }

    /// The user-facing message when a backend didn't engage. Pure + table-testable. Never claims a working
    /// "fallback". Steers to the best `alternative` that could translate this game (nil → no steer, e.g. a
    /// D3D12 title only GPTK can run, or DXVK — the last resort — failing), with install-aware text.
    static func graphicsFallbackMessage(
        name: String, backend: GraphicsBackend, alternative: GraphicsBackend?, alternativeInstalled: Bool
    ) -> String {
        let base = "\(name): \(backend.displayName) couldn't drive this game's graphics."
        guard let alt = alternative else { return base }
        let steer = alternativeInstalled
            ? "Switch this game's graphics to \(alt.badge) in its settings."
            : "Set up \(alt.badge) in Settings → \(alt.badge) first."
        return base + " " + steer
    }

    /// The refusal message if the resolved backend can't run this executable's bitness — a 32-bit game pinned
    /// to GPTK (64-bit-only), or one routed to a DXMT build with no i386 modules — else nil. Pure, and shared
    /// by `play` and `playManual` so their guards (and the "needs the 32-bit DXMT build" text) can't drift.
    private static func bitnessRefusal(
        name: String, choice: GraphicsChoice, chosen: GraphicsBackend,
        is32: Bool, dxmtConfigured: Bool, dxmtSupports32Bit: Bool,
        dxvkConfigured: Bool, dxvkSupports32Bit: Bool
    ) -> String? {
        // A 32-bit game under an EXPLICIT GPTK pin is a dead end (Apple ships no i386 D3DMetal); Automatic
        // routes 32-bit to DXMT/DXVK, so this is only reachable when the user pinned GPTK. Steer to DXMT.
        if choice == .gptk, is32 {
            return unsupported32BitMessage(name: name, dxmtAvailable: dxmtConfigured)
        }
        // A 32-bit game routed to DXMT needs the runtime's i386 modules; a 64-bit-only build would launch to a
        // silent black screen. (An unconfigured DXMT is caught later by the resolver's "install DXMT" message.)
        if is32, chosen == .dxmt, dxmtConfigured, !dxmtSupports32Bit {
            return "\(name) needs the 32-bit DXMT build — update DXMT in Settings."
        }
        // Likewise a 32-bit DirectX 9 game routes to DXVK and needs its i386 modules.
        if is32, chosen == .dxvk, dxvkConfigured, !dxvkSupports32Bit {
            return "\(name) needs the 32-bit DXVK build — update DXVK in Settings."
        }
        return nil
    }

    /// The message when a 32-bit (i386) game is refused under an explicit GPTK choice. GPTK / D3DMetal is
    /// 64-bit-only (Apple ships no 32-bit D3DMetal), so the game is steered to DXMT / Automatic. Pure.
    static func unsupported32BitMessage(name: String, dxmtAvailable: Bool) -> String {
        "\(name) is a 32-bit game — GPTK / D3DMetal is 64-bit-only and can't run it. "
            + dxmtSteer(dxmtAvailable: dxmtAvailable)
    }

    /// The DXMT-steering suffix shared by the graphics-fallback and 32-bit-refusal messages, adapting to
    /// DXMT readiness. Both Steam and manual games expose a per-game Graphics setting.
    private static func dxmtSteer(dxmtAvailable: Bool) -> String {
        dxmtAvailable
            ? "Switch this game's graphics to DXMT in its settings."
            : "Set up DXMT in Settings → DXMT first."
    }
}
