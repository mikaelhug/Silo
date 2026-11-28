import Foundation

/// Tells whether the bottle's Steam client is ready for a co-resident game's `SteamAPI_Init` — replacing
/// the old fixed cold-start sleep with the actual signal.
///
/// When the Windows Steam client comes up it advertises itself in the registry under
/// `[Software\Valve\Steam\ActiveProcess]` with a non-zero `pid` (plus the client-DLL paths) — and that is
/// exactly what the Steamworks API in a game reads to connect. In a Wine prefix the HKCU hive is the text
/// file `user.reg`, so "Steam is up" == that key carries a non-zero pid there (and "ready for a game" ==
/// also a non-zero `ActiveUser`). Wine replaces `user.reg` (temp file + rename) rather than rewriting it in
/// place, so a kqueue watch alone never sees the update — the wait also re-reads it on a short tick.
enum SteamReadiness {
    /// HKCU registry hive inside a Wine prefix.
    static func userReg(prefix: URL) -> URL { prefix.appendingPathComponent("user.reg") }

    /// Whether `prefix`'s Steam has registered a live `ActiveProcess` pid — the client PROCESS is up. The
    /// right question for "is Steam running?", not for "can a game start?" (see `isSignedIn`).
    static func isReady(prefix: URL) -> Bool {
        guard let text = try? String(contentsOf: userReg(prefix: prefix), encoding: .utf8) else { return false }
        return hasActivePid(text)
    }

    /// Whether `prefix`'s Steam is ready for a GAME: a live pid AND a signed-in `ActiveUser`.
    ///
    /// The pid alone isn't enough. Steam writes `pid` when the client starts and `ActiveUser` only once
    /// sign-in completes, and Silo reads `user.reg`, which the wineserver flushes from memory periodically.
    /// A flush between the two writes shows a pid with `ActiveUser` still 0: a pid-only gate then starts the
    /// game before Steam is signed in, its `SteamAPI_Init` finds no user, it asks Steam to relaunch it and
    /// quits (measured by the Dino0005/Silo fork on Devil May Cry 5).
    static func isSignedIn(prefix: URL) -> Bool {
        guard let text = try? String(contentsOf: userReg(prefix: prefix), encoding: .utf8) else { return false }
        return hasSignedInUser(text)
    }

    /// Pure parse: does a Wine `user.reg` carry a non-zero `"pid"` under the `ActiveProcess` section?
    /// (Section detection is lenient about backslash escaping — `[Software\\Valve\\Steam\\ActiveProcess]`.)
    static func hasActivePid(_ userReg: String) -> Bool {
        activeProcessValue("pid", in: userReg) != 0
    }

    /// Pure parse: a non-zero `"pid"` AND a non-zero `"ActiveUser"` under `ActiveProcess`.
    static func hasSignedInUser(_ userReg: String) -> Bool {
        activeProcessValue("pid", in: userReg) != 0 && activeProcessValue("ActiveUser", in: userReg) != 0
    }

    /// The `dword` value named `name` in the `ActiveProcess` section, or 0 when absent or unparsable.
    private static func activeProcessValue(_ name: String, in userReg: String) -> UInt64 {
        let key = "\"\(name)\"=dword:"
        var inActiveProcess = false
        for rawLine in userReg.split(whereSeparator: \.isNewline) {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("[") {                       // a new section header
                inActiveProcess = line.contains("ActiveProcess")
                continue
            }
            if inActiveProcess, line.hasPrefix(key) {
                return UInt64(line.dropFirst(key.count), radix: 16) ?? 0
            }
        }
        return 0
    }

    /// The most recent moment Steam visibly did something in the bottle, or nil if it hasn't — what lets
    /// the readiness wait tell "still starting up / updating" from "hung" (its countdown counts IDLE time).
    ///
    /// Not `user.reg` (written once, at registration). A directory's mtime moves only when a file inside is
    /// created/renamed/removed, which covers a self-update landing archives in `package/`; an ordinary
    /// sign-in rewrites files it already has, so the `logs/` FILES are stat'd too — written continuously
    /// until sign-in completes, about forty of them, so this stays cheap.
    static func lastActivity(steamDir: URL, fileManager: FileManager = .default) -> Date? {
        let logs = steamDir.appendingPathComponent("logs", isDirectory: true)
        let logFiles = (try? fileManager.contentsOfDirectory(at: logs, includingPropertiesForKeys: nil)) ?? []
        let candidates = [steamDir, steamDir.appendingPathComponent("package", isDirectory: true)] + logFiles
        return candidates
            .compactMap { try? fileManager.attributesOfItem(atPath: $0.path)[.modificationDate] as? Date }
            .max()
    }

    // MARK: - Stale pid after a force-quit

    /// Pure: `userReg` with the `ActiveProcess` `pid` — and `ActiveUser`, which a killed signed-in client
    /// also leaves behind and which would otherwise make the NEXT client read as signed in before it is — set
    /// to zero, or nil when there's nothing to change (no such section, or both already zero). Only those
    /// values are rewritten; every other line stays.
    static func clearingActivePid(_ userReg: String) -> String? {
        var inActiveProcess = false
        var changed = false
        var lines = userReg.components(separatedBy: "\n")
        for i in lines.indices {
            let line = lines[i].trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("[") {
                inActiveProcess = line.contains("ActiveProcess")
                continue
            }
            guard inActiveProcess else { continue }
            for key in ["\"pid\"=dword:", "\"ActiveUser\"=dword:"] where line.hasPrefix(key) {
                let hex = line.dropFirst(key.count).trimmingCharacters(in: .whitespacesAndNewlines)
                guard (UInt64(hex, radix: 16) ?? 0) != 0 else { continue }
                lines[i] = key + "00000000" + (lines[i].hasSuffix("\r") ? "\r" : "")
                changed = true
            }
        }
        return changed ? lines.joined(separator: "\n") : nil
    }

    /// Zero a pid left behind by a Steam that died without shutting down (a force-quit, a crash): the next
    /// launch's readiness wait would otherwise find the OLD pid and declare the new client ready before it
    /// exists. **Only with the bottle down** — a live wineserver owns the registry and flushes its own copy
    /// over the file; with no server there's no Steam either, so a non-zero pid can only be stale.
    /// Best-effort: any failure leaves the file as is. Returns whether it changed anything.
    @discardableResult
    static func clearStalePid(prefix: URL, fileManager: FileManager = .default) -> Bool {
        guard !WineServerProbe.isLive(prefix: prefix, fileManager: fileManager) else { return false }
        let url = userReg(prefix: prefix)
        guard let text = try? String(contentsOf: url, encoding: .utf8),
              let cleared = clearingActivePid(text) else { return false }
        return (try? cleared.write(to: url, atomically: true, encoding: .utf8)) != nil
    }
}
