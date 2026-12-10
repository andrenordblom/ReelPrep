import Foundation
import FCPXMLKit

/// The reel's frame: vertical 9:16 (1080×1920, for Reels and Shorts) or landscape 16:9 (1920×1080).
public enum ReelShape: String, Codable, Sendable, CaseIterable, Identifiable {
    case vertical, landscape

    public var id: String { rawValue }
    public var name: String { self == .vertical ? "Vertical" : "Landscape" }
    public var width: Int { self == .vertical ? 1080 : 1920 }
    public var height: Int { self == .vertical ? 1920 : 1080 }
    public var other: ReelShape { self == .vertical ? .landscape : .vertical }
    /// Width over height.
    public var aspect: Double { Double(width) / Double(height) }

    /// The timeline format: 29.97 fps, Rec. 709.
    public var format: FCPFormat { self == .vertical ? .reel2997 : .landscape2997 }

    /// The shape of a frame `width`×`height` (square counts as vertical).
    public init(width: Int, height: Int) { self = width > height ? .landscape : .vertical }
}

extension FCPFormat {
    /// The landscape reel: 1920×1080, 29.97 fps, Rec. 709.
    public static let landscape2997 = FCPFormat(name: "FFVideoFormat1080p2997", frameDuration: .fd29_97,
                                                width: 1920, height: 1080, colorSpace: "1-1-1 (Rec. 709)")
}

extension Reframe {
    /// Clamped for a `w`×`h` clip in a frame of `shape`.
    public func clamped(w: Double, h: Double, in shape: ReelShape) -> Reframe {
        clamped(w: w, h: h, frameW: Double(shape.width), frameH: Double(shape.height))
    }

    public func fcpTransform(w: Double, h: Double, in shape: ReelShape) -> FCPTransform {
        fcpTransform(w: w, h: h, frameW: Double(shape.width), frameH: Double(shape.height))
    }

    /// This framing of a `w`×`h` clip in a `from` frame, carried over to a `to` frame: the same point of the clip
    /// in the middle, the same zoom (over that frame's fill), tilt and zoom effect; then clamped so the new frame
    /// stays covered. Landscape to vertical is a crop down the middle of the landscape framing.
    public func carried(w: Double, h: Double, from: ReelShape, to: ReelShape) -> Reframe {
        let a = clamped(w: w, h: h, in: from)
        guard from != to else { return a }
        let (fromW, _) = a.renderedSize(w: w, h: h, frameW: Double(from.width), frameH: Double(from.height))
        let (toW, _) = a.renderedSize(w: w, h: h, frameW: Double(to.width), frameH: Double(to.height))
        let k = toW / fromW
        return Reframe(zoom: a.zoom, dx: a.dx * k, dy: a.dy * k, angle: a.angle, push: a.push).clamped(w: w, h: h, in: to)
    }

    /// The left-right range of the clip's centre in a frame of `shape` (0...0 when the clip has no room to move).
    public func horizontalRange(w: Double, h: Double, in shape: ReelShape) -> ClosedRange<Double> {
        var l = self, r = self
        l.dx = -1e7; r.dx = 1e7
        let lo = l.clamped(w: w, h: h, in: shape).dx, hi = r.clamped(w: w, h: h, in: shape).dx
        return min(lo, hi)...max(lo, hi)
    }
}
