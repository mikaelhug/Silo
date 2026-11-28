import Foundation
import Darwin

/// `Foundation.Process`-backed `ProcessRunning`.
///
/// `run` redirects child output to temp files (instead of pipes) to avoid pipe-buffer deadlock and
/// keep everything local to one background closure (Swift 6 concurrency-clean). The provided
/// environment is merged onto the current process environment so `PATH` etc. are preserved while
/// callers override `WINEPREFIX`, `WINEESYNC`, …
public struct SystemProcessRunner: ProcessRunning {
    public init() {}

    public func run(
        executable: URL,
        arguments: [String],
        environment: [String: String],
        currentDirectory: URL?
    ) async throws -> ProcessResult {
        try await withCheckedThrowingContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                do {
                    let result = try Self.runSync(
                        executable: executable, arguments: arguments,
                        environment: environment, currentDirectory: currentDirectory
                    )
                    continuation.resume(returning: result)
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
    }

    @discardableResult
    public func spawnDetached(
        executable: URL,
        arguments: [String],
        environment: [String: String],
        currentDirectory: URL?,
        logURL: URL
    ) async throws -> Int32 {
        try await withCheckedThrowingContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                do {
                    let pid = try Self.spawnSync(
                        executable: executable, arguments: arguments,
                        environment: environment, currentDirectory: currentDirectory, logURL: logURL
                    )
                    continuation.resume(returning: pid)
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
    }

    public func isRunning(pid: Int32) -> Bool {
        guard pid > 0 else { return false }
        // kill(pid, 0): 0 → alive & signalable; EPERM → alive but not ours; ESRCH → gone.
        if kill(pid, 0) == 0 { return true }
        return errno == EPERM
    }

    public func terminate(pid: Int32) {
        guard pid > 0 else { return }
        kill(pid, SIGTERM)
    }

    // MARK: - Synchronous workers (run on a background queue)

    /// Loader-injection vectors stripped from the FINAL environment — both the inherited ambient env AND
    /// Silo's overrides — so neither a hostile ambient env nor a user's `EnvFlags.extra` escape hatch can
    /// force a dylib into the wine child. We do NOT strip `DYLD_FALLBACK_LIBRARY_PATH`/
    /// `DYLD_FALLBACK_FRAMEWORK_PATH` — Silo sets those explicitly (they only add *fallback* search paths,
    /// not forced loads), and Silo never legitimately sets a denylisted key, so stripping it is loss-free.
    static let injectionDenylist: Set<String> = ["DYLD_INSERT_LIBRARIES", "DYLD_FORCE_FLAT_NAMESPACE"]

    /// Dropped from the INHERITED environment only — an explicit override (a user's `EnvFlags.extra`, for
    /// deliberate debugging) still goes through. They only arrive when Silo itself was started from a shell
    /// (Terminal, `Scripts/dev.sh`, Xcode), so a Finder launch never had them — but the wine child's
    /// behaviour shouldn't depend on how Silo was opened:
    /// - `DYLD_LIBRARY_PATH`: dyld consults it BEFORE the system paths and ahead of the fallback list, so it
    ///   silently defeats `Silo.siloDyldFallback` (which keeps `/usr/local/lib` out on purpose).
    /// - Core Animation debug switches (Xcode's shell exports them): D3DMetal configures its `CAMetalLayer`
    ///   off the main thread, the assertion makes Core Animation `abort()` while holding its transaction
    ///   lock, and the game's main thread then blocks on it forever — a transparent window.
    static let inheritedDenylist: Set<String> = [
        "DYLD_LIBRARY_PATH", "CA_ASSERT_MAIN_THREAD_TRANSACTIONS", "CA_DEBUG_TRANSACTIONS",
    ]

    static func mergedEnvironment(
        _ overrides: [String: String],
        inherited: [String: String] = ProcessInfo.processInfo.environment
    ) -> [String: String] {
        var env = inherited
        for key in inheritedDenylist { env[key] = nil }    // before the overrides → an explicit one wins
        for (key, value) in overrides { env[key] = value }
        for key in injectionDenylist { env[key] = nil }   // applied LAST → also strips a user-set override
        return env
    }

    private static func runSync(
        executable: URL, arguments: [String],
        environment: [String: String], currentDirectory: URL?
    ) throws -> ProcessResult {
        let fileManager = FileManager.default
        let tmp = fileManager.temporaryDirectory
        let outURL = tmp.appendingPathComponent("silo-out-\(UUID().uuidString)")
        let errURL = tmp.appendingPathComponent("silo-err-\(UUID().uuidString)")
        fileManager.createFile(atPath: outURL.path, contents: nil)
        fileManager.createFile(atPath: errURL.path, contents: nil)
        defer {
            try? fileManager.removeItem(at: outURL)
            try? fileManager.removeItem(at: errURL)
        }

        let outHandle = try FileHandle(forWritingTo: outURL)
        let errHandle = try FileHandle(forWritingTo: errURL)
        defer { try? outHandle.close(); try? errHandle.close() }   // also closes if process.run() throws

        let process = Process()
        process.executableURL = executable
        process.arguments = arguments
        process.environment = mergedEnvironment(environment)
        if let currentDirectory { process.currentDirectoryURL = currentDirectory }
        process.standardOutput = outHandle
        process.standardError = errHandle

        do { try process.run() } catch { throw Rosetta.translating(error) }
        process.waitUntilExit()

        let outData = (try? Data(contentsOf: outURL)) ?? Data()
        let errData = (try? Data(contentsOf: errURL)) ?? Data()
        return ProcessResult(exitCode: process.terminationStatus, standardOutput: outData, standardError: errData)
    }

    private static func spawnSync(
        executable: URL, arguments: [String],
        environment: [String: String], currentDirectory: URL?, logURL: URL
    ) throws -> Int32 {
        let fileManager = FileManager.default
        try fileManager.createDirectory(
            at: logURL.deletingLastPathComponent(), withIntermediateDirectories: true
        )
        if !fileManager.fileExists(atPath: logURL.path) {
            fileManager.createFile(atPath: logURL.path, contents: nil)
        }
        let logHandle = try FileHandle(forWritingTo: logURL)
        defer { try? logHandle.close() }   // also closes if process.run() throws
        logHandle.seekToEndOfFile()

        let process = Process()
        process.executableURL = executable
        process.arguments = arguments
        process.environment = mergedEnvironment(environment)
        if let currentDirectory { process.currentDirectoryURL = currentDirectory }
        process.standardOutput = logHandle
        process.standardError = logHandle

        // Detached: we do not waitUntilExit. On macOS a child outlives its parent unless explicitly
        // signalled, so the game keeps running after Silo quits. The child dup's the log fd at spawn,
        // so closing our handle afterward is safe.
        do { try process.run() } catch { throw Rosetta.translating(error) }
        return process.processIdentifier
    }
}
