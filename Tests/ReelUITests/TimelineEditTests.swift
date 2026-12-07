import Foundation
import Testing
import FCPXMLKit
@testable import ReelCore
@testable import ReelUI

@MainActor @Suite struct TimelineEditTests {
    func clip(_ n: String) -> ClipInfo {
        ClipInfo(url: URL(fileURLWithPath: "/tmp/\(n).mov"), name: n, duration: RationalTime(10), frameDuration: .fd30,
                 fps: 30, width: 1920, height: 1080)
    }

    @Test func insertMovesCutsAlongIntoTheNextEmptySlotAndUndoes() {
        let p = ReelProject()
        let a = clip("A"), b = clip("B"), c = clip("C"), d = clip("D"), gap = ClipInfo.placeholder()
        p.setClipsForTesting([a, b, gap, c, d], excluded: [d.url])
        p.insert(d.url, before: b.url)
        // D goes in before B; B moves along into the empty slot, so C stays where it was.
        #expect(p.clips.map(\.name) == ["A", "D", "B", "C"])
        #expect(!p.excluded.contains(d.url))
        #expect(p.beats.canUndo)
        p.undo()
        #expect(p.clips.map(\.name) == ["A", "B", "Empty", "C", "D"])
        #expect(p.excluded == [d.url])
        p.redo()
        #expect(p.clips.map(\.name) == ["A", "D", "B", "C"])
    }

    @Test func insertWithoutAnEmptySlotPushesTheRestAlong() {
        let p = ReelProject()
        let a = clip("A"), b = clip("B"), c = clip("C"), d = clip("D")
        p.setClipsForTesting([a, b, c, d], excluded: [d.url])
        p.insert(d.url, before: b.url)
        #expect(p.clips.map(\.name) == ["A", "D", "B", "C"])
    }

    @Test func growingCutEatsTheEmptySlotAfterIt() {
        let p = ReelProject()
        p.projectsFolder = nil
        let a = clip("A"), b = clip("B"), c = clip("C"), gap = ClipInfo.placeholder()
        p.setClipsForTesting([a, b, gap, c])
        p.setSongForTesting(SongInfo(url: URL(fileURLWithPath: "/tmp/song.m4a"), name: "song", duration: RationalTime(30),
                                     channels: 2, sampleRate: 44100), beats: (1...59).map { Double($0) * 0.5 })
        p.halfBeatCounts = [a.url: 4, b.url: 4, gap.url: 8, c.url: 4]
        func start(_ u: URL) -> Int64? { p.slot(for: u, in: p.plan)?.startFrame }
        let cAt = start(c.url)
        let r = try! #require(p.beginResize(b.url))
        p.resize(b.url, to: 8, from: r)           // half the slot eaten: C stays put
        #expect(p.halfBeatCounts[gap.url] == 4 && start(c.url) == cAt)
        p.resize(b.url, to: 12, from: r)          // all of it: the slot is gone, C still put
        #expect(!p.clips.contains { $0.url == gap.url } && start(c.url) == cAt)
        p.resize(b.url, to: 14, from: r)          // beyond it: C moves along
        #expect(start(c.url)! > cAt!)
        p.resize(b.url, to: 6, from: r)           // back: the slot comes back where it was
        #expect(p.clips.map(\.url) == [a.url, b.url, gap.url, c.url])
        #expect(p.halfBeatCounts[gap.url] == 6 && start(c.url) == cAt)
    }

    @Test func playerWithoutATimeShowsTheCutsFirstFrame() {
        let c = clip("A")
        let slot = Slot(clipIndex: 0, startFrame: 30, endFrame: 90, halfBeats: 4, sourceIn: RationalTime(1), speed: RationalTime(1))
        let plan = ReelPlan(frameDuration: .fd29_97, slots: [slot], beatFrames: [], songInFrames: 0, warnings: [])
        let cut = CutContext(clip: c, slot: slot, plan: plan)
        #expect(cut.reelFrame(atPlayerSeconds: .nan) == 30)
        #expect(cut.reelFrame(atPlayerSeconds: .infinity) == 30)
        #expect(cut.reelFrame(atPlayerSeconds: 1.5) == 44)
    }

    @Test func clearAllForgetsTheSavedEdit() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("rp-clear-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        let p = ReelProject()
        p.projectsFolder = folder
        p.discard = { try? FileManager.default.removeItem(at: $0) }
        let a = clip("A"), b = clip("B")
        p.setClipsForTesting([a, b])
        p.setSongForTesting(SongInfo(url: URL(fileURLWithPath: "/tmp/song.m4a"), name: "song", duration: RationalTime(30),
                                     channels: 2, sampleRate: 44100), beats: (1...59).map { Double($0) * 0.5 })
        p.autosave()
        let saved = try #require(p.documentURL(for: p.exportFolder))
        #expect(FileManager.default.fileExists(atPath: saved.path))
        p.clearAll()
        #expect(!FileManager.default.fileExists(atPath: saved.path))
        #expect(UserDefaults.standard.string(forKey: "lastProject") == nil)
        #expect(p.clips.isEmpty && p.plan.slots.isEmpty)
    }

    @Test func framingAndBeatEditsShareOneHistory() {
        let p = ReelProject()
        let a = clip("A")
        p.setClipsForTesting([a])
        p.reframes[a.url] = Reframe(zoom: 1.5)
        p.undo()
        #expect(p.reframes[a.url] == nil)
        p.beats.restore(BeatList([1, 2], duration: 10))
        p.clearUndo()   // as after loading a song
        p.beats.beats.add(at: 3)
        #expect(p.beats.canUndo)
        p.beats.undo()   // ⌘Z in the beat editor goes to the project's history
        #expect(p.beats.beats.times == [1, 2])
    }
}
