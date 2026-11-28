import Foundation
import Testing
@testable import SiloKit

/// Tile artwork on disk: what makes the library draw with no network, and what covers the apps whose
/// guessed `header.jpg` doesn't exist. (Ported from the Dino0005/Silo fork, 363afc7 + 2e7d1a7.)
@Suite("Steam artwork cache")
struct SteamArtworkStoreTests {

    @Test("a saved image is served back per app ID, and an absent one reads as nil")
    func savedImageIsServed() throws {
        let tmp = try TempDir(); defer { tmp.cleanup() }
        let store = SteamArtworkStore(dir: tmp.url.appendingPathComponent("Artwork"))
        #expect(store.cached(appID: 1778820) == nil)
        let saved = try #require(store.save(Data("JPEG".utf8), appID: 1778820))
        #expect(try String(contentsOf: saved, encoding: .utf8) == "JPEG")
        #expect(store.cached(appID: 1778820) == saved)
        #expect(store.cached(appID: 601150) == nil)        // two games never collide
    }

    @Test("empty data is not stored — a failed download must not become a blank tile")
    func emptyDataIsRefused() throws {
        let tmp = try TempDir(); defer { tmp.cleanup() }
        let store = SteamArtworkStore(dir: tmp.url.appendingPathComponent("Artwork"))
        #expect(store.save(Data(), appID: 1) == nil)
        #expect(store.cached(appID: 1) == nil)
    }

    @Test("the guessed header.jpg is used when it exists — no store API call")
    func guessedFirst() async throws {
        let tmp = try TempDir(); defer { tmp.cleanup() }
        let session = FakeURLProtocol.makeSession()
        let guessed = URL(string: "https://cdn.example.test/apps/910001/header.jpg")!
        FakeURLProtocol.stub(guessed.absoluteString, data: Data("GUESSED".utf8), session: session)
        let store = SteamArtworkStore(dir: tmp.url.appendingPathComponent("Artwork"))
        let file = await store.refresh(appID: 910001, guessed: guessed,
                                       store: SteamStoreClient(session: session), session: session)
        #expect(try String(contentsOf: try #require(file), encoding: .utf8) == "GUESSED")
    }

    @Test("a 404 on the guessed URL falls back to the store API's header_image")
    func fallsBackToHeaderImage() async throws {
        let tmp = try TempDir(); defer { tmp.cleanup() }
        let session = FakeURLProtocol.makeSession()
        let appID = 910002
        let guessed = URL(string: "https://cdn.example.test/apps/\(appID)/header.jpg")!
        FakeURLProtocol.stub(guessed.absoluteString, statusCode: 404, data: Data("Not Found".utf8), session: session)
        let real = "https://cdn.example.test/store_item_assets/\(appID)/header_abc.jpg"
        let api = #"{"\#(appID)":{"success":true,"data":{"header_image":"\#(real)"}}}"#
        FakeURLProtocol.stub("https://store.steampowered.com/api/appdetails?appids=\(appID)&l=english",
                             data: Data(api.utf8), session: session)
        FakeURLProtocol.stub(real, data: Data("REAL".utf8), session: session)

        let store = SteamArtworkStore(dir: tmp.url.appendingPathComponent("Artwork"))
        let file = await store.refresh(appID: appID, guessed: guessed,
                                       store: SteamStoreClient(session: session), session: session)
        #expect(try String(contentsOf: try #require(file), encoding: .utf8) == "REAL")
        #expect(store.cached(appID: appID) == file)        // on disk now: the next library load is offline
    }

    @Test("nothing reachable → nil, and an existing copy is left alone")
    func failureKeepsExisting() async throws {
        let tmp = try TempDir(); defer { tmp.cleanup() }
        let session = FakeURLProtocol.makeSession()          // no stubs: every request fails
        let store = SteamArtworkStore(dir: tmp.url.appendingPathComponent("Artwork"))
        let kept = try #require(store.save(Data("OLD".utf8), appID: 910003))
        let file = await store.refresh(appID: 910003, guessed: URL(string: "https://cdn.example.test/x.jpg"),
                                       store: SteamStoreClient(session: session), session: session)
        #expect(file == nil)
        #expect(try String(contentsOf: kept, encoding: .utf8) == "OLD")
    }
}
