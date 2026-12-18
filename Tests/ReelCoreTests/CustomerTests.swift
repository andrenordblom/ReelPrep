import Foundation
import Testing
@testable import ReelCore

@Suite struct CustomerTests {
    let t0 = Date(timeIntervalSince1970: 1_800_000_000)

    @Test func rotationPlaysNewSongsFirstThenTheOneUsedLongestAgo() {
        var c = Customer(name: "Acme")
        for (i, p) in ["/a.m4a", "/b.m4a", "/c.m4a"].enumerated() { c.addSong(p, now: t0 + Double(i)) }
        #expect(c.nextSong()?.path == "/a.m4a")
        c.markUsed("/a.m4a", startBeat: 32, now: t0 + 100)
        #expect(c.nextSong(after: "/a.m4a")?.path == "/b.m4a")
        c.markUsed("/b.m4a", startBeat: nil, now: t0 + 200)
        c.markUsed("/c.m4a", startBeat: nil, now: t0 + 300)
        // All used: the one used longest ago comes round again, with where it started.
        let next = c.nextSong(after: "/c.m4a")
        #expect(next?.path == "/a.m4a")
        #expect(next?.startBeat == 32)
        #expect(next?.timesUsed == 1)
        // A missing file is skipped; the current song only when it's the only one left.
        #expect(c.nextSong(after: "/c.m4a", exists: { $0 != "/a.m4a" })?.path == "/b.m4a")
        #expect(c.nextSong(after: "/c.m4a", exists: { $0 == "/c.m4a" })?.path == "/c.m4a")
    }

    @Test func addingTwiceKeepsOneAndUsingAddsIt() {
        var c = Customer(name: "Acme")
        let first = c.addSong("/a.m4a")
        let again = c.addSong("/a.m4a")
        #expect(first && !again)
        c.markUsed("/new.m4a", startBeat: 4, now: t0)
        #expect(c.songs.map(\.path) == ["/a.m4a", "/new.m4a"])
        c.removeSong("/a.m4a")
        #expect(c.songs.map(\.path) == ["/new.m4a"])
    }

    @Test func templateDoesNotKeepTheSongStart() {
        var s = PlanSettings(); s.songStartBeat = 9; s.maxLength = 15
        let c = Customer(name: "Acme", settings: s)
        #expect(c.settings.songStartBeat == nil)
        #expect(c.settings.maxLength == 15)
    }

    @Test func storeRoundTrip() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("customers-\(UUID())")
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = CustomerStore(folder: folder)
        var b = Customer(name: "Bageriet", logo: "/logo.png", shape: .landscape)
        b.markUsed("/song.m4a", startBeat: 8, now: t0)
        try store.save(b)
        try store.save(Customer(name: "Acme"))
        let all = store.all()
        #expect(all.map(\.name) == ["Acme", "Bageriet"])
        #expect(all[1] == b)
        store.delete(b.id) { try? FileManager.default.removeItem(at: $0) }
        #expect(store.all().map(\.name) == ["Acme"])
    }
}
