import Foundation

/// Detects when the requested translation layer (GPTK / D3DMetal **or** DXMT) did NOT drive a launch and
/// wine silently fell back to its own `wined3d` (which can't create a modern D3D device on Apple Silicon).
/// This is the guardrail for the exact failure class that previously went unnoticed: the launch "succeeds"
/// (a process spawns), the status bar says "Launched …", but graphics never came up on the chosen backend.
///
/// Detection is a pure parse over the game's launch log, so it unit-tests with fixture text and no runtime.
public enum GraphicsFallback: Sendable {
    public enum Status: Sendable, Equatable {
        case engaged    // POSITIVE proof the requested backend created its device — a later stray wined3d
                        // line is then noise, not a fallback. Only DXMT logs such a line; GPTK/D3DMetal
                        // success is SILENT (a healthy GPTK launch is confirmed only by the absence of the
                        // fallback signatures below), so a GPTK launch never reaches `.engaged`.
        case fallback   // the backend didn't engage — wine's own wined3d was left driving d3d1x (and, for
                        // the titles this happens to, then fails to create the device)
        case unknown    // no decisive signal (a working launch, a d3d9/OpenGL game, or not yet logged)
    }

    /// Signatures that POSITIVELY confirm the backend created its device, so a later benign wined3d line can't
    /// produce a false fallback. Every string here is **observed in a real launch log on this machine**
    /// (2026-08-04) — the two Metal entries previously were not, and both were wrong.
    static func engagementSignatures(_ backend: GraphicsBackend) -> [String] {
        switch backend {
        // GPTK/D3DMetal emits no log line of its own, but it does not run silently: it presents a SPOOFED
        // adapter — D3D apps expect a known desktop vendor — whose DXGI description is "AMD Compatibility
        // Mode". Any engine that logs its adapter therefore prints it, and only D3DMetal produces it: wined3d
        // on this stack reports the real Metal GPU ("Apple M4 Pro"). Captured verbatim from Bloons TD 6:
        //     Renderer: AMD Compatibility Mode (ID=0x66af)   [Vendor: ATI]
        // Positive-only, so a game that never logs its adapter just stays `.unknown` — never a false failure.
        case .gptk: ["AMD Compatibility Mode"]
        // DXMT is a DXVK FORK and inherits its logger, so it prints DXVK's wording — NOT the
        // "DXMT: created Metal device" string this used to look for, which occurs zero times in a real,
        // working DXMT log (feature level 11_1, device created). That invented signature meant DXMT
        // engagement was never once detected. Both real lines are matched; the substrings stop before the
        // level so any level counts.
        case .dxmt: ["Using feature level D3D_FEATURE_LEVEL",
                     "Maximum supported feature level: D3D_FEATURE_LEVEL"]
        // DXVK: ONLY the d3d11 feature-level line, which `D3D11CoreCreateDevice` logs after the device is
        // actually created. The substring stops before the level so any level counts, and before the
        // `D3D11CoreCreateDevice`/`D3D11InternalCreateDevice` prefix, which differs across versions.
        //
        // `Device properties:` was ALSO listed here, on the reasoning that DXVK logs it only after
        // `vkCreateDevice` succeeds. **That was wrong, and a real failing log disproves it**: DXVK prints its
        // whole adapter report — `Device properties:`, `Enabled device extensions:`, `Device features:`,
        // `Queue families:` — while ENUMERATING, before it ever tries to create the device. Because
        // `classify` gives engagement precedence, that marker made a hard failure ("DxvkAdapter: Failed to
        // create device", MoltenVK refusing geometryShader) report as `.engaged`. Removed.
        //
        // A DirectX 9 launch logs no feature level, so it is proven instead by its SWAP CHAIN: DXVK can only
        // report actual swap-chain properties once a device exists, and a run that dies in
        // `DxvkAdapter::createDevice` never reaches it. Derived by diffing a real WORKING DX9 launch
        // (Alien Swarm, after the shadow-sampler patch) against the real device-failure log — the earlier
        // `Device properties:` guess failed exactly this test, since DXVK prints that while merely
        // enumerating. Shader-compile failures still show a swap chain, and rightly so: the BACKEND engaged;
        // that is a different problem the ladder must not react to by switching backends.
        case .dxvk: ["Using feature level D3D_FEATURE_LEVEL",
                     "Presenter: Actual swap chain properties"]
        }
    }

    /// Signatures that mean wine's own `wined3d` was left driving d3d1x — i.e. the requested backend did
    /// NOT engage (and Silo has no fallback that makes this work; it usually fails device creation).
    /// **Backend-agnostic:** GPTK and DXMT target Metal, so a Vulkan-renderer / feature-level-unsupported line
    /// means neither did its job and wined3d is driving d3d1x. It's a valid fallback signal for DXVK too: when
    /// native DXVK loads it IS the d3d1x provider (wined3d isn't involved, so this line never appears), so the
    /// line appears only when DXVK FAILED to load and wine fell back to its builtin wined3d — again a
    /// non-engagement. A healthy launch — and a legitimate OpenGL game that never touches d3d1x — emits NONE
    /// of these, so no false positives.
    static let wined3dFallbackSignatures = [
        "None of the requested D3D feature levels is supported",     // wined3d couldn't create the d3d1x device
        "Using the Vulkan renderer",                                 // wined3d IS driving d3d1x (the definitive
                                                                     // "the backend didn't engage" signal,
                                                                     // present even when wined3d then runs OK)
    ]

    /// Backend-specific signatures that pinpoint *that* layer's loader failing — earlier + more specific
    /// than the generic wined3d signals. DXMT has no reliably-distinct early signature (a bare "winemetal"
    /// appears on healthy launches too), so it relies on the wined3d signals above.
    ///
    /// Every string below was confirmed present in the shipped artifact it is attributed to — GPTK's in the
    /// installed D3DMetal binary, DXVK's in the pinned v1.10.3 source. Strings that could not be found were
    /// REMOVED rather than kept "just in case": an unverified signature is how three separate detection bugs
    /// went unnoticed, and a marker that cannot fire is not a safety net, it is a false inventory.
    static func loaderFailureSignatures(_ backend: GraphicsBackend) -> [String] {
        switch backend {
        // Verbatim in D3DMetal itself (`GFXTHandle && "Failed to dlopen D3DMetal"` — the assertion fires when
        // the framework can't be loaded at all), and in the wine runtime's own unix-side d3d modules.
        case .gptk: ["Failed to dlopen D3DMetal"]
        case .dxmt: []
        // DXVK that loads but can't create a device on the Vulkan driver says so explicitly — captured
        // on-device 2026-08-04 (this is what a STOCK MoltenVK produces at every feature level). Both strings
        // are grepped from the PINNED DXVK source, so bumping `DXVK_VERSION` means re-deriving them: two
        // further entries here were speculative "DXVK 2.x wordings" that appear nowhere in v1.10.3.
        case .dxvk: [
            // API-agnostic: the DxvkError thrown when `vkCreateDevice` fails, surfaced by every entry point
            // (d3d9's `D3D9Interface::CreateDevice` catch logs `e.message()` verbatim) — so unlike the
            // d3d11-only lines below, this ALSO catches a DirectX 9 failure. DXVK logs a near-identical
            // string on an NVIDIA-only CUDA-interop *retry*, which is unreachable on Apple Silicon (no nvx
            // extensions); were it ever hit, `classify`'s engagement-wins precedence covers the retry-then-
            // succeeds case for d3d11, whose success logs its feature level.
            "DxvkAdapter: Failed to create device",      // dxvk_adapter.cpp — thrown when vkCreateDevice fails
            "Requested feature level not supported",     // d3d11_main.cpp — probed every level, none worked
        ]
        }
    }

    /// The game asked for a display mode this Mac cannot switch to, so DXVK's `EnterFullscreenMode` failed
    /// and the game quit. Emitted verbatim by DXVK's d3d9 (`d3d9_swapchain.cpp`) and observed on-device:
    /// Alien Swarm had 640x480 saved, which a Retina display simply does not offer. NOT a backend problem —
    /// fullscreen at a mode the display DOES offer works (measured: `1512x982@120`, zero errors) — so this
    /// must never be treated as a graphics fallback; the answer is wine's virtual desktop, not another
    /// backend.
    public static func requestedUnavailableDisplayMode(_ log: String) -> Bool {
        log.contains("Failed to change display mode") || log.contains("Failed to set initial fullscreen state")
    }

    /// Classify a launch-log tail for the backend the game was launched under. Pure; case-insensitive.
    /// Positive confirmation wins: if the backend logged that it created its device, a later benign wined3d
    /// line is treated as noise, not a fallback.
    public static func classify(_ log: String, backend: GraphicsBackend = .gptk) -> Status {
        for signature in engagementSignatures(backend) where log.range(of: signature, options: .caseInsensitive) != nil {
            return .engaged
        }
        let signatures = wined3dFallbackSignatures + loaderFailureSignatures(backend)
        for signature in signatures where log.range(of: signature, options: .caseInsensitive) != nil {
            return .fallback
        }
        return .unknown
    }
}

/// Watches a game's launch log and fires `onFallback` ONCE if the GPTK→wined3d fallback signature appears.
/// kqueue-based (reuses `FileWatch`), no polling; reads the current tail immediately (a fast graphics
/// failure may already be written), then after writes — coalesced and classified OFF the main actor — and
/// tears itself down on the first hit or on `stop`.
@MainActor
final class GraphicsFallbackMonitor {
    private var watch: FileWatch?
    private var onFallback: (@MainActor () -> Void)?
    private var backend: GraphicsBackend = .gptk
    private var fired = false
    private var autoStop: Task<Void, Never>?
    /// A backend engages (or falls back) within the first seconds of a launch — the signature never appears
    /// later. So after a bounded window, release the kqueue fd even if nothing fired, rather than holding it
    /// for the whole app lifetime on every healthy launch (a per-launch fd leak). Injectable for tests.
    var observationWindow: Duration = .seconds(120)

    /// Whether a kqueue watch is currently armed (test/introspection hook).
    var isObserving: Bool { watch != nil }

    /// Off-main log scans run since `start` (test/introspection hook): proves the coalescing without timing
    /// the main actor, which a loaded CI runner can't do reliably.
    var scansPerformed: Int { scans.value }
    private let scans = LockedBox(0)

    /// The shortest gap between two log inspections.
    ///
    /// **This bound is load-bearing, not tidiness** (measured in the Dino0005/Silo fork): the kqueue source
    /// fires on EVERY write, on a *concurrent* queue, and a game logging through wine's trace channels writes
    /// continuously — God of War produced a 42 MB log in one session. Without a bound, every write
    /// enqueued another 64 KB case-insensitive scan on the main actor; the queue grew without limit, Silo
    /// spun at 98 % CPU for 17 minutes, and even `autoStop` could no longer get onto the main actor to
    /// call `stop()`. Nothing is lost by coalescing: a signature stays in the log, and at the write rates
    /// measured (~47 KB/s) this window covers ~12 KB of a 64 KB tail, so the next check still sees it.
    nonisolated static let minimumCheckInterval: Duration = .milliseconds(250)

    func start(url: URL, backend: GraphicsBackend = .gptk, onFallback: @escaping @MainActor () -> Void) {
        stop()
        self.onFallback = onFallback
        self.backend = backend
        fired = false
        if !FileManager.default.fileExists(atPath: url.path) {
            FileManager.default.createFile(atPath: url.path, contents: nil)
        }
        check(url.tailString())
        // If the fallback signature is already in the log, `check` fired + tore down — don't then arm a
        // watch we don't need (it would sit holding a live kqueue fd until the monitor is dropped).
        guard !fired else { return }
        let backend = backend
        let pending = LockedBox(false)
        let scans = scans
        scans.set(0)
        watch = FileWatch(url: url) { [weak self] in
            // Coalesce (see `minimumCheckInterval`) and classify off the main actor — a 64 KB tail
            // scanned case-insensitively, i.e. Unicode folding per character, is work that must never
            // land on the actor that draws the UI thousands of times a second. Only a verdict crosses.
            //
            // The coalescing **schedules a trailing check instead of dropping events**, and that
            // distinction is the whole point: simply ignoring events inside the window loses the LAST
            // write, so a game that logs its fallback line and then goes quiet would never be noticed
            // (`monitorStillCatchesAFallbackAfterNoise`).
            var alreadyScheduled = false
            pending.mutate { alreadyScheduled = $0; $0 = true }
            guard !alreadyScheduled else { return }
            Task.detached {
                try? await Task.sleep(for: Self.minimumCheckInterval)
                // Clear BEFORE reading, so a write arriving during the scan schedules the next check
                // rather than being swallowed by it.
                pending.set(false)
                scans.mutate { $0 += 1 }
                let status = GraphicsFallback.classify(url.tailString(), backend: backend)
                guard status != .unknown else { return }
                Task { @MainActor in self?.apply(status) }
            }
        }
        // Bound the watch's lifetime: a healthy launch never fires, so without this the fd leaks until the
        // owning VM drops the monitor (i.e. never, within a session). Self-cancels on fire/stop.
        autoStop = Task { [weak self, observationWindow] in
            try? await Task.sleep(for: observationWindow)
            guard !Task.isCancelled else { return }
            self?.stop()
        }
    }

    func stop() { watch = nil; onFallback = nil; autoStop?.cancel(); autoStop = nil }

    private func check(_ tail: String) {
        apply(GraphicsFallback.classify(tail, backend: backend))
    }

    private func apply(_ status: GraphicsFallback.Status) {
        guard !fired else { return }
        switch status {
        case .engaged:
            // Confirmed engaged — tear the watch down so a later benign wined3d line can't fire a false
            // fallback. `fired` also stops `start` from arming a watch after an immediate engaged tail.
            fired = true
            stop()
        case .fallback:
            fired = true
            let callback = onFallback
            stop()
            callback?()
        case .unknown:
            break
        }
    }
}
