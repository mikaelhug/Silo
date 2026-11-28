import Foundation
@testable import SiloKit

/// A fake LIVE `wineserver` for `prefix`: its `socket` file plus a genuinely HELD POSIX lock on `lock`, so
/// `WineServerProbe.isLive(prefix:)` reports it live. Creates the prefix dir if needed (so it can be
/// `stat`'d for its dev+inode). Returns a cleanup closure; `removeWineServerSocket(for:)` also cleans up.
///
/// The lock must be held because the probe asks WHO holds it — leftover files alone (a `kill -9`'d server)
/// must not read as a live bottle.
@discardableResult
func makeWineServerSocket(for prefix: URL) throws -> () -> Void {
    let held = try holdWineServerLock(for: prefix)
    return { held.release() }
}

/// Remove the fake `wineserver` for `prefix` (the inverse of `makeWineServerSocket`) — releases its lock
/// holder and deletes the directory, so a test can flip a bottle from live back to dead.
func removeWineServerSocket(for prefix: URL) {
    guard let dir = wineServerDir(for: prefix) else { return }
    HeldWineServers.shared.take(dir)?.unlock()
    try? FileManager.default.removeItem(at: dir)
}

/// The pieces of a fake live server, so a test can drop the LOCK while leaving the files on disk — exactly
/// the state a `kill -9`'d wineserver leaves behind, which the probe has to reject.
struct HeldWineServer {
    let dir: URL?
    /// The process holding the lock. It HAS to be a separate one: `F_GETLK` never reports the caller's own
    /// locks, so a lock taken by the test process would read as free. (Test-only `Foundation.Process`: the
    /// production rule routes execution through `ProcessRunning`, but this child IS the fake wineserver.)
    let holder: Process?
    /// Closing this tells the holder to exit; see `holdWineServerLock`.
    let leash: FileHandle?

    /// Drop the lock without touching the files on disk.
    func unlock() {
        try? leash?.close()
        guard let holder, holder.isRunning else { return }
        holder.terminate()
        holder.waitUntilExit()
    }

    /// Drop the lock and remove the directory.
    func release() {
        if let dir { _ = HeldWineServers.shared.take(dir) }
        unlock()
        if let dir { try? FileManager.default.removeItem(at: dir) }
    }
}

/// Keeps every held fake server reachable by its directory, so a caller that discards
/// `makeWineServerSocket`'s closure (`setSteamReady`) can still release it via `removeWineServerSocket`,
/// and the holder's lifetime never depends on when Swift drops a temporary.
/// `@unchecked Sendable` is safe here: test-only, and every access goes through `lock`.
final class HeldWineServers: @unchecked Sendable {
    static let shared = HeldWineServers()
    private let lock = NSLock()
    private var byPath: [String: HeldWineServer] = [:]

    func put(_ server: HeldWineServer, at dir: URL) {
        lock.lock(); let previous = byPath.updateValue(server, forKey: dir.path); lock.unlock()
        previous?.unlock()
    }

    func take(_ dir: URL) -> HeldWineServer? {
        lock.lock(); defer { lock.unlock() }
        return byPath.removeValue(forKey: dir.path)
    }
}

private func wineServerDir(for prefix: URL) -> URL? {
    guard let dirName = WineServerProbe.serverDirName(for: prefix) else { return nil }
    let root = URL(
        fileURLWithPath: ProcessInfo.processInfo.environment["TMPDIR"] ?? "/tmp", isDirectory: true)
    return root.appendingPathComponent(".wine-\(getuid())", isDirectory: true)
        .appendingPathComponent(dirName, isDirectory: true)
}

@discardableResult
func holdWineServerLock(for prefix: URL) throws -> HeldWineServer {
    try FileManager.default.createDirectory(at: prefix, withIntermediateDirectories: true)
    guard let dir = wineServerDir(for: prefix) else {
        return HeldWineServer(dir: nil, holder: nil, leash: nil)
    }
    // 0700, the way Wine creates it. The path is the machine's REAL TMPDIR, shared with any CrossOver/Wine
    // install, which refuses to take its lock in a world-readable `.wine-<uid>` ("The configuration file
    // must be locked first"); a default-0755 directory made here broke it until deleted by hand.
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true,
                                            attributes: [.posixPermissions: 0o700])
    // …and repair one an older fixture already left at 0755 (createDirectory doesn't touch an existing dir).
    try FileManager.default.setAttributes([.posixPermissions: 0o700],
                                          ofItemAtPath: dir.deletingLastPathComponent().path)
    FileManager.default.createFile(atPath: dir.appendingPathComponent("socket").path, contents: Data())
    let lockPath = dir.appendingPathComponent("lock").path

    // Python's `fcntl.lockf` is the same POSIX fcntl lock wineserver takes (Perl's `flock` is a BSD lock
    // `F_GETLK` cannot see; `flock(1)` is absent on macOS). The child announces readiness, then holds until
    // its stdin closes — when the test releases it, and even if the test process is killed, so a forgotten
    // holder can never hang `swift test`. The kernel drops the lock when it dies, as for a killed wineserver.
    let holder = Process()
    holder.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
    holder.arguments = ["-c", """
        import fcntl, sys
        handle = open(sys.argv[1], 'a+')
        fcntl.lockf(handle, fcntl.LOCK_EX | fcntl.LOCK_NB)
        print('locked', flush=True)
        sys.stdin.read()
        """, lockPath]
    let ready = Pipe()
    let leash = Pipe()
    holder.standardOutput = ready
    holder.standardInput = leash
    try holder.run()

    // Wait for the child to confirm the lock is held — probing before that would race it.
    var confirmation = Data()
    while confirmation.isEmpty, holder.isRunning {
        confirmation = ready.fileHandleForReading.availableData
    }
    guard !confirmation.isEmpty else {
        throw NSError(domain: "WineServerFixture", code: 1, userInfo: [
            NSLocalizedDescriptionKey: "the lock holder exited before taking the lock on \(lockPath)"])
    }
    let server = HeldWineServer(dir: dir, holder: holder, leash: leash.fileHandleForWriting)
    HeldWineServers.shared.put(server, at: dir)
    return server
}
