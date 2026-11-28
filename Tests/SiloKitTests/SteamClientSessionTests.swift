import Foundation
import Testing
@testable import SiloKit

/// Exercises the event-driven Steam-readiness gate LIVE (`readinessTimeout > 0`) — the kqueue watch, the
/// arm-then-check, and the failsafe — rather than short-circuiting it with `readinessTimeout = 0` the way
/// the operational tests do. Uses a real temp `user.reg` so `SteamReadiness` reads an actual file.
@MainActor
@Suite("SteamClientSession readiness")
struct SteamClientSessionTests {

    private func make(_ tmp: TempDir) -> (SteamClientSession, AppPaths) {
        let paths = AppPaths(supportDir: tmp.url.appendingPathComponent("Silo"))
        let fake = FakeProcessRunner()
        let bottle = SteamBottle(runner: fake, session: FakeURLProtocol.makeSession(), paths: paths)
        let session = SteamClientSession(
            bottle: bottle, orchestrator: LaunchOrchestrator(runner: fake, linker: GraphicsLinker()))
        session.updateWine(URL(fileURLWithPath: "/w/wine64"))   // fake path: webhelper wrapper is a no-op
        return (session, paths)
    }

    /// Write the bottle's `user.reg` with `ActiveProcess` carrying `pid` — in place (truncate+write) so an
    /// update fires the kqueue `.write` event, exactly as Wine's in-place registry save does.
    private func setActivePid(_ paths: AppPaths, _ pid: UInt32) throws {
        let prefix = paths.steamBottle
        try FileManager.default.createDirectory(at: prefix, withIntermediateDirectories: true)
        let body = Data("""
        WINE REGISTRY Version 2

        [Software\\Valve\\Steam\\ActiveProcess]
        "pid"=dword:\(String(pid, radix: 16))
        """.utf8)
        let url = prefix.appendingPathComponent("user.reg")
        if FileManager.default.fileExists(atPath: url.path) {
            let h = try FileHandle(forWritingTo: url)
            defer { try? h.close() }
            try h.truncate(atOffset: 0)
            try h.write(contentsOf: body)
        } else {
            try body.write(to: url)
        }
    }

    @Test("ready instantly when Steam's ActiveProcess pid is already live")
    func readyImmediately() async throws {
        let tmp = try TempDir(); defer { tmp.cleanup() }
        let (session, paths) = make(tmp)
        try setActivePid(paths, 0x1234)
        let removeSocket = try makeWineServerSocket(for: paths.steamBottle)   // a genuinely-live bottle
        defer { removeSocket() }
        session.readinessTimeout = 10               // generous failsafe; must NOT be the one that resolves

        let clock = ContinuousClock()
        let start = clock.now
        let running = await session.ensureRunning()

        #expect(running)
        #expect(clock.now - start < .seconds(1))    // resolved via the pre-check, not the 10s failsafe
    }

    @Test("resolves promptly when Steam writes its pid AFTER the wait begins (kqueue watch fires)")
    func resolvesOnWrite() async throws {
        let tmp = try TempDir(); defer { tmp.cleanup() }
        let (session, paths) = make(tmp)
        try setActivePid(paths, 0)                  // file exists (watchable) but no live pid yet
        session.readinessTimeout = 10               // failsafe ceiling — a working watch resolves far sooner

        let clock = ContinuousClock()
        let start = clock.now
        let task = Task { await session.ensureRunning() }
        try await Task.sleep(for: .milliseconds(80))   // let the wait arm its watch
        // A real Steam registers from inside a live bottle — and a pid with NO wineserver is exactly what
        // `clearStalePid` repairs before a launch, so the server must be up when the pid lands.
        let removeSocket = try makeWineServerSocket(for: paths.steamBottle)
        defer { removeSocket() }
        try setActivePid(paths, 0x1234)             // flip to a live pid → the watch fires
        let running = await task.value

        #expect(running)
        #expect(clock.now - start < .seconds(5))    // far under the 10s failsafe → the watch resolved it
    }

    @Test("a readiness timeout is REPORTED, not passed off as a successful start")
    func failsafeFallback() async throws {
        let tmp = try TempDir(); defer { tmp.cleanup() }
        let (session, paths) = make(tmp)
        try setActivePid(paths, 0)                  // never flipped to a live pid
        session.readinessTimeout = 0.3

        let clock = ContinuousClock()
        let start = clock.now
        let running = await session.ensureRunning()

        // The failsafe still unblocks the wait (a launch must never hang), but a Steam that never registered
        // is a FAILURE: reporting success here produced a full readiness-timeout spinner followed by a
        // cheerful "Launched <game>." over a client that isn't there.
        #expect(!running)
        #expect(session.launchError != nil)
        #expect(clock.now - start >= .seconds(0.25))   // it actually waited the failsafe, not an instant return
    }

    @Test("a stale ActiveProcess pid with no live wineserver is NOT treated as running")
    func staleRegPidWithoutWineserverNotRunning() async throws {
        let tmp = try TempDir(); defer { tmp.cleanup() }
        let (session, paths) = make(tmp)
        try setActivePid(paths, 0x1234)             // a non-zero pid lingering in user.reg (e.g. a crash)…
        #expect(!session.isRunning)                 // …but no live wineserver ⇒ not actually up (no stale hit)

        let removeSocket = try makeWineServerSocket(for: paths.steamBottle)   // a wineserver joins the prefix
        defer { removeSocket() }
        #expect(session.isRunning)                  // pid + live server ⇒ genuinely running
    }

    @Test("quitting leaves the running client alone — the session has no stop/kill path")
    func quitLeavesClientRunning() async throws {
        let tmp = try TempDir(); defer { tmp.cleanup() }
        let paths = AppPaths(supportDir: tmp.url.appendingPathComponent("Silo"))
        let fake = FakeProcessRunner()
        let session = SteamClientSession(
            bottle: SteamBottle(runner: fake, session: FakeURLProtocol.makeSession(), paths: paths),
            orchestrator: LaunchOrchestrator(runner: fake, linker: GraphicsLinker()))
        session.updateWine(URL(fileURLWithPath: "/w/wine64"))
        session.readinessTimeout = 0
        await session.ensureRunning()

        // There is no stop()/force-quit: Silo launches the client detached and leaves it running when it
        // quits (like CrossOver). Nothing is ever SIGTERM'd or taskkilled.
        #expect(fake.terminatedPIDs.isEmpty)
        #expect(!fake.invocations.contains { $0.arguments.first == "taskkill" })
    }

    // MARK: - Warm-up (first-run self-update folded into setup)

    /// A fresh-bootstrapper session (steam.exe present, no client yet) + its fake runner + paths.
    private func makeWarmUp(_ tmp: TempDir) -> (SteamClientSession, FakeProcessRunner, AppPaths) {
        let paths = AppPaths(supportDir: tmp.url.appendingPathComponent("Silo"))
        let fake = FakeProcessRunner()
        let bottle = SteamBottle(runner: fake, session: FakeURLProtocol.makeSession(), paths: paths)
        let session = SteamClientSession(
            bottle: bottle, orchestrator: LaunchOrchestrator(runner: fake, linker: GraphicsLinker()))
        session.updateWine(URL(fileURLWithPath: "/w/wine64"))
        session.warmUpPollInterval = 0.01
        session.warmUpCefSettleSeconds = 0.02
        session.warmUpBringUpTimeout = 0.1   // the fake bring-up creates a new CEF dir, so this rarely caps
        session.warmUpForceQuitSettle = 0
        try? FileManager.default.createDirectory(at: paths.steamBottleClientDir, withIntermediateDirectories: true)
        FileManager.default.createFile(atPath: paths.steamBottleExe.path, contents: Data())
        return (session, fake, paths)
    }

    /// Simulate Steam downloading + COMMITTING the client (steamui.dll + a CEF steamwebhelper on disk, plus
    /// the updater's "Update complete" marker in the log) on the update launch, and quitting on `-shutdown`.
    private func simulateDownload(_ fake: FakeProcessRunner, _ paths: AppPaths) {
        fake.onRun = { inv in
            let fm = FileManager.default
            // A Steam LAUNCH has the steam.exe path as its first arg (a taskkill's `/IM steam.exe` doesn't).
            guard inv.arguments.first?.hasSuffix("steam.exe") == true else { return }
            let client = paths.steamBottleClientDir
            let cef7 = client.appendingPathComponent("bin/cef/cef.win7x64")
            if !fm.fileExists(atPath: cef7.path) {
                // First launch = download: steamui.dll + the cef.win7x64 webhelper + the commit marker.
                try? fm.createDirectory(at: cef7, withIntermediateDirectories: true)
                fm.createFile(atPath: client.appendingPathComponent("steamui.dll").path, contents: Data("x".utf8))
                fm.createFile(atPath: cef7.appendingPathComponent("steamwebhelper.exe").path, contents: Data("x".utf8))
                let log = paths.steamBottleLog
                try? fm.createDirectory(at: log.deletingLastPathComponent(), withIntermediateDirectories: true)
                try? "Downloading update (100 of 100 KB)...\nUpdate complete, launching Steam...\n"
                    .write(to: log, atomically: true, encoding: .utf8)
            } else {
                // Bring-up launch: the client creates its runtime CEF dir (cef.win64) — the whole point of
                // the bring-up, so the wrap covers it.
                let cef64 = client.appendingPathComponent("bin/cef/cef.win64")
                try? fm.createDirectory(at: cef64, withIntermediateDirectories: true)
                fm.createFile(atPath: cef64.appendingPathComponent("steamwebhelper.exe").path, contents: Data("x".utf8))
            }
        }
    }

    @Test("warmUpUpdate downloads the full client (no -silent), settles, then shuts Steam down")
    func warmUpDownloadsClient() async throws {
        let tmp = try TempDir(); defer { tmp.cleanup() }
        let (session, fake, paths) = makeWarmUp(tmp)
        simulateDownload(fake, paths)

        var phases: [SteamClientSession.WarmUpPhase] = []
        await session.warmUpUpdate { phases.append($0) }

        // Launched steam.exe for the update WITHOUT `-silent` (which would skip the first-run download).
        let launch = fake.invocations.first { $0.detached && $0.arguments.contains { $0.hasSuffix("steam.exe") } }
        #expect(launch != nil)
        #expect(launch?.arguments.contains("-silent") == false)
        // Must NOT carry the verify/repair-skip flags — on a fresh bootstrapper those skip the download and
        // pop the "failed to load steamui.dll" fatal dialog.
        #expect(launch?.arguments.contains("-noverifyfiles") == false)
        #expect(launch?.arguments.contains("-norepairfiles") == false)
        // Reached the fully-downloaded state; brought the client up (creating the cef.win64 dir Steam runs)
        // then force-quit it so the caller's wrap can cover that webhelper.
        #expect(SteamBottle(runner: fake, paths: paths).isClientFullyDownloaded)
        #expect(FileManager.default.fileExists(atPath:
            paths.steamBottleClientDir.appendingPathComponent("bin/cef/cef.win64/steamwebhelper.exe").path))
        #expect(fake.invocations.contains { $0.arguments.contains("taskkill") })
        #expect(phases.contains { if case .downloading = $0 { true } else { false } })
        #expect(phases.contains(.finishing))
    }

    @Test("a warm-up that times out force-quits whatever is still alive in the bottle")
    func warmUpTimeoutForceQuitsLeftovers() async throws {
        let tmp = try TempDir(); defer { tmp.cleanup() }
        let (session, fake, paths) = makeWarmUp(tmp)
        session.warmUpTimeout = 0.05              // never commits → the failsafe path
        let removeSocket = try makeWineServerSocket(for: paths.steamBottle)   // a re-exec'd client lives on
        defer { removeSocket() }
        await session.warmUpUpdate { _ in }
        #expect(fake.invocations.contains { $0.arguments.contains("-shutdown") })   // graceful first
        #expect(fake.invocations.contains { $0.arguments.contains("taskkill") })    // then by image name
    }

    @Test("a timed-out warm-up whose bottle is already down doesn't force-quit")
    func warmUpTimeoutQuietBottle() async throws {
        let tmp = try TempDir(); defer { tmp.cleanup() }
        let (session, fake, _) = makeWarmUp(tmp)
        session.warmUpTimeout = 0.05
        await session.warmUpUpdate { _ in }
        #expect(!fake.invocations.contains { $0.arguments.contains("taskkill") })
    }

    @Test("warmUpUpdate is a no-op when the client is already fully downloaded")
    func warmUpNoOpWhenPresent() async throws {
        let tmp = try TempDir(); defer { tmp.cleanup() }
        let (session, fake, paths) = makeWarmUp(tmp)
        // Pre-stage a complete client.
        let cef = paths.steamBottleClientDir.appendingPathComponent("bin/cef/cef.win7x64")
        try FileManager.default.createDirectory(at: cef, withIntermediateDirectories: true)
        FileManager.default.createFile(atPath: paths.steamBottleClientDir.appendingPathComponent("steamui.dll").path, contents: Data())
        FileManager.default.createFile(atPath: cef.appendingPathComponent("steamwebhelper.exe").path, contents: Data())

        await session.warmUpUpdate { _ in }

        #expect(!fake.invocations.contains { $0.detached })   // never launched Steam — nothing to download
    }

    /// Regression: the client's virtual desktop is the display every co-resident game sees. At the old fixed
    /// 1440x900 a rootless Unity game on a 2560x1440 screen logged `desktop 1440x900` and could offer no
    /// resolution above it, so bringing Steam up must size the desktop to the screen.
    @Test("bringing Steam up sizes the client's virtual desktop to the screen")
    func steamDesktopMatchesScreen() async throws {
        let tmp = try TempDir(); defer { tmp.cleanup() }
        let paths = AppPaths(supportDir: tmp.url.appendingPathComponent("Silo"))
        let fake = FakeProcessRunner()
        let session = SteamClientSession(
            bottle: SteamBottle(runner: fake, session: FakeURLProtocol.makeSession(), paths: paths),
            orchestrator: LaunchOrchestrator(runner: fake, linker: GraphicsLinker()),
            screenGeometry: { "2560x1440" })
        session.updateWine(URL(fileURLWithPath: "/w/wine64"))
        session.readinessTimeout = 0

        await session.ensureRunning()

        let launch = try #require(fake.invocations.last { $0.detached })
        #expect(launch.arguments.prefix(2) == ["explorer", "/desktop=Silo,2560x1440"])
    }

    // MARK: - Stale-webhelper repair (#10)

    /// A session whose wine runtime ships the wrapper, plus a wrapped cef.win64 dir whose preserved `_orig`
    /// carries CEF hash `origHash` beside a libcef carrying `libHash`.
    private func makeWrapped(_ tmp: TempDir, origHash: String, libHash: String)
        -> (SteamClientSession, FakeProcessRunner, URL, Data, AppPaths) {
        let paths = AppPaths(supportDir: tmp.url.appendingPathComponent("Silo"))
        let fake = FakeProcessRunner()
        let session = SteamClientSession(
            bottle: SteamBottle(runner: fake, session: FakeURLProtocol.makeSession(), paths: paths),
            orchestrator: LaunchOrchestrator(runner: fake, linker: GraphicsLinker()),
            screenGeometry: { "1920x1080" })
        let wine = tmp.url.appendingPathComponent("wine/bin/wine64")
        session.updateWine(wine)
        session.readinessTimeout = 0
        session.warmUpPollInterval = 0.01
        session.warmUpCefSettleSeconds = 0
        session.warmUpForceQuitSettle = 0
        session.repairTimeout = 1
        let wrapper = Data("WRAPPER".utf8) + WebHelperProbe.wrapperMarker
        let fm = FileManager.default
        let shipped = wine.deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("share/silo/steamwebhelper-wrapper.exe")
        try? fm.createDirectory(at: shipped.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? wrapper.write(to: shipped)
        try? fm.createDirectory(at: paths.steamBottleLog.deletingLastPathComponent(), withIntermediateDirectories: true)
        let dir = paths.steamBottleCEFDir.appendingPathComponent("cef.win64")
        try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
        try? wrapper.write(to: dir.appendingPathComponent("steamwebhelper.exe"))
        try? Data("MZ\0\(origHash)\0".utf8).write(to: dir.appendingPathComponent("steamwebhelper_orig.exe"))
        try? Data("lib\0\(libHash)\0".utf8).write(to: dir.appendingPathComponent("libcef.dll"))
        return (session, fake, dir, wrapper, paths)
    }

    @Test("a stale wrapped webhelper is repaired by one verifying launch, then re-wrapped, before Steam starts")
    func repairsStaleWebHelper() async throws {
        let tmp = try TempDir(); defer { tmp.cleanup() }
        let old = String(repeating: "a", count: 40), new = String(repeating: "b", count: 40)
        let (session, fake, dir, wrapper, paths) = makeWrapped(tmp, origHash: old, libHash: new)
        let repaired = Data("MZ\0\(new)\0".utf8)
        // Steam's verifying launch (no `explorer` desktop) restores the genuine webhelper for the new CEF and
        // commits the repair transaction ("Update complete" in the bottle log).
        fake.onRun = { inv in
            if inv.detached, inv.arguments.first?.hasSuffix("steam.exe") == true {
                try? repaired.write(to: dir.appendingPathComponent("steamwebhelper.exe"))
                try? "Update complete, launching Steam...\n".write(to: paths.steamBottleLog, atomically: true, encoding: .utf8)
            }
        }

        #expect(await session.ensureRunning())

        let detached = fake.invocations.filter(\.detached)
        #expect(detached.count == 2)
        #expect(detached.first?.arguments.contains("-noverifyfiles") == false)   // verifying: Steam repairs
        #expect(detached.last?.arguments.first == "explorer")                    // then the normal launch
        #expect(fake.invocations.contains { $0.arguments.contains("taskkill") })  // repaired client stopped
        #expect(try Data(contentsOf: dir.appendingPathComponent("steamwebhelper.exe")) == wrapper)
        #expect(try Data(contentsOf: dir.appendingPathComponent("steamwebhelper_orig.exe")) == repaired)
    }

    @Test("the repair's force-quit leaves no stale pid behind for the real launch's readiness wait")
    func repairClearsTheRepairClientsPid() async throws {
        let tmp = try TempDir(); defer { tmp.cleanup() }
        let old = String(repeating: "a", count: 40), new = String(repeating: "b", count: 40)
        let (session, fake, dir, _, paths) = makeWrapped(tmp, origHash: old, libHash: new)
        let repaired = Data("MZ\0\(new)\0".utf8)
        let registered = LockedBox(false)
        fake.onRun = { inv in
            // The verifying (repair) client registers itself, then gets force-quit — leaving its pid.
            if inv.detached, inv.arguments.first?.hasSuffix("steam.exe") == true {
                try? repaired.write(to: dir.appendingPathComponent("steamwebhelper.exe"))
                try? "Update complete, launching Steam...\n".write(to: paths.steamBottleLog, atomically: true,
                                                                  encoding: .utf8)
                let reg = "WINE REGISTRY Version 2\n\n[Software\\\\Valve\\\\Steam\\\\ActiveProcess]\n"
                    + "\"pid\"=dword:00000110\n\"ActiveUser\"=dword:0a1b2c3d\n"
                try? FileManager.default.createDirectory(at: paths.steamBottle, withIntermediateDirectories: true)
                if (try? Data(reg.utf8).write(to: paths.steamBottle.appendingPathComponent("user.reg"),
                                              options: .atomic)) != nil { registered.set(true) }
            }
        }
        #expect(await session.ensureRunning())
        #expect(fake.invocations.contains { $0.arguments.contains("taskkill") })
        #expect(registered.value)                                           // the repair client DID register
        #expect(!SteamReadiness.isReady(prefix: paths.steamBottle))        // cleared before the real launch
        #expect(!SteamReadiness.isSignedIn(prefix: paths.steamBottle))
    }

    @Test("a healthy wrapped webhelper launches straight away, with no repair launch")
    func healthyWebHelperNoRepair() async throws {
        let tmp = try TempDir(); defer { tmp.cleanup() }
        let hash = String(repeating: "a", count: 40)
        let (session, fake, _, _, _) = makeWrapped(tmp, origHash: hash, libHash: hash)

        #expect(await session.ensureRunning())

        let detached = fake.invocations.filter(\.detached)
        #expect(detached.count == 1)
        #expect(detached.first?.arguments.first == "explorer")
        #expect(!fake.invocations.contains { $0.arguments.contains("taskkill") })
    }

    @Test("a repair that never commits fails fast, stops Steam, and reports instead of launching a broken client")
    func failedRepairReports() async throws {
        let tmp = try TempDir(); defer { tmp.cleanup() }
        let old = String(repeating: "a", count: 40), new = String(repeating: "b", count: 40)
        let (session, fake, dir, wrapper, _) = makeWrapped(tmp, origHash: old, libHash: new)
        session.repairTimeout = 30   // must NOT be what ends the wait
        // Steam's verifying launch dies at once (offline, missing package…) without restoring or committing.
        fake.onRun = { inv in
            if inv.detached, inv.arguments.first?.hasSuffix("steam.exe") == true { fake.setAlive(4242, false) }
        }

        let clock = ContinuousClock()
        let start = clock.now
        #expect(await session.ensureRunning() == false)

        #expect(clock.now - start < .seconds(5))                                   // gave up on the dead pid
        #expect(session.launchError?.contains("couldn't be repaired") == true)
        #expect(fake.invocations.filter(\.detached).count == 1)                    // no normal launch after
        #expect(fake.invocations.contains { $0.arguments.contains("taskkill") })
        #expect(try Data(contentsOf: dir.appendingPathComponent("steamwebhelper.exe")) == wrapper)   // untouched
    }

    // MARK: - Readiness that actually fires (ported from the Dino0005/Silo fork, adapted)

    /// Replace `user.reg` the way WINE saves it: a new file renamed over the old one (no in-place write).
    private func replaceUserReg(_ paths: AppPaths, pid: UInt32, activeUser: UInt32? = nil) throws {
        var text = "WINE REGISTRY Version 2\n\n[Software\\\\Valve\\\\Steam\\\\ActiveProcess]\n"
        text += "\"pid\"=dword:\(String(pid, radix: 16))\n"
        if let activeUser { text += "\"ActiveUser\"=dword:\(String(activeUser, radix: 16))\n" }
        try FileManager.default.createDirectory(at: paths.steamBottle, withIntermediateDirectories: true)
        try Data(text.utf8).write(to: paths.steamBottle.appendingPathComponent("user.reg"), options: .atomic)
    }

    @Test("resolves when wine REPLACES user.reg (rename), which a kqueue watch alone never sees")
    func resolvesOnReplacedUserReg() async throws {
        let tmp = try TempDir(); defer { tmp.cleanup() }
        let (session, paths) = make(tmp)
        try replaceUserReg(paths, pid: 0)
        session.readinessTimeout = 20               // idle failsafe; ticks every second

        let clock = ContinuousClock()
        let start = clock.now
        let task = Task { await session.ensureRunning() }
        try await Task.sleep(for: .milliseconds(80))
        let removeSocket = try makeWineServerSocket(for: paths.steamBottle)   // Steam registers from a live bottle
        defer { removeSocket() }
        try replaceUserReg(paths, pid: 0x1234)      // the watch holds the OLD vnode → only the tick sees this
        let running = await task.value

        #expect(running)
        #expect(clock.now - start < .seconds(10))   // well under the 20 s failsafe (a watch alone waits it out)
    }

    @Test("the failsafe counts IDLE time: a Steam still writing its logs is waited out")
    func idleCountdownWaitsForABusySteam() async throws {
        let tmp = try TempDir(); defer { tmp.cleanup() }
        let (session, paths) = make(tmp)
        try replaceUserReg(paths, pid: 0)
        session.readinessTimeout = 0.5
        let log = paths.steamBottleClientDir.appendingPathComponent("logs/bootstrap_log.txt")
        try FileManager.default.createDirectory(at: log.deletingLastPathComponent(),
                                                withIntermediateDirectories: true)
        try Data().write(to: log)

        let task = Task { await session.ensureRunning() }
        // Busy for 1.5 s — three times the idle failsafe — then registers.
        for i in 0..<15 {
            try await Task.sleep(for: .milliseconds(100))
            try FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(Double(i))],
                                                  ofItemAtPath: log.path)
        }
        let removeSocket = try makeWineServerSocket(for: paths.steamBottle)
        defer { removeSocket() }
        try replaceUserReg(paths, pid: 0x1234)
        #expect(await task.value)
    }

    @Test("the readiness wait has a hard ceiling however busy Steam stays")
    func readinessCeiling() async throws {
        let tmp = try TempDir(); defer { tmp.cleanup() }
        let (session, paths) = make(tmp)
        try replaceUserReg(paths, pid: 0)
        session.readinessTimeout = 0.5
        session.readinessCeiling = 0.6
        let log = paths.steamBottleClientDir.appendingPathComponent("logs/bootstrap_log.txt")
        try FileManager.default.createDirectory(at: log.deletingLastPathComponent(),
                                                withIntermediateDirectories: true)
        try Data().write(to: log)
        // Steam stays busy for up to a minute, far past the 0.5 s idle window: only the ceiling can end this.
        let busy = Task {
            for i in 0..<600 where !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(100))
                try? FileManager.default.setAttributes(
                    [.modificationDate: Date().addingTimeInterval(Double(i))], ofItemAtPath: log.path)
            }
        }
        defer { busy.cancel() }
        let clock = ContinuousClock()
        let start = clock.now
        #expect(await session.ensureRunning() == false)
        // A wall-clock 0.6 s ceiling ends it within a few seconds even on a loaded runner; without one it
        // would run the minute out. The bound is generous on purpose (a CI runner took 4 s for a tick count).
        #expect(clock.now - start < .seconds(20))
    }

    @Test("Play never refuses on the inferred sign-in signal: a settled, unsigned client launches at once")
    func playFailsOpenOnASettledClient() async throws {
        let tmp = try TempDir(); defer { tmp.cleanup() }
        let (session, paths) = make(tmp)
        let removeSocket = try makeWineServerSocket(for: paths.steamBottle)
        defer { removeSocket() }
        try replaceUserReg(paths, pid: 0x1234)      // running, no ActiveUser (login screen, or never written)
        session.readinessTimeout = 30               // a wait would be obvious
        #expect(session.isRunning)
        let clock = ContinuousClock()
        let start = clock.now
        #expect(await session.ensureReadyForGame())
        #expect(clock.now - start < .seconds(10))   // nothing visibly signing in → no wait (as before 0.6)
    }

    @Test("Play waits while Steam is visibly signing in, and goes as soon as it's signed in")
    func playWaitsForAnInProgressSignIn() async throws {
        let tmp = try TempDir(); defer { tmp.cleanup() }
        let (session, paths) = make(tmp)
        let removeSocket = try makeWineServerSocket(for: paths.steamBottle)
        defer { removeSocket() }
        try replaceUserReg(paths, pid: 0x1234)
        let log = paths.steamBottleClientDir.appendingPathComponent("logs/webhelper.txt")
        try FileManager.default.createDirectory(at: log.deletingLastPathComponent(),
                                                withIntermediateDirectories: true)
        try Data("signing in".utf8).write(to: log)  // Steam touched its files just now
        session.readinessTimeout = 30

        let task = Task { await session.ensureReadyForGame() }
        try await Task.sleep(for: .milliseconds(300))
        try replaceUserReg(paths, pid: 0x1234, activeUser: 0x0a1b_2c3d)
        let clock = ContinuousClock()
        let start = clock.now
        #expect(await task.value)
        #expect(clock.now - start < .seconds(15))   // resolved by the sign-in, not the 30 s failsafe
    }

    @Test("a sign-in that never completes ends on the failsafe and still launches")
    func playLaunchesAfterTheFailsafe() async throws {
        let tmp = try TempDir(); defer { tmp.cleanup() }
        let (session, paths) = make(tmp)
        let removeSocket = try makeWineServerSocket(for: paths.steamBottle)
        defer { removeSocket() }
        try replaceUserReg(paths, pid: 0x1234)
        let log = paths.steamBottleClientDir.appendingPathComponent("logs/webhelper.txt")
        try FileManager.default.createDirectory(at: log.deletingLastPathComponent(),
                                                withIntermediateDirectories: true)
        try Data("busy".utf8).write(to: log)
        session.readinessTimeout = 0.3
        #expect(await session.ensureReadyForGame())
    }

    @Test("a pid left by a killed Steam is cleared before a new client is started")
    func stalePidClearedBeforeStart() async throws {
        let tmp = try TempDir(); defer { tmp.cleanup() }
        let (session, paths) = make(tmp)
        try replaceUserReg(paths, pid: 0x1234)      // no wineserver: the pid is a leftover
        session.readinessTimeout = 0.3
        // Without the repair the old pid would satisfy readiness at once, before the new client exists.
        #expect(await session.ensureRunning() == false)
        #expect(!SteamReadiness.isReady(prefix: paths.steamBottle))
    }
}
