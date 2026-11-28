import Foundation

/// The **single owner of the live bottle Steam client** — the one process that must be up + logged in for
/// games to reach Steamworks (IPC is prefix-scoped). Both the Library (operational: open Steam / launch a
/// game co-resident) and the Steam-bottle settings pane (admin: first sign-in) drive Steam through THIS
/// object, so the client is launched once and tracked in one place. Previously the lifecycle lived in
/// `GameLibraryViewModel` while `SteamBottleViewModel` spawned its own untracked copy — two owners with no
/// shared PID, so settings-launch + a game-launch could start two clients.
@MainActor
@Observable
public final class SteamClientSession {
    private let bottle: SteamBottle
    private let orchestrator: LaunchOrchestrator
    private var wineBinary: URL?

    /// The in-flight bring-up, so concurrent callers coalesce onto ONE launch instead of each starting Steam.
    private var steamLaunch: Task<Void, Never>?
    /// Failsafe (seconds of Steam being IDLE) for the readiness wait so a missing signal can't hang a launch
    /// — NOT a fixed wait: it resolves as soon as `user.reg` shows readiness, and the countdown restarts
    /// whenever Steam visibly works (`SteamReadiness.lastActivity`), so a slow cold start or a self-update
    /// is waited out. Longer than the wineserver's ~30 s registry flush, so a client that finished signing
    /// in (and went quiet) still gets its values onto disk before the wait gives up. 0 disables it (tests).
    var readinessTimeout: Double = 35
    /// Hard ceiling (seconds) on the whole readiness wait, however busy Steam stays.
    var readinessCeiling: Double = 300
    /// Ceiling (seconds) on Play's extra wait for a running client to finish signing in — shorter, since a
    /// login screen can keep logging and the wait must never hold Play for long (it fails open).
    var signInCeiling: Double = 60
    /// How long (seconds) the web-helper repair waits for the bottle to go down before clearing the pid.
    var repairBottleDownTimeout: Double = 10
    /// The last launch failure message (for the UI), cleared on a successful launch.
    public private(set) var launchError: String?
    /// The real screen's pixel geometry the client's virtual desktop is sized to (see `launchSteamProcess`).
    /// Injectable so tests can pin a screen without a display.
    private let screenGeometry: @MainActor () -> String?

    public init(
        bottle: SteamBottle, orchestrator: LaunchOrchestrator,
        screenGeometry: @escaping @MainActor () -> String? = { DesktopGeometry.mainScreen() }
    ) {
        self.bottle = bottle
        self.orchestrator = orchestrator
        self.screenGeometry = screenGeometry
    }

    /// Defensive teardown: cancel any in-flight launch so it can't outlive the session (a process-lifetime
    /// singleton, so this normally never fires). It deliberately does NOT stop Steam — Silo leaves the client
    /// running when it quits, like CrossOver. `isolated` so it can touch `@MainActor` state.
    isolated deinit { steamLaunch?.cancel() }

    public func updateWine(_ url: URL?) { wineBinary = url }

    /// Whether the bottle's Steam client is up right now — detected PID-free, NOT a PID Silo tracks (Silo
    /// launches Steam detached and lets it outlive the app). Two independent signals must BOTH hold, because
    /// the registry pid alone can go stale: Steam records a non-zero `ActiveProcess` pid in the prefix, but a
    /// hard crash / `taskkill /F` (e.g. setup's warm-up force-quit) can't clear it — so a stale pid would read
    /// as "up" and make `ensureRunning` skip the relaunch, launching a game against a dead client (a silent
    /// `SteamAPI_Init` failure). So it's ANDed with `WineServerProbe`: no live wineserver for the prefix ⇒
    /// nothing in the bottle is running, stale pid or not. (The registry pid is Steam's *Windows* pid, in
    /// Wine's own namespace — not host-`kill`able — so the wineserver socket is the correct host-side liveness
    /// signal, the same one Silo already uses to gate bottle moves.) Residual narrow gap: a co-resident game
    /// keeping the wineserver alive after Steam itself died would still read as up — rare, and not cheaply
    /// detectable without a Windows-pid bridge.
    public var isRunning: Bool {
        SteamReadiness.isReady(prefix: bottle.prefix) && WineServerProbe.isLive(prefix: bottle.prefix)
    }

    /// Whether a bring-up is in flight — from the click until Steam is ready (or the launch failed). The
    /// Library's Steam button shows it as a spinner, so a click on a slow start never looks like it did nothing.
    public var isLaunching: Bool { steamLaunch != nil }

    /// Bring the bottle's Steam client up (idempotent + coalesced): a no-op if it's already running, joins
    /// an in-flight launch, else launches it (re-applying the steamwebhelper wrapper) and tracks the PID.
    /// Returns whether the client is running after the call. Concurrent callers (two quick Play clicks, or
    /// Play + "Launch Steam") coalesce onto ONE launch via `steamLaunch`.
    @discardableResult
    func ensureRunning() async -> Bool {
        // Join an in-flight launch FIRST — it owns the cold-start readiness wait (`startSteam` awaits
        // `awaitSteamReady`). Checking readiness before this would let a caller racing the readiness window
        // (Steam up, but its `ActiveProcess` pid not yet in `user.reg`) return early and launch a game whose
        // `SteamAPI_Init` then loses to Steam's own init — the failure the readiness gate exists to prevent.
        // A launch was CONFIRMED READY only if Steam is already registered (`isRunning`) — otherwise we skip a
        // redundant relaunch (Steam single-instances anyway) but still report whether the client came up.
        if let inFlight = steamLaunch { await inFlight.value; return launchError == nil }
        if isRunning { return true }
        let task = Task { @MainActor in await startSteam() }
        steamLaunch = task
        await task.value
        // Safe to clear unconditionally: while `steamLaunch` is non-nil every other caller joins it via the
        // `if let inFlight` branch above instead of starting a new launch, so no newer launch can have
        // replaced this slot by the time we resume here.
        steamLaunch = nil
        // The client is "up" if the launch didn't error (`startSteam` clears `launchError` on a successful
        // spawn) — not "readiness confirmed", which the failsafe timeout may pre-empt. The readiness WAIT
        // still happened inside `startSteam`, so a game launched next has given Steam its window to register.
        return launchError == nil
    }

    /// How recently Steam must have touched its files to count as still starting up / signing in (seconds).
    var signInActivityWindow: Double = 10

    /// Bring the client up, and while it is still SIGNING IN, wait for that too — a game started a moment
    /// too early finds no signed-in user in `SteamAPI_Init` and quits. Returns false only when the client
    /// couldn't be started (`launchError` says why).
    ///
    /// **Fails open, by design.** "Signed in" is inferred (`SteamReadiness.isSignedIn`: an `ActiveUser` next
    /// to the pid), and a gate in front of Play built on an inferred signal must never refuse — 0.4.5's
    /// guessed sign-in gate refused EVERY launch on installs that lacked its marker (a727ef2). So the wait
    /// only happens while Steam is visibly busy (just launched, or touched its files within
    /// `signInActivityWindow`); a settled client that shows no user (login screen, or a setup that never
    /// writes `ActiveUser`) launches the game at once, exactly as before, and a sign-in that never completes
    /// ends on the idle failsafe and launches anyway.
    func ensureReadyForGame() async -> Bool {
        let wasRunning = isRunning
        guard await ensureRunning() else { return false }
        guard readinessTimeout > 0, !SteamReadiness.isSignedIn(prefix: bottle.prefix) else { return true }
        if wasRunning, !steamRecentlyActive() { return true }
        await awaitSteamReady(until: SteamReadiness.isSignedIn, ceiling: signInCeiling)
        return true
    }

    /// Whether the bottle's Steam shows a signed-in user right now (`SteamReadiness.isSignedIn`).
    var isSignedIn: Bool { SteamReadiness.isSignedIn(prefix: bottle.prefix) }

    private func steamRecentlyActive() -> Bool {
        guard let last = SteamReadiness.lastActivity(steamDir: bottle.clientDirectory) else { return false }
        return Date().timeIntervalSince(last) < signInActivityWindow
    }

    /// Route a `steam://…` URL to the running client, bringing it up first. Throws if the client can't be
    /// reached (the caller surfaces a status message).
    func sendURL(_ url: String) async throws {
        await ensureRunning()
        try await bottle.sendURL(url, wine: wineBinary)
    }

    // MARK: - Warm-up (fold Steam's first-run self-update into setup)

    /// Phases of the one-time warm-up, surfaced to the UI so the user knows what the wait is.
    public enum WarmUpPhase: Sendable, Equatable {
        case downloading   // downloading the real client (steamui.dll + CEF)
        case finishing     // download committed + quiet; shutting Steam back down
    }

    /// Fold Steam's first-run self-update into setup so the user's FIRST real launch lands on the login
    /// screen — instead of the "failed to load steamui.dll" → black-window → login three-launch dance. A
    /// fresh `SteamSetup.exe /S` installs only the bootstrapper; the real client (steamui.dll + the
    /// CEF/steamwebhelper) is self-downloaded on first run. This launches Steam rootless in the BACKGROUND
    /// and waits for that download to COMMIT — not merely for the files to appear (Steam extracts them while
    /// still downloading, and shutting down then rolls the update back), but for Steam's own progress log to
    /// go quiet while the client is present — restarting Steam if it exits mid-way, then shuts it down so
    /// the caller can wrap the steamwebhelper against a settled CEF dir. Idempotent — a no-op once the client
    /// is present. Best-effort: never throws (a slow download just means setup took longer; re-running setup
    /// resumes). `onProgress` reports the phase.
    var warmUpPollInterval: Double = 2
    var warmUpTimeout: Double = 1200             // 20 min overall failsafe (best-effort)
    var warmUpMaxRelaunches = 3                  // resume attempts if Steam dies BEFORE committing
    var warmUpCefSettleSeconds: Double = 6       // CEF dir set unchanged this long ⇒ client finished creating them
    var warmUpBringUpTimeout: Double = 90        // cap on the post-download client bring-up
    var warmUpForceQuitSettle: Double = 2        // pause after force-quit for the wineserver to reap the procs

    func warmUpUpdate(onProgress: @escaping @MainActor (WarmUpPhase) -> Void) async {
        guard let wine = wineBinary, !bottle.isClientFullyDownloaded else { return }
        // setUp force-quit whatever the interactive installer auto-launched right before calling us; let the
        // shared wineserver reap those procs before our fresh launch attaches to it (else the launch can race
        // the msync bootstrap / a half-dead client). Mirrors the settle in `bringUpClientCef`; 0 in tests.
        try? await Task.sleep(for: .seconds(warmUpForceQuitSettle))
        onProgress(.downloading)
        bottle.resetLog()   // so `committed` reflects THIS run, not a stale marker from a prior setup
        var elapsed = 0.0
        var pid = try? await bottle.launchForUpdate(wine: wine)
        var relaunches = 0
        while elapsed < warmUpTimeout {
            try? await Task.sleep(for: .seconds(warmUpPollInterval))
            elapsed += warmUpPollInterval

            // COMMITTED: Steam's updater downloaded + installed + committed the client (logged "Update
            // complete"). Only now is it safe to shut Steam down — earlier interrupts a half-applied update
            // and Steam rolls it all back. This is the ONE reliable "done" signal (a single launch does the
            // whole download→install→commit; the files appear mid-download, so their presence alone lies).
            if bottle.isUpdateCommitted() && bottle.isClientFullyDownloaded {
                onProgress(.finishing)
                // The download is committed, but the client creates its runtime CEF dir (e.g. cef.win64 —
                // the one Steam's login UI actually uses) only on its FIRST full run, a beat AFTER the
                // update. Shutting down + wrapping now would miss it, so the webhelper Steam runs stays
                // UNWRAPPED → black login window on the user's first real launch (until a restart re-wraps).
                // Bring the client up once and wait for its CEF dirs to settle, so the caller's wrap covers
                // cef.win64.
                await bringUpClientCef(wine: wine)
                return
            }

            // Steam exited BEFORE committing (rare — a crash / interrupted download). Resume with a fresh
            // launch (bounded); let the wineserver settle first to avoid the msync bootstrap race.
            if pid == nil || !orchestrator.isRunning(pid: pid!) {
                guard relaunches < warmUpMaxRelaunches else { break }
                relaunches += 1
                try? await Task.sleep(for: .seconds(3))
                pid = try? await bottle.launchForUpdate(wine: wine)
            }
        }
        // Failsafe / exhausted — best-effort. Shut down whatever's running; a partial download resumes on the
        // next setup run (the guard sees the client isn't fully present).
        if let live = pid { await shutDown(pid: live, wine: wine) }
    }

    /// Gracefully shut the warm-up Steam down and wait (bounded) for it to actually exit, so the caller can
    /// safely rewrite the steamwebhelper afterward. Waits for BOTH the tracked pid AND Steam's live
    /// `ActiveProcess` pid to clear — the updater re-execs a client we didn't spawn, and a lingering client
    /// holds `cef.win64/steamwebhelper.exe` open, making the wrap's file-move fail (→ unwrapped webhelper →
    /// black login window). Force-terminates the tracked pid if it overstays.
    private func shutDown(pid: Int32, wine: URL) async {
        try? await bottle.shutdownSteam(wine: wine)
        var waited = 0.0
        while orchestrator.isRunning(pid: pid) || SteamReadiness.isReady(prefix: bottle.prefix), waited < 25 {
            try? await Task.sleep(for: .milliseconds(500)); waited += 0.5
        }
        if orchestrator.isRunning(pid: pid) { orchestrator.terminate(pid: pid) }
        // The tracked pid isn't the whole client: the updater re-execs a copy Silo never spawned (see above),
        // so after a timed-out warm-up a steam.exe + wineserver could survive setup and the next Open Steam
        // started another. `forceQuit` kills by image name, which catches it — only as a fallback, since the
        // graceful `-shutdown` lets Steam flush its config. (The bottle reads live only while a wineserver
        // really holds its lock, so this doesn't fire on leftovers.)
        if WineServerProbe.isLive(prefix: bottle.prefix) {
            await bottle.forceQuit(wine: wine)
            try? await Task.sleep(for: .seconds(warmUpForceQuitSettle))   // let the wineserver reap them
        }
    }

    /// Bring the (already-downloaded) client fully up ONCE so it creates its runtime CEF dir (cef.win64,
    /// the webhelper Steam's login UI uses), then shut down — so the caller's wrap covers that webhelper
    /// rather than leaving it unwrapped (→ black login window on the first real launch). Waits for the CEF
    /// dir set to stop growing (all dirs created + steady), or the client to exit, or a timeout.
    private func bringUpClientCef(wine: URL) async {
        let baseline = bottle.webHelpers().count
        // Ensure a client is up creating cef.win64 (if the updater already re-exec'd one, single-instance
        // forwarding just makes this exit — the running client is what matters, so we don't track the pid).
        _ = try? await bottle.launchForUpdate(wine: wine)
        var lastCount = baseline, stableFor = 0.0, elapsed = 0.0
        while elapsed < warmUpBringUpTimeout {
            try? await Task.sleep(for: .seconds(warmUpPollInterval)); elapsed += warmUpPollInterval
            let count = bottle.webHelpers().count
            if count > baseline, count == lastCount {
                stableFor += warmUpPollInterval
                if stableFor >= warmUpCefSettleSeconds { break }   // a new CEF dir appeared and held steady
            } else if count != lastCount {
                stableFor = 0
            }
            lastCount = count
        }
        // Force-kill the client + its webhelpers (they hold cef.win64 open) so the caller's wrap can move
        // the files — a graceful -shutdown leaves them alive under Wine.
        await bottle.forceQuit(wine: wine)
        try? await Task.sleep(for: .seconds(warmUpForceQuitSettle))   // let the wineserver reap the killed procs
    }

    // MARK: - Stale-webhelper repair (#10)

    var repairTimeout: Double = 180   // cap on the verifying launch's file repair (observed well under a minute)

    /// Heal a bottle whose wrapped webhelper can no longer start: the preserved genuine binary (`_orig`) was
    /// built for an older CEF than the one on disk — what the pre-fix wrapper left after a Steam client
    /// update, having deleted the matching binary (#10). Silo can't recreate that file, but Steam can: one
    /// VERIFYING launch (`launchForUpdate`, no `-noverifyfiles`) re-extracts every file whose size is wrong,
    /// the wrapper included (verified on-device 2026-11-16: the genuine webhelper came back and matched the
    /// new `libcef.dll`). Then the caller's `installWebHelperWrapper` promotes that binary to `_orig`. A
    /// no-op on a healthy bottle — the check is a hash compare, and its file reads run off-main.
    ///
    /// The repair is itself an update TRANSACTION (verified: "Extracting package…" → "Committing NTFS
    /// transaction" → "Update complete"), and the restored file appears mid-extraction — stopping Steam then
    /// rolls it back, exactly as `warmUpUpdate` documents. So it waits for BOTH the restored webhelper AND
    /// Steam's commit marker, and gives up early if Steam exits before committing.
    /// - Returns: false when the webhelper could not be restored (the caller must not launch the client).
    private func repairStaleWebHelpers(wine: URL) async -> Bool {
        let bottle = self.bottle
        let stale = await Task.detached { bottle.staleWebHelperDirs() }.value
        guard !stale.isEmpty else { return true }
        bottle.resetLog()   // so `isUpdateCommitted` reflects THIS repair, not a stale marker
        guard let pid = try? await bottle.launchForUpdate(wine: wine) else { return false }
        var elapsed = 0.0, repaired = false
        while elapsed < repairTimeout {
            try? await Task.sleep(for: .seconds(warmUpPollInterval)); elapsed += warmUpPollInterval
            if bottle.isUpdateCommitted() {
                repaired = bottle.webHelpersRestored(in: stale)
                if repaired { try? await Task.sleep(for: .seconds(warmUpCefSettleSeconds)) }   // client relaunch
                break
            }
            if !orchestrator.isRunning(pid: pid) { break }   // Steam died before committing: nothing to wait for
        }
        // The repaired client holds the CEF files open; stop it so the wrap can move them (as in warm-up).
        await bottle.forceQuit(wine: wine)
        try? await Task.sleep(for: .seconds(warmUpForceQuitSettle))
        // The force-quit left THAT client's pid in the registry, which the wineserver saves on its way out —
        // the real launch's readiness wait would accept it before the new client exists. Give the server a
        // moment to exit (bounded), then clear it (only possible once the bottle is down).
        var waited = 0.0
        while WineServerProbe.isLive(prefix: bottle.prefix), waited < repairBottleDownTimeout {
            try? await Task.sleep(for: .milliseconds(250)); waited += 0.25
        }
        SteamReadiness.clearStalePid(prefix: bottle.prefix)
        return repaired
    }

    private func startSteam() async {
        // A pid left by a Steam that was killed would make the readiness wait below pass before the new
        // client exists. Cleared only while the bottle is down — see `SteamReadiness.clearStalePid`.
        SteamReadiness.clearStalePid(prefix: bottle.prefix)
        guard await launchSteamProcess() != nil else { return }   // spawned detached; we don't track its PID
        // A returned PID only proves `wine` was exec'd, NOT that Steam came up. Clearing launchError here and
        // ignoring the readiness result meant a client that never registered produced a full 20 s spinner and
        // then a cheerful "Launched <game>." — so record the timeout as the failure it is.
        if await awaitSteamReady(until: SteamReadiness.isReady) {
            launchError = nil
        } else {
            launchError = "it didn't finish starting up"
        }
    }

    /// Wait until `ready(prefix)` holds for the co-resident Steam client — `SteamReadiness.isReady` (the
    /// client registered its `ActiveProcess` pid) to bring Steam up, `isSignedIn` before a game.
    ///
    /// Resolves through a kqueue watch on `user.reg` AND a re-read every tick: wine replaces `user.reg`
    /// (temp file + rename) instead of rewriting it, so a watch holding the old vnode never fires and, on
    /// its own, left every cold start to the failsafe (measured by the Dino0005/Silo fork). The failsafe
    /// counts Steam's IDLE time (`readinessTimeout`, see `SteamReadiness.lastActivity`), so a slow sign-in or
    /// a self-update isn't cut off, under an absolute `readinessCeiling`. Returns immediately when readiness
    /// is already present or the wait is disabled (tests).
    /// - Returns: true if readiness was observed; false if only the failsafe ended the wait.
    @discardableResult
    private func awaitSteamReady(until ready: @escaping @Sendable (URL) -> Bool,
                                 ceiling: Double? = nil) async -> Bool {
        guard readinessTimeout > 0 else { return true }
        let prefix = bottle.prefix
        let steamDir = bottle.clientDirectory
        if ready(prefix) { return true }
        let timeout = readinessTimeout, ceiling = max(ceiling ?? readinessCeiling, readinessTimeout)
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            let gate = ReadyGate(continuation)
            gate.watch = FileWatch(url: SteamReadiness.userReg(prefix: prefix)) {
                if ready(prefix) { Task { @MainActor in gate.finish() } }
            }
            // Arm-then-check: kqueue is edge-triggered, so a write between the pre-check and arming would be
            // missed. Re-checking once after arming closes that gap.
            if ready(prefix) { gate.finish(); return }
            gate.failsafe = Task { @MainActor in
                let tick = min(1.0, timeout / 5)      // scaled, so sub-second timeouts in tests stay quick
                // The per-tick probe reads user.reg (MBs in a used bottle) and stats Steam's logs, on a bottle
                // that may live on a slow external volume — off the main actor; only the answer comes back.
                let probe = { @Sendable () async -> (Bool, Date?) in
                    await Task.detached { (ready(prefix), SteamReadiness.lastActivity(steamDir: steamDir)) }.value
                }
                var seen = await probe().1
                // The ceiling is WALL-CLOCK time: counting ticks stretched it under load (each tick's sleep and
                // probe hop can take far longer than `tick`), so a "300 s" ceiling could run much longer.
                let deadline = ContinuousClock.now + .seconds(ceiling)
                var idle = 0.0
                while idle < timeout, ContinuousClock.now < deadline {
                    try? await Task.sleep(for: .seconds(tick))
                    if Task.isCancelled { return }
                    let (isReady, now) = await probe()
                    if isReady { gate.finish(); return }
                    if now != seen { seen = now; idle = 0 } else { idle += tick }
                }
                gate.finish()
            }
        }
        return ready(prefix)   // false ⇒ the failsafe ended the wait
    }

    /// Launch the bottle's Steam client (re-applying the steamwebhelper wrapper first); returns the PID,
    /// or nil after recording `launchError`.
    private func launchSteamProcess() async -> Int32? {
        do {
            if let wine = wineBinary {
                guard await repairStaleWebHelpers(wine: wine) else {
                    // A wrapped client whose webhelper doesn't match its CEF never shows a window — say so
                    // instead of launching it and waiting out the readiness failsafe.
                    launchError = "Steam's web helper is out of date and couldn't be repaired"
                    return nil
                }
                try bottle.installWebHelperWrapper(wine: wine)
            }
            // Sized to the real screen: the client's desktop becomes the display every co-resident game sees.
            return try await bottle.launchSteam(wine: wineBinary, desktopGeometry: screenGeometry())
        } catch {
            launchError = (error as NSError).localizedDescription
            return nil
        }
    }
}

/// Resumes a readiness continuation exactly once (whichever of the kqueue signal / failsafe fires first),
/// tearing down the watch + cancelling the failsafe so nothing lingers. `@MainActor` so the single-resume
/// check is race-free.
@MainActor
private final class ReadyGate {
    private var continuation: CheckedContinuation<Void, Never>?
    var watch: FileWatch?
    var failsafe: Task<Void, Never>?

    init(_ continuation: CheckedContinuation<Void, Never>) { self.continuation = continuation }

    func finish() {
        guard let continuation else { return }
        self.continuation = nil
        watch = nil
        failsafe?.cancel(); failsafe = nil
        continuation.resume()
    }
}

