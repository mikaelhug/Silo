import Foundation
import Testing
@testable import SiloKit

@Suite("DiscoveryEngine")
struct DiscoveryEngineTests {

    /// Build a temp Steam tree with the given manifests under `<root>/steamapps`.
    private func makeSteamRoot(_ tmp: TempDir, named: String, manifests: [String]) throws -> URL {
        let root = try tmp.makeDir(named)
        for fixture in manifests {
            try tmp.write("\(named)/steamapps/\(fixture)", try FixtureLoader.text(fixture))
        }
        return root
    }

    @Test("Discovers games from the primary library, sorted by name")
    func primaryLibrary() async throws {
        let tmp = try TempDir()
        let steamRoot = try makeSteamRoot(tmp, named: "Steam",
                                          manifests: ["appmanifest_220.acf", "appmanifest_570.acf"])
        let apps = try await DiscoveryEngine().discoverGames(steamRoot: steamRoot)
        #expect(apps.map(\.name) == ["Dota 2", "Half-Life 2"])     // alphabetical
        #expect(apps.first(where: { $0.appID == 220 })?.libraryPath == steamRoot)
    }

    @Test("Includes additional libraries from libraryfolders.vdf")
    func additionalLibraries() async throws {
        let tmp = try TempDir()
        let steamRoot = try makeSteamRoot(tmp, named: "Steam", manifests: ["appmanifest_220.acf"])
        let secondRoot = try makeSteamRoot(tmp, named: "Lib2", manifests: ["appmanifest_570.acf"])

        let vdf = """
        "libraryfolders"
        {
            "0" { "path" "\(steamRoot.path)" "apps" { "220" "1" } }
            "1" { "path" "\(secondRoot.path)" "apps" { "570" "1" } }
        }
        """
        try tmp.write("Steam/steamapps/libraryfolders.vdf", vdf)

        let apps = try await DiscoveryEngine().discoverGames(steamRoot: steamRoot)
        #expect(Set(apps.map(\.appID)) == [220, 570])
        #expect(apps.first(where: { $0.appID == 570 })?.libraryPath.standardizedFileURL == secondRoot.standardizedFileURL)
    }

    @Test("an oversized libraryfolders.vdf is skipped (not slurped into memory); its extra libraries are ignored")
    func oversizedLibraryFoldersSkipped() async throws {
        let tmp = try TempDir()
        let steamRoot = try makeSteamRoot(tmp, named: "Steam", manifests: ["appmanifest_220.acf"])
        let secondRoot = try makeSteamRoot(tmp, named: "Lib2", manifests: ["appmanifest_570.acf"])
        let vdf = """
        "libraryfolders"
        {
            "0" { "path" "\(steamRoot.path)" "apps" { "220" "1" } }
            "1" { "path" "\(secondRoot.path)" "apps" { "570" "1" } }
        }
        """ + String(repeating: "\n", count: 150_000)   // pad the VDF past the cap below (whitespace is ignored)
        try tmp.write("Steam/steamapps/libraryfolders.vdf", vdf)

        // Cap between the small primary manifest and the padded VDF: the VDF is over-cap, so it's not read.
        let apps = try await DiscoveryEngine(maxManifestBytes: 100_000).discoverGames(steamRoot: steamRoot)
        #expect(apps.map(\.appID) == [220])   // only the primary library — the oversized VDF's extra lib is ignored
    }

    @Test("Skips malformed manifests without failing the scan")
    func skipsMalformed() async throws {
        let tmp = try TempDir()
        let steamRoot = try makeSteamRoot(tmp, named: "Steam",
                                          manifests: ["appmanifest_220.acf", "appmanifest_malformed.acf"])
        let apps = try await DiscoveryEngine().discoverGames(steamRoot: steamRoot)
        #expect(apps.map(\.appID) == [220])
    }

    @Test("Throws libraryUnreadable when the primary steamapps exists but can't be listed")
    func unreadablePrimaryLibrary() async throws {
        let tmp = try TempDir(); defer { tmp.cleanup() }
        let steamRoot = try makeSteamRoot(tmp, named: "Steam", manifests: ["appmanifest_220.acf"])
        let steamapps = steamRoot.appendingPathComponent("steamapps")
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: steamapps.path)
        defer {
            try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: steamapps.path)
        }
        await #expect(throws: DiscoveryEngine.DiscoveryError.libraryUnreadable(steamapps)) {
            try await DiscoveryEngine().discoverGames(steamRoot: steamRoot)
        }
    }

    @Test("Throws when the steamapps directory is missing")
    func missingSteamapps() async throws {
        let tmp = try TempDir()
        let steamRoot = try tmp.makeDir("EmptySteam")
        await #expect(throws: DiscoveryEngine.DiscoveryError.self) {
            try await DiscoveryEngine().discoverGames(steamRoot: steamRoot)
        }
    }

    @Test("Excludes shared system packages (Steamworks Common Redistributables, LastOwner 0)")
    func excludesRedistributables() async throws {
        let tmp = try TempDir()
        // A real owned game (220) alongside the auto-installed redistributables package (228980).
        let steamRoot = try makeSteamRoot(tmp, named: "Steam",
            manifests: ["appmanifest_220.acf", "appmanifest_228980.acf"])
        let apps = try await DiscoveryEngine().discoverGames(steamRoot: steamRoot)
        #expect(apps.map(\.appID) == [220])                       // 228980 hidden — not a game
        #expect(!apps.contains { $0.name == "Steamworks Common Redistributables" })
    }

    // MARK: - Windows-style libraries (Steam under Wine; ported from the Dino0005/Silo fork, c7d2ff5)

    @Test("a Windows-style library is found through the bottle's dosdevices drive symlink")
    func windowsLibraryViaDosdevices() async throws {
        let tmp = try TempDir()
        let prefix = try tmp.makeDir("Bottle")
        let steamRoot = try makeSteamRoot(tmp, named: "Bottle/drive_c/Steam", manifests: ["appmanifest_220.acf"])
        let external = try makeSteamRoot(tmp, named: "Volumes/Ext/SteamLibrary",
                                         manifests: ["appmanifest_570.acf"])
        let dosdevices = try tmp.makeDir("Bottle/dosdevices")
        let fm = FileManager.default
        try fm.createSymbolicLink(atPath: dosdevices.appendingPathComponent("c:").path,
                                  withDestinationPath: "../drive_c")   // relative, as wine writes it
        try fm.createSymbolicLink(atPath: dosdevices.appendingPathComponent("e:").path,
                                  withDestinationPath: tmp.url.appendingPathComponent("Volumes/Ext").path)
        // What Steam under Wine actually writes: its own library as C:\…, the external one as E:\….
        let vdf = """
        "libraryfolders"
        {
            "0" { "path" "C:\\\\Steam" }
            "1" { "path" "E:\\\\SteamLibrary" }
            "2" { "path" "Q:\\\\NoSuchDrive" }
        }
        """
        try tmp.write("Bottle/drive_c/Steam/steamapps/libraryfolders.vdf", vdf)

        let apps = try await DiscoveryEngine().discoverGames(steamRoot: steamRoot, bottlePrefix: prefix)
        #expect(apps.map(\.appID).sorted() == [220, 570])    // C:\Steam de-duplicates onto the primary
        #expect(apps.first { $0.appID == 570 }?.libraryPath.standardizedFileURL.path
                == external.standardizedFileURL.path)

        // Without the prefix there's no way to map a drive letter: only the primary library is read.
        let primaryOnly = try await DiscoveryEngine().discoverGames(steamRoot: steamRoot)
        #expect(primaryOnly.map(\.appID) == [220])
    }

    @Test("drive-path parsing", arguments: [
        ("D:\\SteamLibrary", "d", "SteamLibrary"),
        ("e:\\Games\\Steam Library\\", "e", "Games/Steam Library"),
        ("Z:\\", "z", ""),
    ])
    func splitWindowsPath(input: String, drive: String, rest: String) {
        let split = DiscoveryEngine.splitWindowsPath(input)
        #expect(split.map { String($0.drive) } == drive)
        #expect(split?.rest == rest)
    }

    @Test("non-drive paths aren't Windows drive paths", arguments: ["/Volumes/Ext", "SteamLibrary", "1:\\x", ""])
    func notWindowsPath(input: String) {
        #expect(DiscoveryEngine.splitWindowsPath(input) == nil)
    }
}
