import Foundation
import CryptoKit
import Testing
@testable import SiloKit

/// Wine's own `d3d10` (a representative slice of its real export list) vs GPTK's two-export stub.
private let wineD3D10Exports = [
    "D3D10CompileEffectFromMemory", "D3D10CreateBlob", "D3D10CreateDevice", "D3D10CreateDeviceAndSwapChain",
    "D3D10CreateEffectFromMemory", "D3D10CreateEffectPoolFromMemory", "D3D10ReflectShader",
]
private let gptkStubExports = ["D3D10CreateDevice", "D3D10CreateDeviceAndSwapChain"]

/// A wine runtime at `<runtimes>/<name>` whose 64-bit `d3d10.dll` exports `d3d10Exports` (nil: no
/// `d3d10.dll` at all). Returns its wine binary.
@discardableResult
private func makeRuntime(_ tmp: TempDir, _ name: String, d3d10Exports: [String]?) throws -> URL {
    let win = try tmp.makeDir("Silo/Runtimes/\(name)/lib/wine/x86_64-windows")
    try tmp.makeDir("Silo/Runtimes/\(name)/lib/wine/x86_64-unix")
    if let d3d10Exports {
        try PEFixture.withExports(d3d10Exports).write(to: win.appendingPathComponent("d3d10.dll"))
    }
    return try tmp.write("Silo/Runtimes/\(name)/bin/wine64", "#!/bin/sh")
}

@Suite("RuntimeIntegrity")
struct RuntimeIntegrityTests {

    @Test("exportedNames reads a PE's export table; empty without one; nil for a non-PE")
    func exportedNames() throws {
        let tmp = try TempDir(); defer { tmp.cleanup() }
        let pe = try PEFixture.write(PEFixture.withExports(gptkStubExports), into: tmp, "stub.dll")
        #expect(WindowsExecutable.exportedNames(of: pe) == Set(gptkStubExports))
        let none = try PEFixture.write(PEFixture.withExports([]), into: tmp, "none.dll")
        #expect(WindowsExecutable.exportedNames(of: none) == [])
        let junk = try tmp.write("junk.dll", "not a PE")
        #expect(WindowsExecutable.exportedNames(of: junk) == nil)
        #expect(WindowsExecutable.exportedNames(of: tmp.url.appendingPathComponent("missing.dll")) == nil)
    }

    @Test("The import walk still works after sharing the header parse with the export walk")
    func importsUnchanged() throws {
        let tmp = try TempDir(); defer { tmp.cleanup() }
        let exe = try PEFixture.write(
            PEFixture.withImports(magic: 0x20b, machine: 0x8664, imports: ["d3d11.dll", "KERNEL32.dll"]),
            into: tmp, "game.exe")
        #expect(WindowsExecutable.importedDLLs(of: exe) == ["d3d11.dll", "kernel32.dll"])
        let delayed = try PEFixture.write(
            PEFixture.withDelayImports(magic: 0x20b, machine: 0x8664, imports: ["d3d12.dll"]),
            into: tmp, "delayed.exe")
        #expect(WindowsExecutable.importedDLLs(of: delayed) == ["d3d12.dll"])
    }

    @Test("A runtime with GPTK's stub d3d10 is flagged; wine's own d3d10 is not")
    func detectsStub() throws {
        let tmp = try TempDir(); defer { tmp.cleanup() }
        let stubbed = try makeRuntime(tmp, "wine-stubbed", d3d10Exports: gptkStubExports)
        let clean = try makeRuntime(tmp, "wine-clean", d3d10Exports: wineD3D10Exports)
        #expect(RuntimeIntegrity.hasStubbedD3D10(wineBinary: stubbed))
        #expect(!RuntimeIntegrity.hasStubbedD3D10(wineBinary: clean))
    }

    @Test("A missing or unreadable d3d10 is 'don't know', never flagged")
    func failsOpen() throws {
        let tmp = try TempDir(); defer { tmp.cleanup() }
        let missing = try makeRuntime(tmp, "wine-missing", d3d10Exports: nil)
        #expect(!RuntimeIntegrity.needsRepair(wineBinary: missing))
        let junk = try makeRuntime(tmp, "wine-junk", d3d10Exports: nil)
        try tmp.write("Silo/Runtimes/wine-junk/lib/wine/x86_64-windows/d3d10.dll", "garbage")
        #expect(!RuntimeIntegrity.needsRepair(wineBinary: junk))
    }

    @Test("A clean base still needs repair while its DXMT clone carries the stub")
    func cloneCounts() throws {
        let tmp = try TempDir(); defer { tmp.cleanup() }
        let base = try makeRuntime(tmp, "wine-cx-26.2.0", d3d10Exports: wineD3D10Exports)
        #expect(!RuntimeIntegrity.needsRepair(wineBinary: base))
        try makeRuntime(tmp, "wine-cx-26.2.0-dxmt", d3d10Exports: gptkStubExports)
        #expect(RuntimeVariants.cloneWineBinary(of: base, backend: .dxmt).path
            == tmp.url.appendingPathComponent("Silo/Runtimes/wine-cx-26.2.0-dxmt/bin/wine64").path)
        #expect(RuntimeIntegrity.needsRepair(wineBinary: base))
    }

    @Test("overlayGPTK leaves wine's own d3d10 (dll + no .so) untouched")
    func overlaySkipsD3D10() throws {
        let tmp = try TempDir(); defer { tmp.cleanup() }
        let gptkWin = try tmp.makeDir("gptk/lib/wine/x86_64-windows")
        let gptkUnix = try tmp.makeDir("gptk/lib/wine/x86_64-unix")
        try tmp.makeDir("gptk/lib/external/D3DMetal.framework")
        try PEFixture.withExports(gptkStubExports).write(to: gptkWin.appendingPathComponent("d3d10.dll"))
        try tmp.write("gptk/lib/wine/x86_64-windows/d3d11.dll", "PE:d3d11")
        for stem in ["d3d10", "d3d11"] {
            try FileManager.default.createSymbolicLink(
                atPath: gptkUnix.appendingPathComponent("\(stem).so").path,
                withDestinationPath: "../../external/libd3dshared.dylib")
        }
        try tmp.write("gptk/lib/external/libd3dshared.dylib", "DYLIB")
        let wine = try makeRuntime(tmp, "wine", d3d10Exports: wineD3D10Exports)
        let layout = WineRuntimeLayout(wineBinary: wine)

        try GraphicsLinker().overlayGPTK(wineBinary: wine, gptkLibDir: gptkWin)

        // The rest of GPTK landed…
        #expect(FileManager.default.contentsEqual(
            atPath: layout.windowsModulesDir().appendingPathComponent("d3d11.dll").path,
            andPath: gptkWin.appendingPathComponent("d3d11.dll").path))
        // …but wine's d3d10 is still wine's, with no GPTK unix side beside it.
        #expect(!RuntimeIntegrity.hasStubbedD3D10(wineBinary: wine))
        let so = layout.unixModulesDir().appendingPathComponent("d3d10.so")
        #expect((try? FileManager.default.destinationOfSymbolicLink(atPath: so.path)) == nil)
        #expect(!FileManager.default.fileExists(atPath: so.path))
    }

    @Test("isGPTKModule excludes exactly d3d10, not its d3d10_1/d3d10core neighbours")
    func moduleFilter() {
        #expect(!GraphicsLinker.isGPTKModule("d3d10.dll"))
        #expect(!GraphicsLinker.isGPTKModule("D3D10.so"))
        #expect(GraphicsLinker.isGPTKModule("d3d10core.dll"))
        #expect(GraphicsLinker.isGPTKModule("d3d10_1.dll"))
        #expect(GraphicsLinker.isGPTKModule("d3d11.dll"))
        #expect(GraphicsLinker.isGPTKModule("dxgi.so"))
    }

    @Test("removeClones drops the variant clones and keeps the base")
    func removeClones() async throws {
        let tmp = try TempDir(); defer { tmp.cleanup() }
        try makeRuntime(tmp, "wine-cx-26.2.0", d3d10Exports: wineD3D10Exports)
        try makeRuntime(tmp, "wine-cx-26.2.0-dxmt", d3d10Exports: gptkStubExports)
        let paths = AppPaths(supportDir: tmp.url.appendingPathComponent("Silo"))
        try await RuntimeManager(paths: paths, runner: FakeProcessRunner()).removeClones(ofBase: "wine-cx-26.2.0")
        #expect(FileManager.default.fileExists(atPath: paths.runtimesDir.appendingPathComponent("wine-cx-26.2.0").path))
        #expect(!FileManager.default.fileExists(
            atPath: paths.runtimesDir.appendingPathComponent("wine-cx-26.2.0-dxmt").path))
    }
}

@MainActor
@Suite("Wine runtime repair")
struct WineRuntimeRepairTests {

    /// A fake `tar` that extracts a CLEAN runtime (wine's own d3d10) into `-C <staging>`.
    private func cleanExtractRunner() -> FakeProcessRunner {
        let fake = FakeProcessRunner()
        fake.onRun = { inv in
            guard inv.executable.lastPathComponent == "tar",
                  let i = inv.arguments.firstIndex(of: "-C"), i + 1 < inv.arguments.count else { return }
            let root = URL(fileURLWithPath: inv.arguments[i + 1])
            let win = root.appendingPathComponent("lib/wine/x86_64-windows")
            try? FileManager.default.createDirectory(at: win, withIntermediateDirectories: true)
            try? FileManager.default.createDirectory(
                at: root.appendingPathComponent("bin"), withIntermediateDirectories: true)
            FileManager.default.createFile(atPath: root.appendingPathComponent("bin/wine64").path,
                                           contents: Data("x".utf8))
            try? PEFixture.withExports(wineD3D10Exports).write(to: win.appendingPathComponent("d3d10.dll"))
        }
        return fake
    }

    /// Publish release `tag` of repo `repo` with a digest-verified archive at `archiveURL`.
    private func stubRelease(repo: String, tag: String, archiveURL: String) {
        let releases = #"[{"tag_name":"v0.9.0","name":"app","assets":[]},"#
            + #"{"tag_name":"\#(tag)","name":"Wine","assets":[{"name":"wine.tar.xz","browser_download_url":"\#(archiveURL)","size":1}]}]"#
        FakeURLProtocol.stub("https://api.github.com/repos/\(repo)/releases?per_page=15&page=1",
                             data: Data(releases.utf8))
        FakeURLProtocol.stub(archiveURL, data: Data("ARCHIVE".utf8))
        let digest = SHA256.hash(data: Data("ARCHIVE".utf8)).map { String(format: "%02x", $0) }.joined()
        FakeURLProtocol.stub("\(archiveURL).sha256", data: Data("\(digest)  wine.tar.xz\n".utf8))
    }

    @Test("reinstall re-downloads the SAME release, replaces the damaged tree, and drops its clones")
    func reinstallRepairs() async throws {
        let tmp = try TempDir(); defer { tmp.cleanup() }
        let wine = try makeRuntime(tmp, "wine-cx-26.2.0", d3d10Exports: gptkStubExports)
        try makeRuntime(tmp, "wine-cx-26.2.0-dxmt", d3d10Exports: gptkStubExports)
        #expect(RuntimeIntegrity.needsRepair(wineBinary: wine))
        stubRelease(repo: "acme/repair-wine", tag: "wine-cx-26.2.0", archiveURL: "https://e.com/repair.tar.xz")

        let paths = AppPaths(supportDir: tmp.url.appendingPathComponent("Silo"))
        let vm = RuntimeViewModel(
            manager: RuntimeManager(paths: paths, runner: cleanExtractRunner(),
                                    session: FakeURLProtocol.makeSession()),
            repo: "acme/repair-wine", defaultName: "wine-cx-26.2.0")

        #expect(await vm.reinstall("wine-cx-26.2.0"))
        #expect(!RuntimeIntegrity.needsRepair(wineBinary: wine))
        #expect(!FileManager.default.fileExists(
            atPath: paths.runtimesDir.appendingPathComponent("wine-cx-26.2.0-dxmt").path))
        #expect(vm.defaultName == "wine-cx-26.2.0")
        #expect(vm.statusMessage?.hasPrefix("Reinstalled") == true)
    }

    @Test("reinstall reports, and changes nothing, when the release is no longer published")
    func reinstallMissingRelease() async throws {
        let tmp = try TempDir(); defer { tmp.cleanup() }
        let wine = try makeRuntime(tmp, "wine-cx-26.1.0", d3d10Exports: gptkStubExports)
        stubRelease(repo: "acme/repair-gone", tag: "wine-cx-26.2.0", archiveURL: "https://e.com/gone.tar.xz")
        let paths = AppPaths(supportDir: tmp.url.appendingPathComponent("Silo"))
        let vm = RuntimeViewModel(
            manager: RuntimeManager(paths: paths, runner: cleanExtractRunner(),
                                    session: FakeURLProtocol.makeSession()),
            repo: "acme/repair-gone")

        #expect(await vm.reinstall("wine-cx-26.1.0") == false)
        #expect(vm.statusMessage?.contains("Couldn't find") == true)
        #expect(RuntimeIntegrity.needsRepair(wineBinary: wine))
    }

    @Test("reinstall is refused while something runs in a bottle")
    func reinstallBlocked() async throws {
        let tmp = try TempDir(); defer { tmp.cleanup() }
        let paths = AppPaths(supportDir: tmp.url.appendingPathComponent("Silo"))
        let fake = FakeProcessRunner()
        let vm = RuntimeViewModel(manager: RuntimeManager(paths: paths, runner: fake), repo: "acme/none")
        vm.blockedReason = { "Quit any running games and Steam first." }
        #expect(await vm.reinstall("wine-cx-26.2.0") == false)
        #expect(vm.statusMessage == "Quit any running games and Steam first.")
        #expect(fake.invocations.isEmpty)
    }

    @Test("bootstrap raises the repair prompt for a damaged default runtime, and not for a clean one")
    func bootstrapFlags() async throws {
        for (exports, expected) in [(gptkStubExports, true), (wineD3D10Exports, false)] {
            let tmp = try TempDir(); defer { tmp.cleanup() }
            let wine = try makeRuntime(tmp, "wine-cx-26.2.0", d3d10Exports: exports)
            let paths = AppPaths(supportDir: tmp.url.appendingPathComponent("Silo"))
            _ = try await ConfigStore(paths: paths).saveBackend(
                BackendConfig(wineBinaryPath: wine, wineRuntimeName: "wine-cx-26.2.0"))
            let env = AppEnvironment(paths: paths, runner: FakeProcessRunner(),
                                     updater: Updater(repo: "x/y", session: FakeURLProtocol.makeSession()),
                                     runtimeSession: FakeURLProtocol.makeSession(), rosettaInstalled: { true })
            await env.bootstrap()
            #expect(env.wineRuntimeNeedsRepair == expected)
        }
    }
}
