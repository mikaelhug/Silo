import AppKit
import Foundation
import Testing
@testable import SiloKit

@Suite("SteamIcon resource lookup")
struct SteamIconTests {
    /// A bundle with no resources at all — stands in for `Bundle.main` so only `roots` can match.
    private func emptyMainBundle(_ tmp: TempDir) throws -> Bundle {
        let dir = tmp.url.appendingPathComponent("Empty.bundle")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return try #require(Bundle(url: dir))
    }

    private func writePDF(at url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(),
                                                withIntermediateDirectories: true)
        try Data("%PDF-1.4".utf8).write(to: url)
    }

    @Test("finds the PDF in an assembled app's nested Contents/Resources bundle")
    func contentsLayout() throws {
        let tmp = try TempDir(); defer { tmp.cleanup() }
        let resources = tmp.url.appendingPathComponent("Silo.app/Contents/Resources")
        let bundle = resources.appendingPathComponent(SteamIcon.bundleName)
        try writePDF(at: bundle.appendingPathComponent("Contents/Resources/steam.pdf"))
        try Data().write(to: bundle.appendingPathComponent("Contents/Info.plist"))
        let found = SteamIcon.locate(main: try emptyMainBundle(tmp), roots: [nil, resources])
        #expect(found?.lastPathComponent == "steam.pdf")
    }

    @Test("finds the PDF in a flat bundle next to the executable (swift run)")
    func flatLayout() throws {
        let tmp = try TempDir(); defer { tmp.cleanup() }
        let buildDir = tmp.url.appendingPathComponent("debug")
        try writePDF(at: buildDir.appendingPathComponent("\(SteamIcon.bundleName)/steam.pdf"))
        let found = SteamIcon.locate(main: try emptyMainBundle(tmp), roots: [buildDir])
        #expect(found?.lastPathComponent == "steam.pdf")
    }

    @Test("no bundle anywhere → nil (the SF Symbol fallback), never a trap")
    func missing() throws {
        let tmp = try TempDir(); defer { tmp.cleanup() }
        #expect(SteamIcon.locate(main: try emptyMainBundle(tmp), roots: [tmp.url, nil]) == nil)
    }

    @Test("the PDF ships in SiloKit's SwiftPM resources")
    func shippedInPackage() throws {
        let pdf = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Sources/SiloKit/Resources/steam.pdf")
        let head = try FileHandle(forReadingFrom: pdf).read(upToCount: 4)
        #expect(head == Data("%PDF".utf8))
        // …and AppKit can draw it (what SteamIcon.image does with it).
        let image = try #require(NSImage(contentsOf: pdf))
        #expect(image.size.width > 0 && image.size.height > 0)
    }
}
