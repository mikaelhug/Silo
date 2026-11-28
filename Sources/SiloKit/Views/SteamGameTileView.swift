import SwiftUI
import AppKit

/// A library tile for a game installed in the Steam bottle (`SteamApp`). Play launches it co-resident
/// with the bottle's Steam client; the menu exposes Settings, Log, Wine config, Finder, Uninstall.
struct SteamGameTileView: View {
    @Environment(AppEnvironment.self) private var env
    @Environment(\.openWindow) private var openWindow
    let game: SteamApp
    let onSettings: () -> Void
    let onDetails: () -> Void
    @ViewState private var confirmingUninstall = false

    var body: some View {
        let lib = env.gameLibrary
        GameTileCard(
            title: game.name,
            isBusy: lib.isBusy(game), canLaunch: lib.canLaunch,
            helpText: "Show details",
            onPlay: { Task { await lib.play(game) } },
            onTap: onDetails
        ) {
            SteamHeaderArt(game: game)
        } subtitle: {
            if let size = lib.sizeString(game) {
                Text(size).font(.caption).foregroundStyle(.secondary)
            }
        } menuItems: {
            menuItems()
        }
        .uninstallConfirmation(game: game, isPresented: $confirmingUninstall, library: env.gameLibrary)
    }

    @ViewBuilder private func menuItems() -> some View {
        Button("Details…", action: onDetails)
        Button("Settings…", action: onSettings)
        Button("View Log") {
            openWindow(id: LogTarget.windowID,
                       value: LogTarget(title: "\(game.name) — Log",
                                        url: env.logURL(forAppID: game.appID)))
        }
        Button("Wine Config…") { Task { await env.gameLibrary.openWinecfg() } }
            .disabled(!env.gameLibrary.canLaunch)
        Button("Game Controllers…") { Task { await env.gameLibrary.openGameControllers() } }
            .disabled(!env.gameLibrary.canLaunch)
        Button("Create Desktop Shortcut") {
            Task {
                guard let app = await env.gameLibrary.makeShortcut(for: game) else { return }
                // Best-effort: stamp the game's Steam header art on the shortcut (offline → generic icon).
                let icon = await ShortcutFinalize.remoteIcon(game.headerArtURL)
                ShortcutFinalize.apply(icon: icon, to: app)
            }
        }
        Button("View in Finder") {
            NSWorkspace.shared.activateFileViewerSelecting([game.installURL])
        }
        if let store = game.storePageURL {
            Button("View on Steam Store") { NSWorkspace.shared.open(store) }
        }
        Divider()
        Button("Uninstall…", role: .destructive) { confirmingUninstall = true }
    }
}

/// A Steam tile's header art: the copy on disk at once (so the library draws offline), fetched only when
/// missing — the guessed CDN `header.jpg`, else the store API's `header_image` (`SteamArtworkStore`).
struct SteamHeaderArt: View {
    @Environment(AppEnvironment.self) private var env
    let game: SteamApp
    @ViewState private var artwork: NSImage?

    var body: some View {
        ZStack {
            GameArtworkPlaceholder()
            if let artwork {
                Image(nsImage: artwork).resizable().aspectRatio(contentMode: .fill)
            }
        }
        .task(id: game.appID) { await load() }
    }

    private func load() async {
        let store = SteamArtworkStore(dir: env.paths.artworkDir)
        let appID = game.appID, guessed = game.headerArtURL, steamStore = env.steamStore
        // Disk + network off the main actor; only the decoded image comes back to it.
        let data = await Task.detached { () -> Data? in
            let file = if let cached = store.cached(appID: appID) {
                cached
            } else {
                await store.refresh(appID: appID, guessed: guessed, store: steamStore)
            }
            return file.flatMap { try? Data(contentsOf: $0) }
        }.value
        if let data, let image = NSImage(data: data) { artwork = image }
    }
}
