import Foundation

/// PID-free liveness for a Wine bottle: whether a `wineserver` is currently serving a given prefix.
///
/// Wine keeps one `wineserver` per prefix and exposes it as a Unix-domain socket in a per-user temp dir,
/// under a directory named from the prefix's `(st_dev, st_ino)` — the exact identity `wineserver` itself
/// uses to locate its socket. The server also holds a POSIX write lock on the `lock` file beside it for as
/// long as it runs. So "is this bottle live?" == "is that socket there AND is its lock held?", answerable
/// with a `stat` + an `F_GETLK` and NO tracked PID. The lock is the part that matters: nothing unlinks the
/// files when a server is `kill -9`'d or crashes, so the socket alone made such a bottle read live forever. This is how Silo guards a bottle move / self-update after dropping the PID
/// ledger: a launched game or Steam client — even one orphaned by a hard crash — leaves its wineserver
/// socket behind, so the gate still refuses to move a prefix out from under a live server (which corrupts it).
/// It's also how Silo can now QUIT while leaving Steam running — it no longer needs to own the PID to reason
/// about the bottle.
///
/// Fail-open on the path: a prefix that can't be `stat`'d (or has no socket anywhere) reports NOT live, so a
/// probe glitch can never wedge the user out of moving bottles or updating. Once a socket IS found, only a
/// definite "nobody holds the lock" downgrades it (see `isLockHeld`). The temp root Wine uses is build-dependent (upstream `/tmp`, some
/// builds honor `$TMPDIR`/`$XDG_RUNTIME_DIR`), so every plausible root is probed.
///
/// **Verified on-device 2026-08-04** against a live wineserver serving the real Steam bottle: the socket sat
/// at `/tmp/.wine-501/server-100000e-38b92fa/socket` — i.e. this CrossOver-sourced build uses **`/tmp`**, NOT
/// `$TMPDIR`, and its directory name matched `serverDirName` exactly, dev-hex and inode-hex. (`$TMPDIR` does
/// hold a `.wine-<uid>` directory, but it carries only a `bottle-<dev>-<ino>.lock` — a different, unrelated
/// file. Probing `/tmp` is what makes this work; do not "simplify" the candidate roots down to `$TMPDIR`.)
/// `BackendReportTests` re-checks this against the live bottle so it cannot silently rot.
public enum WineServerProbe {
    /// Whether a `wineserver` is live for `prefix` right now.
    public static func isLive(prefix: URL, fileManager: FileManager = .default) -> Bool {
        guard let dirName = serverDirName(for: prefix) else { return false }
        let uid = getuid()
        for root in candidateRoots() {
            let dir = root
                .appendingPathComponent(".wine-\(uid)", isDirectory: true)
                .appendingPathComponent(dirName, isDirectory: true)
            // Both pieces are required. The SOCKET, because the dir can linger after the server exits (and a
            // server that lost its socket isn't reachable anyway). The held LOCK, because the files outlive
            // the process: after a `kill -9` or a crash nothing removes them, and the bottle read live
            // forever — refusing bottle moves, self-updates and game removal, and making a stale Steam pid
            // look like a running client.
            guard fileManager.fileExists(atPath: dir.appendingPathComponent("socket").path) else { continue }
            if isLockHeld(at: dir.appendingPathComponent("lock").path) { return true }
        }
        return false
    }

    /// Whether some process (a `wineserver`) currently holds a write lock on the file at `path`.
    ///
    /// `F_GETLK` ASKS who holds the lock without taking it — no write, no connection, nothing the running
    /// server can notice. `F_UNLCK` in the reply means nobody holds it: the files are leftovers.
    ///
    /// Only a definite answer downgrades to "not live": if the file can't be opened or `fcntl` fails, the
    /// answer stays "live". The two mistakes don't cost the same — refusing a move is an annoyance, moving a
    /// prefix out from under a live server corrupts it. (`F_GETLK` never reports the CALLER's own locks, which
    /// is fine: Silo never takes a wineserver lock.)
    static func isLockHeld(at path: String) -> Bool {
        let fd = open(path, O_RDONLY)
        guard fd >= 0 else { return true }          // can't ask → assume live
        defer { close(fd) }
        var probe = flock()
        probe.l_type = Int16(F_WRLCK)               // "could I write-lock it?" — conflicts with any holder
        probe.l_whence = Int16(SEEK_SET)
        probe.l_start = 0
        probe.l_len = 0                             // the whole file
        guard fcntl(fd, F_GETLK, &probe) != -1 else { return true }
        return probe.l_type != Int16(F_UNLCK)
    }

    /// Whether ANY Silo bottle (the shared Steam bottle or any manual bottle) has a live wineserver — the
    /// relocation/update gate, since a move relocates them all together.
    public static func isAnyBottleLive(paths: AppPaths, fileManager: FileManager = .default) -> Bool {
        if isLive(prefix: paths.steamBottle, fileManager: fileManager) { return true }
        let manual = (try? fileManager.contentsOfDirectory(
            at: paths.manualBottlesDir, includingPropertiesForKeys: [.isDirectoryKey])) ?? []
        return manual.contains { isLive(prefix: $0, fileManager: fileManager) }
    }

    /// `server-<dev>-<ino>` (lowercase hex, matching Wine's own `%llx-%llx` naming) for the prefix dir, or
    /// nil if it can't be `stat`'d (a not-yet-created bottle → never live).
    static func serverDirName(for prefix: URL) -> String? {
        var info = stat()
        guard stat(prefix.path, &info) == 0 else { return nil }
        // Wine formats `(unsigned long long)st_dev` / `st_ino`; match that bit-for-bit.
        let dev = UInt64(bitPattern: Int64(info.st_dev))
        return "server-\(String(dev, radix: 16))-\(String(info.st_ino, radix: 16))"
    }

    /// The temp roots to probe for the wineserver socket, most-specific first, de-duplicated.
    private static func candidateRoots() -> [URL] {
        let env = ProcessInfo.processInfo.environment
        var raw: [String] = []
        if let x = env["XDG_RUNTIME_DIR"], !x.isEmpty { raw.append(x) }
        if let t = env["TMPDIR"], !t.isEmpty { raw.append(t) }
        raw.append("/tmp")
        var seen = Set<String>()
        return raw.compactMap { path in
            let norm = (path as NSString).standardizingPath
            guard seen.insert(norm).inserted else { return nil }
            return URL(fileURLWithPath: norm, isDirectory: true)
        }
    }
}
