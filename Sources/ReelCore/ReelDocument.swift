import Foundation
import FCPXMLKit

/// A reel's edit as saved between launches: the files and every choice made on them. Files by path, empty
/// slots by their "reelprep-gap:" id. Written as JSON by the app (autosave), read back to carry on.
public struct ReelDocument: Codable, Equatable, Sendable {
    public var version = 1
    /// All clips in reel order (left-out ones too), and empty slots.
    public var clips: [String] = []
    public var excluded: [String] = []
    public var song: String?
    public var logo: String?
    public var inPoints: [String: Double] = [:]
    public var reframes: [String: Reframe] = [:]
    /// The reel's frame (nil in files from before landscape: vertical) and the other shape's framing.
    public var shape: ReelShape?
    public var otherReframes: [String: Reframe]?
    public var halfBeatCounts: [String: Int] = [:]
    public var reversed: [String] = []
    public var settings = PlanSettings()
    /// The beats as they were (corrected on the timeline or not); nil: the song's own.
    public var beats: [Double]?
    public var selected: String?
    /// The customer the reel is for (their id), if any.
    public var customer: String?
    public var saved: Date?

    public init() {}

    public static func key(_ url: URL) -> String { url.isFileURL ? url.path : url.absoluteString }

    public static func url(_ key: String) -> URL {
        key.hasPrefix(ClipInfo.placeholderScheme + ":") ? (URL(string: key) ?? URL(fileURLWithPath: key)) : URL(fileURLWithPath: key)
    }
}

/// Turns a reel read back from ReelPrep's FCPXML into the choices that make the planner lay it out again:
/// each cut's length in half beats, its in-point, framing and direction, and the song and logo settings.
public enum ReelImport {
    public struct Edit: Sendable {
        public var halfBeatCounts: [Int: Int] = [:]
        public var inPoints: [Int: Double] = [:]
        public var reframes: [Int: Reframe] = [:]
        public var reversed: Set<Int> = []
        public var settings: PlanSettings
    }

    /// `clips`: one per cut of `reel`, in order (a placeholder for a gap or a missing file).
    public static func edit(from reel: FCPImportedReel, clips: [ClipInfo], beats: [Double], songDuration: Double,
                            settings base: PlanSettings, logo: LogoInfo?, frameDuration fd: RationalTime = .fd29_97,
                            frameWidth: Int = 1080, frameHeight: Int = 1920) -> Edit {
        var settings = base
        settings.maxLength = nil
        // The song's start: the beat it started on (ReelPrep starts songs at 0 or on a beat).
        settings.songStartBeat = nil
        let songInFrames = RationalTime.roundFrames(reel.songIn, frameDuration: fd)
        if songInFrames > 0, !beats.isEmpty {
            let nearest = beats.indices.min { abs(beats[$0] - reel.songIn) < abs(beats[$1] - reel.songIn) }!
            settings.songStartBeat = nearest
        }
        let grid = EditPlanner.plan(clips: [], beats: beats, songDuration: songDuration, settings: settings,
                                    frameDuration: fd).halfGrid
        func frames(_ seconds: Double) -> Int64 { RationalTime.roundFrames(seconds, frameDuration: fd) }
        /// The half-grid index nearest a reel frame (the first frame is index -2).
        func index(_ f: Int64) -> Int {
            guard f > 0, !grid.isEmpty else { return -2 }
            return grid.indices.min { abs(grid[$0] - f) < abs(grid[$1] - f) }!
        }

        var edit = Edit(settings: settings)
        var cutStart: [Int] = []
        var idx = -2
        for (i, cut) in reel.cuts.enumerated() where i < clips.count {
            let end = max(idx + 1, index(frames(cut.offset + cut.duration)))
            cutStart.append(idx)
            edit.halfBeatCounts[i] = end - idx
            idx = end
            let clip = clips[i]
            guard !clip.isPlaceholder else { continue }
            if cut.reversed { edit.reversed.insert(i) }
            // On the clip's frames: Final Cut's start was put on the project frame at or before the exact one
            // (reversed: the in-point then comes out late), so the clip frame at or after it (before it).
            let cfd = clip.frameDuration.seconds
            let k = cut.reversed ? (cut.sourceIn / cfd + 1e-6).rounded(.down) : (cut.sourceIn / cfd - 1e-6).rounded(.up)
            edit.inPoints[i] = max(0, k) * cfd
            let r = reframe(cut, w: Double(clip.width), h: Double(clip.height), frameW: Double(frameWidth), frameH: Double(frameHeight))
            if r != .centred { edit.reframes[i] = r }
        }

        // The logos: nil keeps the default (the end of the first cut, the start of the last).
        if logo != nil || reel.logo != nil {
            settings.showIntroLogo = reel.introEnd != nil
            settings.showOutroLogo = reel.outroStart != nil
            settings.introBeats = nil
            settings.outroBeats = nil
            let firstEnd = reel.cuts.first.map { frames($0.offset + $0.duration) }
            if let e = reel.introEnd, frames(e) != firstEnd {
                settings.introBeats = Double(index(frames(e)) + 2) / 2
            }
            let lastStart = reel.cuts.last.map { frames($0.offset) }
            if let o = reel.outroStart, frames(o) != lastStart {
                settings.outroBeats = Double(idx - index(frames(o))) / 2
            }
            if let logo, let s = reel.logoScale {
                let one = ReelTimelineBuilder.logoScale(logo: logo, frameWidth: frameWidth, frameHeight: frameHeight, widthShare: 1)
                let share = ((s / one) * 100).rounded() / 100
                if frameWidth > frameHeight { settings.logoWidthLandscape = share } else { settings.logoWidth = share }
            }
        }
        edit.settings = settings
        return edit
    }

    /// The framing that gives this Final Cut transform (the inverse of `Reframe.fcpTransform`).
    public static func reframe(_ cut: FCPImportedReel.Cut, w: Double, h: Double, frameW: Double = 1080, frameH: Double = 1920) -> Reframe {
        var r = Reframe(angle: cut.rotation)
        r.dx = cut.positionX / 100 * frameH
        r.dy = -cut.positionY / 100 * frameH
        let crop = r.cropScale(w: w, h: h, frameW: frameW, frameH: frameH)
        let s0 = cut.scale, s1 = cut.scaleEnd ?? cut.scale
        if s1 >= s0 {
            r.zoom = s0 / crop
            r.push = (s1 / s0 - 1) * 100
        } else {
            r.zoom = s1 / crop
            r.push = -(s0 / s1 - 1) * 100
        }
        func round(_ v: Double, _ step: Double) -> Double { (v / step).rounded() * step }
        r.zoom = abs(r.zoom - 1) < 1e-4 ? 1 : round(r.zoom, 1e-4)
        r.push = round(r.push, 0.1)
        r.angle = round(r.angle, 0.01)
        r.dx = round(r.dx, 0.01)
        r.dy = round(r.dy, 0.01)
        return r
    }
}
