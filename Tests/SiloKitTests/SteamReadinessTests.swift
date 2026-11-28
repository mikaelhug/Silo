import Foundation
import Testing
@testable import SiloKit

@Suite("SteamReadiness")
struct SteamReadinessTests {

    /// A representative Wine `user.reg` snippet: Steam's ActiveProcess section with a live pid.
    private let withPid = """
    [Software\\Valve\\Steam\\ActiveProcess] 1700000000
    #time=1d000000
    "pid"=dword:0000007b
    "SteamClientDll"="C:\\Program Files (x86)\\Steam\\steamclient.dll"
    "Universe"="Public"
    """

    @Test("ready when ActiveProcess carries a non-zero pid")
    func ready() { #expect(SteamReadiness.hasActivePid(withPid)) }

    @Test("not ready when the pid is zero (Steam registered but not running)")
    func zeroPid() {
        #expect(!SteamReadiness.hasActivePid(
            withPid.replacingOccurrences(of: "dword:0000007b", with: "dword:00000000")))
    }

    @Test("not ready with no ActiveProcess section at all")
    func noSection() {
        #expect(!SteamReadiness.hasActivePid("[Software\\Valve\\Steam] 1\n\"x\"=\"y\"\n"))
    }

    @Test("a pid under a DIFFERENT section is not counted (section-scoped)")
    func wrongSection() {
        #expect(!SteamReadiness.hasActivePid("[Software\\Other\\App] 1\n\"pid\"=dword:0000007b\n"))
    }

    @Test("isReady reads the prefix's user.reg")
    func isReadyFromPrefix() throws {
        let tmp = try TempDir(); defer { tmp.cleanup() }
        let prefix = try tmp.makeDir("bottle")
        #expect(!SteamReadiness.isReady(prefix: prefix))            // no user.reg yet → not ready
        try withPid.write(to: SteamReadiness.userReg(prefix: prefix), atomically: true, encoding: .utf8)
        #expect(SteamReadiness.isReady(prefix: prefix))             // pid present → ready
    }

    // MARK: - Signed in (pid + ActiveUser) and the stale-pid repair (ported from the Dino0005/Silo fork)

    private func reg(pid: String, user: String?) -> String {
        var text = "WINE REGISTRY Version 2\n\n[Software\\\\Valve\\\\Steam\\\\ActiveProcess] 1794851264\n"
        text += "#time=1db5f0e7c1d2a30\n\"pid\"=dword:\(pid)\n"
        if let user { text += "\"ActiveUser\"=dword:\(user)\n" }
        return text + "\n[Software\\\\Wine] 1794851264\n\"Version\"=\"win10\"\n"
    }

    @Test("signed in needs BOTH a pid and an ActiveUser; the pid alone is only 'running'")
    func signedInNeedsBoth() {
        #expect(SteamReadiness.hasSignedInUser(reg(pid: "00001092", user: "0a1b2c3d")))
        #expect(!SteamReadiness.hasSignedInUser(reg(pid: "00001092", user: "00000000")))   // client up, no user
        #expect(!SteamReadiness.hasSignedInUser(reg(pid: "00001092", user: nil)))
        #expect(!SteamReadiness.hasSignedInUser(reg(pid: "00000000", user: "0a1b2c3d")))   // user left, no client
        #expect(SteamReadiness.hasActivePid(reg(pid: "00001092", user: "00000000")))
    }

    @Test("clearing a stale pid rewrites only the pid and ActiveUser values")
    func clearingActivePid() throws {
        let original = reg(pid: "00001092", user: "0a1b2c3d")
        let cleared = try #require(SteamReadiness.clearingActivePid(original))
        #expect(!SteamReadiness.hasActivePid(cleared))
        #expect(cleared == original.replacingOccurrences(of: "dword:00001092", with: "dword:00000000")
            .replacingOccurrences(of: "dword:0a1b2c3d", with: "dword:00000000"))   // ActiveUser goes too
        #expect(!SteamReadiness.hasSignedInUser(cleared))
        #expect(SteamReadiness.clearingActivePid(cleared) == nil)                 // already zero → no-op
        #expect(SteamReadiness.clearingActivePid("[Software\\\\Wine]\n") == nil)  // no section → no-op
    }

    @Test("a stale pid is cleared only while the bottle is DOWN")
    func clearStalePidOnlyWhenDown() throws {
        let tmp = try TempDir(); defer { tmp.cleanup() }
        let prefix = try tmp.makeDir("Bottle")
        let url = SteamReadiness.userReg(prefix: prefix)
        try reg(pid: "00001092", user: nil).write(to: url, atomically: true, encoding: .utf8)

        // A live wineserver owns the registry: hands off.
        let release = try makeWineServerSocket(for: prefix)
        #expect(!SteamReadiness.clearStalePid(prefix: prefix))
        #expect(SteamReadiness.isReady(prefix: prefix))
        release()

        // Bottle down → the pid can only be a leftover of a killed Steam.
        #expect(SteamReadiness.clearStalePid(prefix: prefix))
        #expect(!SteamReadiness.isReady(prefix: prefix))
    }

    @Test("lastActivity follows Steam's log files, not just its directories")
    func lastActivityFollowsLogs() throws {
        let tmp = try TempDir(); defer { tmp.cleanup() }
        let steam = try tmp.makeDir("Steam")
        #expect(SteamReadiness.lastActivity(steamDir: tmp.url.appendingPathComponent("absent")) == nil)
        let log = try tmp.write("Steam/logs/webhelper.txt", "x")
        let old = Date(timeIntervalSince1970: 1_000_000)
        for url in [steam, log, steam.appendingPathComponent("logs")] {
            try FileManager.default.setAttributes([.modificationDate: old], ofItemAtPath: url.path)
        }
        #expect(SteamReadiness.lastActivity(steamDir: steam) == old)
        // An in-place rewrite of an existing log moves no directory mtime — only the file's.
        let later = Date(timeIntervalSince1970: 2_000_000)
        try FileManager.default.setAttributes([.modificationDate: later], ofItemAtPath: log.path)
        #expect(SteamReadiness.lastActivity(steamDir: steam) == later)
    }
}
