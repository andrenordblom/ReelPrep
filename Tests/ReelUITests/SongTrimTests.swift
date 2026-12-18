import Foundation
import Testing
import FCPXMLKit
@testable import ReelCore
@testable import ReelUI

/// Trimming the song to the reel: where in the song the reel starts, and how long it may be.
@MainActor @Suite struct SongTrimTests {
    func clip(_ n: String) -> ClipInfo {
        ClipInfo(url: URL(fileURLWithPath: "/tmp/\(n).mov"), name: n, duration: RationalTime(10), frameDuration: .fd30,
                 fps: 30, width: 1920, height: 1080)
    }

    func project() -> ReelProject {
        let p = ReelProject()
        p.projectsFolder = nil
        p.setClipsForTesting((1...40).map { clip("C\($0)") })
        // A beat every 0.5 s (120 BPM), the first at 0.5 s.
        p.setSongForTesting(SongInfo(url: URL(fileURLWithPath: "/tmp/song.m4a"), name: "song", duration: RationalTime(60),
                                     channels: 2, sampleRate: 44100), beats: (1...119).map { Double($0) * 0.5 })
        return p
    }

    @Test func songStartSnapsToTheNearestBeat() {
        let p = project()
        p.setSongStart(near: 0.2)                 // nearer the song's first frame than the first beat
        #expect(p.settings.songStartBeat == nil)
        #expect(p.songStart == 0)
        p.setSongStart(near: 5.1)                 // the beat at 5.0 s (index 9)
        #expect(p.settings.songStartBeat == 9)
        #expect(abs(p.songStart - 5.0) < 0.04)
        p.undo()
        #expect(p.settings.songStartBeat == nil)
    }

    @Test func maxLengthCutsTheReelAndTheSong() {
        let p = project()
        let full = p.plan.duration.seconds
        #expect(full > 15)   // 40 cuts of at least one beat (0.5 s): 20 s or more
        p.settings.maxLength = 15
        let plan = p.plan
        #expect(plan.duration.seconds <= 15)
        #expect(!plan.slots.isEmpty)
        // Moving the start keeps the limit.
        p.setSongStart(near: 20)
        #expect(p.plan.duration.seconds <= 15)
        #expect(abs(p.songStart - 20) < 0.04)
    }
}
