import Foundation
import Testing

/// `Scripts/platform-version.sh` reads the deployment target out of `Package.swift` with a `sed` pattern,
/// so the linker's `-platform_version` minos can never disagree with what SwiftPM compiled for. If
/// `Package.swift`'s `platforms:` line ever changes shape, the script fails the app build — this test
/// catches that drift at `swift test` time instead.
@Suite("platform-version.sh ↔ Package.swift")
struct PlatformVersionScriptTests {
    private var repoRoot: URL {
        URL(fileURLWithPath: #filePath)   // Tests/SiloKitTests/PlatformVersionScriptTests.swift
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    }

    @Test("Package.swift's platforms line still has the single-macOS shape the script parses")
    func packagePlatformsParsable() throws {
        let text = try String(contentsOf: repoRoot.appendingPathComponent("Package.swift"), encoding: .utf8)
        // Same pattern as the script: `platforms: [.macOS(.v<N>)` on one line.
        let match = text.firstMatch(of: /platforms: \[\.macOS\(\.v([0-9]+)\)/)
        #expect(match != nil)
    }

    @Test("both app-building scripts link with the recorded SDK")
    func scriptsSourceIt() throws {
        for script in ["build-app.sh", "dev.sh"] {
            let text = try String(contentsOf: repoRoot.appendingPathComponent("Scripts/\(script)"),
                                  encoding: .utf8)
            #expect(text.contains(". ./Scripts/platform-version.sh"), "\(script)")
            #expect(text.contains("\"${PLATFORM_VERSION[@]}\""), "\(script)")
        }
    }
}
