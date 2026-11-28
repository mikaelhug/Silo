import Foundation

/// Detects wine runtimes that an older Silo's GPTK overlay damaged, so they can be repaired.
///
/// Before `GraphicsLinker.isGPTKModule` excluded it, the GPTK overlay copied GPTK's stub `d3d10.dll` over
/// wine's own, IN PLACE in the base runtime. The stub exports only the two device-creation entry points and
/// returns `E_FAIL` from both. DXVK launches run on that same base, and the DXMT clone is copied from it, so
/// every backend lost wine's real `d3d10`: D3D10.0 games failed on DXMT and DXVK, and a game importing the
/// effects API (`D3D10CreateEffectFromMemory` and the rest) couldn't load at all.
///
/// The original file is gone from the tree (`replace` deletes before it copies), and the archive it came
/// from is deleted after install, so the only provenance-clean repair is re-downloading the runtime.
/// Fresh runtimes never get the stub, so this check goes quiet once a repair has run.
public enum RuntimeIntegrity {
    /// An export wine's `d3d10` has and GPTK's stub lacks: the start of the effects API, which the stub
    /// never carried. Checking for a real export rather than comparing bytes to a GPTK build means the probe
    /// needs no GPTK installed and works for whichever GPTK version did the overlay.
    static let wineD3D10Export = "D3D10CreateEffectFromMemory"

    /// Whether the runtime of `wineBinary` carries GPTK's stub `d3d10.dll` in place of wine's own. True
    /// only on a confirmed stub: the 64-bit `d3d10.dll` parses as a PE and its export table lacks wine's
    /// effects API. A missing or unparsable file is "don't know" and answers false, so a launch or a prompt
    /// never hangs on a file Silo couldn't read. (GPTK is 64-bit only, so the i386 tree was never touched.)
    public static func hasStubbedD3D10(wineBinary: URL) -> Bool {
        let dll = WineRuntimeLayout(wineBinary: wineBinary).windowsModulesDir()
            .appendingPathComponent("d3d10.dll")
        guard let exports = WindowsExecutable.exportedNames(of: dll) else { return false }
        return !exports.contains(wineD3D10Export)
    }

    /// Whether the installed wine at `wineBinary` needs a repair: the base itself or any variant clone
    /// derived from it carries the stub. A clone copied from a damaged base keeps the stub after the base is
    /// re-downloaded, so it counts on its own (and the repair drops it).
    public static func needsRepair(wineBinary: URL) -> Bool {
        if hasStubbedD3D10(wineBinary: wineBinary) { return true }
        return GraphicsBackend.allCases.contains { backend in
            backend != .gptk
                && hasStubbedD3D10(wineBinary: RuntimeVariants.cloneWineBinary(of: wineBinary, backend: backend))
        }
    }
}
