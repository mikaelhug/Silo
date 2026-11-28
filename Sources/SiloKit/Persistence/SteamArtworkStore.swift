import Foundation

/// Keeps Steam tile artwork on disk, under `AppPaths.artworkDir`, one file per app ID.
///
/// The tile GUESSES its image URL from the app ID (`…/steam/apps/<id>/header.jpg`) rather than asking the
/// store, which keeps opening the library free of API calls. Two things follow from that, both seen
/// on-device by the Dino0005/Silo fork. Some apps have no `header.jpg` at all: a 404, while their store
/// page shows artwork fine because it uses the API's `header_image`. And with no network the tiles came up
/// blank, since `AsyncImage` leans on URLSession's cache, which evicts images long before anything else.
///
/// A file on disk fixes both, fetched only when it isn't there. The guessed image is the base art, which
/// doesn't rotate (seasonal art is the API's `header_image`, which the detail page shows), so age is no
/// reason to refetch. To force a fresh copy, delete the file.
public struct SteamArtworkStore: Sendable {
    private let dir: URL

    public init(dir: URL) { self.dir = dir }

    private func file(for appID: Int) -> URL {
        dir.appendingPathComponent("\(appID).jpg", isDirectory: false)
    }

    /// The stored image, or nil if there isn't one. Shown immediately, before any network work.
    public func cached(appID: Int) -> URL? {
        let url = file(for: appID)
        return FileManager.default.fileExists(atPath: url.path) ? url : nil
    }

    @discardableResult
    public func save(_ data: Data, appID: Int) -> URL? {
        guard !data.isEmpty else { return nil }
        do {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            try data.write(to: file(for: appID), options: .atomic)
            return file(for: appID)
        } catch {
            return nil          // a cache that can't be written is a missing image, not a failure
        }
    }

    /// Fetch and store the artwork, returning the file, or nil (leaving any existing file untouched).
    ///
    /// The guessed URL first: it works for nearly every app and costs no API call. Only if it doesn't
    /// resolve is the store asked for the real `header_image` — one request, for the few apps that need it,
    /// and the answer lands on disk so it isn't asked again.
    public func refresh(appID: Int, guessed: URL?, store: SteamStoreClient,
                        session: URLSession = .shared) async -> URL? {
        if let guessed, let data = await Self.fetch(guessed, session: session) {
            return save(data, appID: appID)
        }
        guard let details = await store.details(appID: appID),
              let real = details.headerImageURL, real != guessed,
              let data = await Self.fetch(real, session: session) else { return nil }
        return save(data, appID: appID)
    }

    /// nil for anything that isn't a 200 with a body — a 404 page must read as "no image", not as an image.
    private static func fetch(_ url: URL, session: URLSession) async -> Data? {
        guard (try? DownloadGuard.requireHTTPS(url)) != nil,
              let (data, response) = try? await session.data(from: url),
              (response as? HTTPURLResponse)?.statusCode == 200,
              !data.isEmpty else { return nil }
        return data
    }
}
