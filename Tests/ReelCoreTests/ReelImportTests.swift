import Foundation
import Testing
import FCPXMLKit
@testable import ReelCore

/// An FCPXML ReelPrep wrote, read back, must lay out the same reel: cut lengths (half beats too), in-points,
/// framing, reversed cuts, the song's start and the logo edges.
@Suite struct ReelImportTests {
    static func clip(_ name: String, seconds: Int64, fd: RationalTime, fps: Double, start: RationalTime = .zero,
                     w: Int = 1080, h: Int = 1920) -> ClipInfo {
        ClipInfo(url: URL(fileURLWithPath: "/tmp/reel/\(name).mov"), name: name, start: start, duration: RationalTime(seconds),
                 frameDuration: fd, fps: fps, width: w, height: h)
    }

    @Test(arguments: ReelShape.allCases) func fcpxmlRoundTrip(shape: ReelShape) throws {
        let clips = [
            Self.clip("A", seconds: 12, fd: .fd30, fps: 30),
            Self.clip("B", seconds: 10, fd: .fd59_94, fps: 59.94, start: RationalTime(3600), w: 3840, h: 2160),
            ClipInfo.placeholder(),
            Self.clip("C", seconds: 9, fd: .fd29_97, fps: 29.97),
            Self.clip("D", seconds: 8, fd: .fd30, fps: 30, w: 1920, h: 1080),
        ]
        let beats = (1...80).map { Double($0) * 0.52 + 0.11 }
        var settings = PlanSettings()
        settings.songStartBeat = 3
        settings.introBeats = 1.5
        settings.outroBeats = 2
        settings.logoWidth = 0.5
        settings.logoWidthLandscape = 0.3
        let counts = [0: 5, 1: 4, 2: 2, 3: 3, 4: 6]
        let inPoints: [Int: Double] = [0: 2.4, 1: 1.3, 3: 0.7, 4: 3.1]
        let reframes: [Int: Reframe] = [0: Reframe(zoom: 1.2, dx: 40, dy: -25, angle: 2.5, push: 3),
                                        1: Reframe(zoom: 1.1, dx: -300, push: -4), 4: Reframe(angle: -1.2)]
        let plan = EditPlanner.plan(clips: clips, beats: beats, songDuration: 60, settings: settings,
                                    inPoints: inPoints, halfBeatCounts: counts, reversed: [1, 3])
        #expect(plan.slots.count == 5)
        let song = SongInfo(url: URL(fileURLWithPath: "/tmp/reel/song.m4a"), name: "song", duration: RationalTime(60),
                            channels: 2, sampleRate: 44100)
        let logo = LogoInfo(url: URL(fileURLWithPath: "/tmp/reel/logo.png"), name: "logo", width: 1000, height: 400)
        var transforms: [Int: FCPTransform] = [:]
        for (i, c) in clips.enumerated() {
            transforms[i] = (reframes[i] ?? .centred).clamped(w: Double(c.width), h: Double(c.height), in: shape)
                .fcpTransform(w: Double(c.width), h: Double(c.height), in: shape)
        }
        let timeline = ReelTimelineBuilder.timeline(plan: plan, clips: clips, song: song, logo: logo, settings: settings,
                                                    projectName: "Round trip", transforms: transforms, format: shape.format)
        let xml = try FCPXMLWriter.document(for: timeline)

        let reel = try FCPXMLReader.read(xml: xml)
        #expect(reel.projectName == "Round trip")
        #expect(reel.width == shape.width && reel.height == shape.height)
        #expect(reel.cuts.count == 5)
        #expect(reel.cuts[2].url == nil)
        #expect(reel.cuts[0].url?.lastPathComponent == "A.mov")
        #expect(reel.song?.lastPathComponent == "song.m4a")
        #expect(reel.logo?.lastPathComponent == "logo.png")
        #expect(reel.cuts[1].reversed && reel.cuts[3].reversed && !reel.cuts[0].reversed)
        #expect(abs(reel.cuts[1].speed - 0.5) < 1e-9)

        var base = PlanSettings()
        base.maxLength = 5   // the import drops a limit that would cut the reel short
        let e = ReelImport.edit(from: reel, clips: clips, beats: beats, songDuration: 60, settings: base, logo: logo,
                                frameWidth: shape.width, frameHeight: shape.height)
        #expect(e.settings.songStartBeat == 3)
        #expect(e.settings.introBeats == 1.5)
        #expect(e.settings.outroBeats == 2)   // (3 would be the last cut's start: the default, nil)
        #expect(e.settings.logoShare(frameWidth: shape.width, frameHeight: shape.height) == (shape == .vertical ? 0.5 : 0.3))
        #expect(e.reversed == [1, 3])
        let again = EditPlanner.plan(clips: clips, beats: beats, songDuration: 60, settings: e.settings,
                                     inPoints: e.inPoints, halfBeatCounts: e.halfBeatCounts, reversed: e.reversed)
        #expect(again.slots == plan.slots)
        #expect(again.introEndFrame == plan.introEndFrame)
        #expect(again.outroStartFrame == plan.outroStartFrame)
        #expect(again.songInFrames == plan.songInFrames)
        for (i, c) in clips.enumerated() where !c.isPlaceholder {
            let want = (reframes[i] ?? .centred).clamped(w: Double(c.width), h: Double(c.height), in: shape)
            let got = e.reframes[i] ?? .centred
            #expect(abs(got.zoom - want.zoom) < 1e-3 && abs(got.dx - want.dx) < 0.05 && abs(got.dy - want.dy) < 0.05
                    && abs(got.angle - want.angle) < 0.01 && abs(got.push - want.push) < 0.05, "clip \(i): \(got) vs \(want)")
        }
    }

    @Test func defaultLogoEdgesStayDefault() throws {
        let clips = [Self.clip("A", seconds: 12, fd: .fd30, fps: 30), Self.clip("B", seconds: 12, fd: .fd30, fps: 30),
                     Self.clip("C", seconds: 12, fd: .fd30, fps: 30)]
        let beats = (1...60).map { Double($0) * 0.5 }
        var settings = PlanSettings()
        settings.showOutroLogo = false
        let plan = EditPlanner.plan(clips: clips, beats: beats, songDuration: 40, settings: settings)
        let song = SongInfo(url: URL(fileURLWithPath: "/tmp/reel/song.m4a"), name: "song", duration: RationalTime(40),
                            channels: 2, sampleRate: 44100)
        let logo = LogoInfo(url: URL(fileURLWithPath: "/tmp/reel/logo.png"), name: "logo", width: 1000, height: 400)
        let xml = try FCPXMLWriter.document(for: ReelTimelineBuilder.timeline(plan: plan, clips: clips, song: song, logo: logo,
                                                                              settings: settings, projectName: "P"))
        let e = ReelImport.edit(from: try FCPXMLReader.read(xml: xml), clips: clips, beats: beats, songDuration: 40,
                                settings: PlanSettings(), logo: logo)
        #expect(e.settings.introBeats == nil && e.settings.showIntroLogo)
        #expect(!e.settings.showOutroLogo)
        #expect(e.settings.songStartBeat == nil)
        #expect(e.inPoints[0] != nil && e.reframes.isEmpty && e.reversed.isEmpty)
    }

    @Test func documentKeys() {
        let file = URL(fileURLWithPath: "/tmp/reel/A.mov")
        let gap = ClipInfo.placeholder().url
        #expect(ReelDocument.url(ReelDocument.key(file)) == file)
        #expect(ReelDocument.url(ReelDocument.key(gap)) == gap)
        var d = ReelDocument()
        d.clips = [ReelDocument.key(file), ReelDocument.key(gap)]
        d.reframes[ReelDocument.key(file)] = Reframe(zoom: 1.3, push: 2)
        d.settings.introBeats = 2.5
        let back = try? JSONDecoder().decode(ReelDocument.self, from: JSONEncoder().encode(d))
        #expect(back == d)
    }
}
