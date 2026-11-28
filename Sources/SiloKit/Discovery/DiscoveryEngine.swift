import Foundation

/// Parses a Steam library root (the Steam bottle's `steamapps`) for installed games.
///
/// Reads the primary `steamapps` directory plus any additional libraries listed in
/// `libraryfolders.vdf`, parses every `appmanifest_*.acf`, and returns the games sorted by name.
/// Unparseable manifests and missing extra libraries are skipped rather than failing the whole scan;
/// an *unreadable* primary library (permissions/IO) throws `libraryUnreadable` so the UI can say so.
public actor DiscoveryEngine {
    private let fileManager: FileManager
    private let manifestDecoder = AppManifestDecoder()
    private let libraryDecoder = LibraryFoldersDecoder()
    /// Upper bound on any single manifest/VDF we'll read into memory (see `discoverGames`/`collectLibraryRoots`).
    private let maxManifestBytes: Int

    public init(fileManager: FileManager = .default, maxManifestBytes: Int = 8 * 1024 * 1024) {
        self.fileManager = fileManager
        self.maxManifestBytes = maxManifestBytes
    }

    public enum DiscoveryError: Error, Sendable, Equatable {
        case steamDirNotFound(URL)
        /// The primary library exists but couldn't be listed (permissions/IO) — a real failure the UI
        /// should surface, unlike `steamDirNotFound` (a fresh bottle that has no library yet).
        case libraryUnreadable(URL)
    }

    /// Discover all games reachable from `steamRoot` (the primary Steam install directory). `bottlePrefix`
    /// is the Wine prefix Steam runs in: Steam under Wine writes its extra libraries as Windows paths
    /// (`D:\SteamLibrary`), which only the prefix's `dosdevices` can map back to the Mac.
    public func discoverGames(steamRoot: URL, bottlePrefix: URL? = nil) throws -> [SteamApp] {
        let primarySteamapps = steamRoot.appendingPathComponent("steamapps", isDirectory: true)
        guard fileManager.fileExists(atPath: primarySteamapps.path) else {
            throw DiscoveryError.steamDirNotFound(primarySteamapps)
        }

        let libraryRoots = collectLibraryRoots(primarySteamRoot: steamRoot, bottlePrefix: bottlePrefix)

        var apps: [SteamApp] = []
        var seen = Set<Int>()
        for (index, root) in libraryRoots.enumerated() {
            // Skip shared system packages (Steamworks Common Redistributables, runtimes, tools): Steam
            // aren't games (see `SteamApp.isSharedSystemApp`), and show only apps Steam reports as actually
            // INSTALLED — a title mid-download or mid-uninstall has no complete files, so listing it as
            // playable just produces a launch that fails on a missing executable.
            for app in try scanLibrary(root: root, required: index == 0)
            where !app.isSharedSystemApp && app.isFullyInstalled && seen.insert(app.appID).inserted {
                apps.append(app)
            }
        }
        return apps.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    // MARK: - Internals

    /// Primary library + every other library in `libraryfolders.vdf`, de-duplicated: host-absolute paths as
    /// they are, Windows-style ones (what Steam under Wine writes, e.g. a library on an external drive added
    /// in Steam's Storage settings) through the bottle's `dosdevices` drive symlinks.
    private func collectLibraryRoots(primarySteamRoot: URL, bottlePrefix: URL?) -> [URL] {
        var roots: [URL] = [primarySteamRoot]
        var seenPaths = Set([primarySteamRoot.standardizedFileURL.path])

        let steamapps = primarySteamRoot.appendingPathComponent("steamapps", isDirectory: true)
        let vdf = steamapps.appendingPathComponent("libraryfolders.vdf")
        // Bound the whole-file read like `scanLibrary` does for appmanifests — a real `libraryfolders.vdf`
        // is a few KB; a pathologically large (corrupt/hostile) one shouldn't be slurped into memory.
        let vdfSize = (try? vdf.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
        if vdfSize <= maxManifestBytes,
           let text = try? String(contentsOf: vdf, encoding: .utf8),
           let folders = try? libraryDecoder.decode(text: text) {
            for folder in folders {
                let resolved: URL?
                if folder.rawPath.hasPrefix("/") {
                    resolved = folder.path.standardizedFileURL
                } else if let bottlePrefix {
                    resolved = hostURL(forWindowsPath: folder.rawPath, bottlePrefix: bottlePrefix)
                } else {
                    resolved = nil
                }
                if let resolved, seenPaths.insert(resolved.path).inserted {
                    roots.append(resolved)
                }
            }
        }
        return roots
    }

    /// `D:\Games\SteamLibrary` → (`d`, `Games/SteamLibrary`); nil for anything that isn't a drive path.
    static func splitWindowsPath(_ path: String) -> (drive: Character, rest: String)? {
        let chars = Array(path)
        guard chars.count >= 2, chars[1] == ":", chars[0].isASCII, chars[0].isLetter,
              let drive = chars[0].lowercased().first else { return nil }
        // Either separator, and a run of them collapses (an un-unescaped `\\` must not become `//`).
        let rest = String(chars[2...])
            .split(whereSeparator: { $0 == "\\" || $0 == "/" })
            .joined(separator: "/")
        return (drive, rest)
    }

    /// The Mac location of a Windows drive path, via `<prefix>/dosdevices/<drive>:` — the symlink Wine
    /// itself uses for that drive letter (`c:` → `../drive_c`, `z:` → `/`, or a mapped volume). nil when the
    /// path isn't a drive path or the bottle has no such drive.
    func hostURL(forWindowsPath path: String, bottlePrefix: URL) -> URL? {
        guard let (drive, rest) = Self.splitWindowsPath(path) else { return nil }
        let link = bottlePrefix.appendingPathComponent("dosdevices", isDirectory: true)
            .appendingPathComponent("\(drive):")
        guard let target = try? fileManager.destinationOfSymbolicLink(atPath: link.path) else { return nil }
        let base = target.hasPrefix("/")
            ? URL(fileURLWithPath: target, isDirectory: true)
            : link.deletingLastPathComponent().appendingPathComponent(target, isDirectory: true)
        return (rest.isEmpty ? base : base.appendingPathComponent(rest, isDirectory: true)).standardizedFileURL
    }

    /// `required` marks the primary library: a listing failure there throws `libraryUnreadable` (the UI
    /// surfaces it); extra libraries from `libraryfolders.vdf` keep the documented skip-on-missing behavior.
    private func scanLibrary(root: URL, required: Bool) throws -> [SteamApp] {
        let steamapps = root.appendingPathComponent("steamapps", isDirectory: true)
        let entries: [URL]
        do {
            entries = try fileManager.contentsOfDirectory(at: steamapps, includingPropertiesForKeys: nil)
        } catch {
            if required { throw DiscoveryError.libraryUnreadable(steamapps) }
            return []
        }

        var apps: [SteamApp] = []
        for entry in entries
        where entry.lastPathComponent.hasPrefix("appmanifest_") && entry.pathExtension == "acf" {
            // Skip a pathologically large file: the tokenizer reads the whole manifest into memory, and a
            // real appmanifest is a few KB — anything over the cap isn't a manifest worth parsing.
            let size = (try? entry.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
            guard size <= maxManifestBytes else { continue }
            guard let text = try? String(contentsOf: entry, encoding: .utf8),
                  let app = try? manifestDecoder.decode(text: text, libraryPath: root) else { continue }
            apps.append(app)
        }
        return apps
    }
}
