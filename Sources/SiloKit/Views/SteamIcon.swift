import AppKit
import SwiftUI

/// The Steam logo for the Library's "Open Steam" toolbar button (`Resources/steam.pdf`, a vector, so it
/// stays crisp at any toolbar size). Falls back to an SF Symbol if the resource can't be found.
///
/// Deliberately NOT `Bundle.module`: SwiftPM's generated accessor `fatalError`s when it can't find the
/// resource bundle, so a packaging slip (a bundle missing from `Contents/Resources`) would kill the app the
/// moment the toolbar drew. This lookup never traps.
enum SteamIcon {
    /// SwiftPM's resource bundle for the SiloKit target.
    static let bundleName = "Silo_SiloKit.bundle"

    /// Where to look for the PDF, in order: a flat copy in the app's own resources, then SiloKit's
    /// SwiftPM bundle under each root — `Contents/Resources` in the assembled app (build-app.sh copies it
    /// there), or next to the executable under `swift run`. `Bundle(url:)` handles both the flat and the
    /// `Contents/Resources` bundle layouts.
    static func locate(main: Bundle = .main, roots: [URL?]) -> URL? {
        if let url = main.url(forResource: "steam", withExtension: "pdf") { return url }
        for root in roots.compactMap({ $0 }) {
            if let bundle = Bundle(url: root.appendingPathComponent(bundleName)),
               let url = bundle.url(forResource: "steam", withExtension: "pdf") {
                return url
            }
        }
        return nil
    }

    private static let url: URL? = locate(roots: [Bundle.main.resourceURL, Bundle.main.bundleURL])

    /// The logo, or the "cart" symbol the button used before.
    @MainActor static var image: Image {
        if let url, let nsImage = NSImage(contentsOf: url) { return Image(nsImage: nsImage) }
        return Image(systemName: "cart")
    }
}
