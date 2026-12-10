import Foundation
import FCPXMLKit

public struct PlanSettings: Sendable, Codable, Equatable {
    /// Longest cut, in beats (with `fixedCuts`: every cut is exactly this long).
    public var beatsPerCut: Int = 4
    /// Shortest cut in seconds when fitting the clips to the song (about: 10 % under is allowed).
    public var minCutLength: Double = 1.0
    /// Cut every `beatsPerCut` beats instead of fitting the clips to the song.
    public var fixedCuts: Bool = false
    /// Start the song at this detected beat (0-based); nil starts at the song's first frame.
    public var songStartBeat: Int?
    /// Longest reel in seconds; nil = as long as the clips and the song allow.
    public var maxLength: Double?
    /// Intro logo cuts out after this many beats (whole or half: 2.5); nil = at the end of the first cut.
    public var introBeats: Double?
    /// Outro logo cuts in this many beats (whole or half) before the end; nil = at the start of the last cut.
    public var outroBeats: Double?
    /// Show the logo at the start / at the end.
    public var showIntroLogo = true
    public var showOutroLogo = true
    /// Logo width as a share of the frame width: `logoWidth` in a vertical reel, `logoWidthLandscape` in a landscape
    /// one (nil: 33 %, optional so settings saved before landscape still read).
    public var logoWidth: Double = 0.66
    public var logoWidthLandscape: Double?
    public static let defaultLandscapeLogoWidth = 0.33

    /// The logo's share of the frame width in a `width`×`height` frame.
    public func logoShare(frameWidth: Int, frameHeight: Int) -> Double {
        frameWidth > frameHeight ? logoWidthLandscape ?? Self.defaultLandscapeLogoWidth : logoWidth
    }
    /// Apply FCP's automatic stabilization to every cut.
    public var stabilize: Bool = true

    public init() {}
}

/// One cut on the timeline, in timeline frames.
public struct Slot: Sendable, Equatable {
    public var clipIndex: Int
    public var startFrame: Int64
    public var endFrame: Int64
    /// Length in half beats (a cut dragged to a half beat is an odd number).
    public var halfBeats: Int
    /// In-point in the file's own time.
    public var sourceIn: RationalTime
    public var speed: RationalTime
    /// Played backwards: the same part of the clip, last frame first.
    public var reversed = false
    /// Length in beats: 2, 2.5 …
    public var beats: Double { Double(halfBeats) / 2 }
    /// "2 beats", "2½ beats", "1 beat", "½ beat".
    public var beatsLabel: String { Slot.beatsLabel(halfBeats: halfBeats) }

    public static func beatsLabel(halfBeats h: Int) -> String {
        let whole = h / 2, half = h % 2 == 1
        let number = half ? (whole == 0 ? "½" : "\(whole)½") : "\(whole)"
        return number + (h == 2 ? " beat" : (h == 1 ? " beat" : " beats"))
    }
}

public struct ReelPlan: Sendable {
    public var frameDuration: RationalTime
    public var slots: [Slot]
    /// Timeline frames of the beats within the reel (for markers).
    public var beatFrames: [Int64]
    /// Timeline frames of every usable beat in the song (also past the reel's end).
    public var beatGrid: [Int64] = []
    /// The beats and the half beats between them (also past the reel's end), for snapping: beats at even
    /// indices, half beats at odd ones. The reel's first frame counts as index -2 (a beat before the first).
    public var halfGrid: [Int64] = []
    /// Timeline frames of the half beats within the reel (for markers).
    public var halfBeatFrames: [Int64] = []
    /// Where in the song the reel starts, in frames of song time.
    public var songInFrames: Int64
    public var introEndFrame: Int64?
    public var outroStartFrame: Int64?
    public var warnings: [String]

    public var totalFrames: Int64 { slots.last?.endFrame ?? 0 }
    public var duration: RationalTime { frameDuration * totalFrames }
}

/// Lays the clips (in order) onto the beats with hard cuts and centred source windows. By default each
/// cut gets the beats left in the song shared over the clips left (between about `minCutLength` seconds
/// and `beatsPerCut` beats), so as many clips as possible fit; with `fixedCuts` every cut is N beats.
/// A cut is shortened to fewer whole beats when its clip is too short, skipped when it can't fill one.
/// Lengths are counted in half beats: automatic cuts are whole beats, a cut the user dragged may end on a half beat.
public enum EditPlanner {
    /// `inPoints`: where the user wants a clip's window to start, in seconds from the clip's start
    /// (by clip index); clamped so the window fits. Clips without one are centred.
    public static func plan(clips: [ClipInfo], beats: [Double], songDuration: Double, settings: PlanSettings,
                            inPoints: [Int: Double] = [:], halfBeatCounts: [Int: Int] = [:], reversed: Set<Int> = [],
                            frameDuration: RationalTime = .fd29_97) -> ReelPlan {
        var warnings: [String] = []
        let fd = frameDuration
        let n = max(1, settings.beatsPerCut)

        // Song start, snapped to the frame grid.
        var songStart = 0.0
        if let b = settings.songStartBeat {
            if b >= 0 && b < beats.count { songStart = beats[b] } else {
                warnings.append("Song start beat \(b) doesn't exist (song has \(beats.count) beats); starting at 0 s.")
            }
        }
        let songIn = RationalTime.roundFrames(songStart, frameDuration: fd)
        var limit = Int64((songDuration / fd.seconds).rounded(.down)) - songIn
        if let maxLen = settings.maxLength { limit = min(limit, Int64((maxLen / fd.seconds).rounded(.down))) }

        // Beats on the timeline (frames > 0, within the song and length limit), unique and sorted.
        var tb: [Int64] = []
        for b in beats.sorted() {
            let f = RationalTime.roundFrames(b, frameDuration: fd) - songIn
            if f > 0 && f <= limit && f != tb.last { tb.append(f) }
        }

        // Shortest cut in beats: the fewest beats that last about minCutLength.
        var minBeats = n
        if !settings.fixedCuts && tb.count >= 2 {
            let gaps = zip(tb, tb.dropFirst()).map { $1 - $0 }.sorted()
            let beatSeconds = (fd * gaps[gaps.count / 2]).seconds
            minBeats = min(n, max(1, Int((0.9 * settings.minCutLength / beatSeconds).rounded(.up))))
        }

        // The half-beat grid: each beat, then the point halfway to the next one.
        var hg: [Int64] = []
        for (i, b) in tb.enumerated() {
            hg.append(b)
            if i + 1 < tb.count, tb[i + 1] - b >= 2 { hg.append((b + tb[i + 1]) / 2) }
            else if i + 1 < tb.count { hg.append(b) }   // beats a frame apart: keep the even/odd pattern
        }
        let start = -2   // the reel's first frame: as if a beat before the first one
        func frame(_ i: Int) -> Int64 { i < 0 ? 0 : hg[i] }

        let floorHalves = 2 * max(1, minBeats)   // the shortest a cut gives way to at the end
        /// Lays the cuts out; `caps` limits cut lengths (in half beats) for the squeeze against the end.
        /// `ranOut`: a clip (not an empty slot) was left over when the song or the length limit ran out.
        func layout(caps: [Int: Int]) -> (slots: [Slot], warnings: [String], ranOut: Bool) {
        var warnings: [String] = []
        var slots: [Slot] = []
        var cur: Int64 = 0
        var curIdx = start   // index in hg at `cur`
        var ranOut = false
        for (ci, clip) in clips.enumerated() {
            // Share the beats left over the clips left, within [minBeats, n] (automatic cuts: whole beats).
            let halvesLeft = hg.count - 1 - curIdx
            let share = Int((Double(halvesLeft / 2) / Double(clips.count - ci)).rounded())
            // A length the user set by dragging the cut's edge wins (as far as the song allows).
            var want = halfBeatCounts[ci].map { max(1, $0) } ?? 2 * (settings.fixedCuts ? n : min(n, max(minBeats, share)))
            if let cap = caps[ci] { want = min(want, cap) }
            // Too few beats left (song or length limit): end the reel on the last full cut.
            // Against the wall: the last cut that fits takes what's left, if that is at least the shortest cut.
            if want > halvesLeft, !settings.fixedCuts, halvesLeft >= floorHalves { want = halvesLeft }
            if want > halvesLeft {
                warnings.append("Not enough beats left for \(clip.name) and later clips; the reel ends at \(fmt(fd * cur)).")
                ranOut = clips[ci...].contains { !$0.isPlaceholder }
                break
            }
            var target = curIdx + want
            // The first cut starts at the first frame, not on a beat: make sure it lasts the minimum too.
            while halfBeatCounts[ci] == nil, caps[ci] == nil, !settings.fixedCuts, target + 2 < hg.count, target - curIdx < 2 * n,
                  (fd * (hg[target] - cur)).seconds < 0.9 * settings.minCutLength { target += 2 }
            var j = target
            func fits(_ endFrame: Int64) -> Bool { fd * (endFrame - cur) * clip.speed <= clip.duration }
            // Too long for the clip: a whole beat shorter at a time (keeping a half-beat end on the half beat).
            while j > curIdx && !fits(frame(j)) { j -= 2 }
            if j <= curIdx || frame(j) <= cur {
                warnings.append("Skipped \(clip.name): \(fmt(clip.duration)) is too short for even one beat"
                                + (clip.speed != RationalTime(1) ? " at 50 % speed." : "."))
                continue
            }
            if j < target {
                warnings.append("Shortened \(clip.name)'s cut to \(Slot.beatsLabel(halfBeats: j - curIdx)): the clip is \(fmt(clip.duration))"
                                + (clip.speed != RationalTime(1) ? " (at 50 % speed it fills half as much)." : "."))
            }
            let end = hg[j]
            let needed = fd * (end - cur) * clip.speed
            let sourceIn = windowStart(clip: clip, needed: needed, wanted: inPoints[ci])
            slots.append(Slot(clipIndex: ci, startFrame: cur, endFrame: end, halfBeats: j - curIdx,
                              sourceIn: sourceIn, speed: clip.speed, reversed: reversed.contains(ci)))
            cur = end
            curIdx = j
        }
        return (slots, warnings, ranOut)
        }

        // The end of the song is a wall: when clips would fall off it, the cuts before it give way first, the
        // last one first, a beat at a time down to the shortest cut (about `minCutLength`, at least one beat),
        // so the clips behind them still fit. Only when every cut is down to that does a clip fall off.
        // Fixed cuts don't give way.
        var caps: [Int: Int] = [:]
        var laid = layout(caps: caps)
        while laid.ranOut, !settings.fixedCuts {
            guard let s = laid.slots.last(where: { $0.halfBeats > floorHalves }) else { break }
            caps[s.clipIndex] = max(floorHalves, s.halfBeats - 2)
            laid = layout(caps: caps)
        }
        let slots = laid.slots
        warnings += laid.warnings
        if !caps.isEmpty {
            warnings.append("Squeezed \(caps.count) cut\(caps.count == 1 ? "" : "s") at the end so the clips fit the song.")
        }
        let cur = slots.last?.endFrame ?? 0
        let total = cur
        var intro: Int64?
        var outro: Int64?
        if settings.showIntroLogo, let first = slots.first {
            if let ib = settings.introBeats, ib > 0 {
                let idx = start + Int((ib * 2).rounded())
                intro = hg.indices.contains(idx) ? min(hg[idx], total) : first.endFrame
            } else {
                intro = first.endFrame
            }
        }
        if settings.showOutroLogo, slots.count >= 2 || !settings.showIntroLogo, let last = slots.last {
            if let ob = settings.outroBeats, ob > 0, let endIdx = hg.lastIndex(of: total), endIdx - Int((ob * 2).rounded()) >= start {
                let idx = endIdx - Int((ob * 2).rounded())
                outro = frame(idx)
            } else {
                outro = last.startFrame
            }
            if let i = intro, let o = outro, o < i {
                warnings.append("Intro and outro logos overlap; the outro starts where the intro ends.")
                outro = i
            }
            if outro == total { outro = nil }
        }

        var plan = ReelPlan(frameDuration: fd, slots: slots, beatFrames: tb.filter { $0 <= total }, songInFrames: songIn,
                            introEndFrame: intro, outroStartFrame: outro, warnings: warnings)
        plan.beatGrid = tb
        plan.halfGrid = hg
        plan.halfBeatFrames = hg.indices.filter { $0 % 2 == 1 && hg[$0] < total && hg[$0] != hg[$0 - 1] }.map { hg[$0] }
        return plan
    }

    /// Start of a `needed`-long window in the clip, on the clip's frame grid: at `wanted` seconds from the
    /// clip's start (clamped so it fits), or centred.
    public static func windowStart(clip: ClipInfo, needed: RationalTime, wanted: Double?) -> RationalTime {
        let maxK = max(0, (clip.duration - needed).floorDiv(clip.frameDuration))
        let k: Int64
        if let w = wanted {
            k = min(max(0, Int64((w / clip.frameDuration.seconds).rounded())), maxK)
        } else {
            k = ((clip.duration - needed) / RationalTime(2)).floorDiv(clip.frameDuration)
        }
        return clip.start + clip.frameDuration * max(0, k)
    }

    static func fmt(_ t: RationalTime) -> String { String(format: "%.2f s", t.seconds) }
}

/// Turns a plan into the FCPXML timeline.
public enum ReelTimelineBuilder {
    public static func timeline(plan: ReelPlan, clips: [ClipInfo], song: SongInfo, logo: LogoInfo?,
                                settings: PlanSettings, projectName: String, eventName: String = "ReelPrep",
                                transforms: [Int: FCPTransform] = [:], format: FCPFormat = .reel2997) -> FCPTimeline {
        let fd = plan.frameDuration
        var assets: [FCPAsset] = []
        var assetOfClip: [Int: Int] = [:]
        for s in plan.slots where assetOfClip[s.clipIndex] == nil && !clips[s.clipIndex].isPlaceholder {
            let c = clips[s.clipIndex]
            assetOfClip[s.clipIndex] = assets.count
            assets.append(FCPAsset(name: c.name, url: c.url, start: c.start, duration: c.duration,
                                   kind: .video(c.format, hasAudio: c.hasAudio, audioChannels: c.audioChannels,
                                                audioRate: c.audioRate)))
        }
        let spine = plan.slots.map { s in
            clips[s.clipIndex].isPlaceholder ? FCPSpineClip.gap(duration: fd * (s.endFrame - s.startFrame)) :
            FCPSpineClip(assetIndex: assetOfClip[s.clipIndex]!, name: clips[s.clipIndex].name,
                         duration: fd * (s.endFrame - s.startFrame), sourceIn: s.sourceIn, speed: s.speed,
                         transform: transforms[s.clipIndex] ?? .identity, stabilize: settings.stabilize, volumeDB: -96,  // clip sound always muted (the user, 2026-11-10)
                         reversed: s.reversed)
        }

        let songIndex = assets.count
        assets.append(FCPAsset(name: song.name, url: song.url, duration: song.duration,
                               kind: .audio(channels: song.channels, rate: song.sampleRate)))
        var markers = plan.beatFrames.enumerated().map { FCPMarker(time: fd * $0.element, name: "Beat \($0.offset + 1)") }
        // Half beats: "Beat 3½" halfway between beats 3 and 4.
        for h in plan.halfBeatFrames {
            let before = plan.beatFrames.lastIndex { $0 < h } ?? -1
            markers.append(FCPMarker(time: fd * h, name: before >= 0 ? "Beat \(before + 1)½" : "½"))
        }
        markers.sort { $0.time < $1.time }
        let music = FCPMusic(assetIndex: songIndex, name: song.name, sourceIn: fd * plan.songInFrames,
                             duration: plan.duration, markers: markers)

        var overlays: [FCPOverlay] = []
        if let logo {
            let logoIndex = assets.count
            let fmt = FCPFormat(name: "FFVideoFormatRateUndefined", frameDuration: nil, width: logo.width,
                                height: logo.height, colorSpace: "1-13-1")
            assets.append(FCPAsset(name: logo.name, url: logo.url, duration: .zero, kind: .still(fmt)))
            let t = FCPTransform(scale: logoScale(logo: logo, frameWidth: format.width, frameHeight: format.height,
                                                  widthShare: settings.logoShare(frameWidth: format.width, frameHeight: format.height)))
            if let e = plan.introEndFrame, e > 0 {
                overlays.append(FCPOverlay(assetIndex: logoIndex, name: "\(logo.name) (intro)", start: .zero,
                                           duration: fd * e, transform: t))
            }
            if let o = plan.outroStartFrame, o < plan.totalFrames {
                overlays.append(FCPOverlay(assetIndex: logoIndex, name: "\(logo.name) (outro)", start: fd * o,
                                           duration: fd * (plan.totalFrames - o), transform: t))
            }
        }
        return FCPTimeline(eventName: eventName, projectName: projectName, format: format, assets: assets,
                           clips: spine, overlays: overlays, music: music)
    }

    /// FCP fits a still into the frame (whole image visible); this is the scale on top of that
    /// which makes the logo `widthShare` of the frame width.
    public static func logoScale(logo: LogoInfo, frameWidth: Int, frameHeight: Int, widthShare: Double) -> Double {
        let fit = min(Double(frameWidth) / Double(logo.width), Double(frameHeight) / Double(logo.height))
        let fittedWidth = Double(logo.width) * fit
        return widthShare * Double(frameWidth) / fittedWidth
    }
}
