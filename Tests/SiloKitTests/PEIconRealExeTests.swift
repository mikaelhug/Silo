import AppKit
import Foundation
import Testing
@testable import SiloKit

/// Runs `PEIcon` against a real Windows executable — the thing the unit tests can't fake, because the
/// question is precisely whether the parser copes with what real games ship.
///
/// Skipped unless `SILO_TEST_EXE` names a file, so a checkout without the game (or without the drive
/// mounted) still runs green. Point it at a game's `.exe`:
///
///     SILO_TEST_EXE="/…/BatmanAK.exe" swift test --filter PEIconReal
@Suite("PEIcon against a real executable")
struct PEIconRealExeTests {

    private var exe: URL? {
        guard let p = ProcessInfo.processInfo.environment["SILO_TEST_EXE"], !p.isEmpty,
              FileManager.default.fileExists(atPath: p) else { return nil }
        return URL(fileURLWithPath: p)
    }

    @Test("the executable's icon comes out, and AppKit can read it")
    func extractsFromRealExecutable() throws {
        guard let exe else {
            print("SILO_TEST_EXE not set or file missing — test skipped")
            return
        }
        let data = try Data(contentsOf: exe, options: .mappedIfSafe)
        print("file: \(data.count) bytes — \(exe.lastPathComponent)")

        let ico = PEIcon.icoData(fromExecutable: data)
        print("icoData: \(ico.map { "\($0.count) bytes" } ?? "nil")")
        let bytes = try #require(ico, "PEIcon extracted nothing: the parser is at fault")

        // The wrapper must be a real ICO: reserved 0, type 1, one image.
        #expect(bytes.count > 22)
        #expect([UInt8](bytes.prefix(6)) == [0, 0, 1, 0, 1, 0])

        // And AppKit has to be able to turn it into an icon — the step the shortcut and the tile need.
        let image = NSImage(data: bytes)
        print("NSImage: \(image.map { "\(Int($0.size.width))x\(Int($0.size.height))" } ?? "nil")")
        let loaded = try #require(image, "the ICO was built but AppKit can't read it")
        #expect(loaded.size.width >= 32)
    }
}
