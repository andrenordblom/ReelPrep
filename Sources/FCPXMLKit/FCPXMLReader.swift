import Foundation

/// A reel read back from an FCPXML that ReelPrep wrote: the cuts in order, the song and the logo, in seconds.
/// Only what `FCPXMLWriter` writes is understood (asset-clips and gaps in the spine, the logo on lane 1, the
/// song on lane -1); a project rearranged in Final Cut may come back partly.
public struct FCPImportedReel: Sendable {
    public struct Cut: Sendable {
        /// The clip's file; nil for an empty slot (a gap).
        public var url: URL?
        public var name: String
        /// Where the cut sits on the reel and how long it is, in seconds.
        public var offset: Double
        public var duration: Double
        /// Where the cut starts in the file, in seconds from the file's first frame (its timecode start = 0).
        /// Final Cut's local starts are put on project frames, so this can be up to a frame early (late when reversed).
        public var sourceIn: Double
        public var speed: Double = 1
        public var reversed = false
        public var positionX = 0.0, positionY = 0.0, scale = 1.0, rotation = 0.0
        public var scaleEnd: Double?
    }
    public var projectName = ""
    /// The project's frame size (its sequence's format); nil when the file doesn't say.
    public var width: Int?
    public var height: Int?
    public var cuts: [Cut] = []
    public var song: URL?
    /// Seconds into the song at the reel's first frame.
    public var songIn = 0.0
    public var logo: URL?
    /// The logo's scale on top of Final Cut's fit.
    public var logoScale: Double?
    /// Where the intro logo ends and the outro logo starts, in reel seconds (nil: that logo is off).
    public var introEnd: Double?
    public var outroStart: Double?

    public init() {}
}

public enum FCPXMLReader {
    public enum ReadError: Error, CustomStringConvertible {
        case notFCPXML, noProject, noCuts
        public var description: String {
            switch self {
            case .notFCPXML: return "it isn't an FCPXML file"
            case .noProject: return "it has no project"
            case .noCuts: return "its project has no clips ReelPrep can read"
            }
        }
    }

    public static func read(_ url: URL) throws -> FCPImportedReel {
        // An .fcpxmld bundle keeps the document inside.
        var file = url
        var isDir: ObjCBool = false
        if FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir), isDir.boolValue {
            file = url.appendingPathComponent("Info.fcpxml")
        }
        return try read(xml: String(contentsOf: file, encoding: .utf8))
    }

    public static func read(xml: String) throws -> FCPImportedReel {
        let doc = try XMLDocument(xmlString: xml, options: [])
        guard doc.rootElement()?.name == "fcpxml" else { throw ReadError.notFCPXML }

        struct Asset { var url: URL?; var start: Double; var duration: Double }
        var assets: [String: Asset] = [:]
        for case let a as XMLElement in try doc.nodes(forXPath: "//resources/asset") {
            guard let id = a.attr("id") else { continue }
            let src = a.elements(forName: "media-rep").first?.attr("src") ?? a.attr("src")
            assets[id] = Asset(url: src.flatMap(fileURL), start: seconds(a.attr("start")) ?? 0,
                               duration: seconds(a.attr("duration")) ?? 0)
        }
        guard let project = try doc.nodes(forXPath: "//project").first as? XMLElement else { throw ReadError.noProject }
        guard let spine = try project.nodes(forXPath: "sequence/spine").first as? XMLElement else { throw ReadError.noCuts }

        var reel = FCPImportedReel()
        reel.projectName = project.attr("name") ?? ""
        if let fid = (try? project.nodes(forXPath: "sequence").first as? XMLElement)??.attr("format"),
           let f = try doc.nodes(forXPath: "//resources/format[@id='\(fid)']").first as? XMLElement {
            reel.width = f.attr("width").flatMap(Int.init)
            reel.height = f.attr("height").flatMap(Int.init)
        }
        for item in spine.children?.compactMap({ $0 as? XMLElement }) ?? [] {
            let offset = seconds(item.attr("offset")) ?? 0
            let duration = seconds(item.attr("duration")) ?? 0
            let localStart = seconds(item.attr("start")) ?? 0
            // Connected items are placed in this item's local time.
            func onReel(_ local: Double) -> Double { offset + (local - localStart) }
            switch item.name {
            case "gap":
                reel.cuts.append(.init(url: nil, name: item.attr("name") ?? "Empty", offset: offset, duration: duration, sourceIn: 0))
            case "asset-clip", "clip":
                guard let ref = item.attr("ref"), let asset = assets[ref] else { continue }
                var cut = FCPImportedReel.Cut(url: asset.url, name: item.attr("name") ?? "", offset: offset,
                                              duration: duration, sourceIn: localStart - asset.start)
                let points = (try? item.nodes(forXPath: "timeMap/timept"))?.compactMap { $0 as? XMLElement } ?? []
                if points.count >= 2, let t0 = seconds(points[0].attr("time")), let v0 = seconds(points[0].attr("value")),
                   let t1 = seconds(points[1].attr("time")), let v1 = seconds(points[1].attr("value")), t1 > t0 {
                    // The map runs over the whole file: local time t0…t1 shows file time v0…v1.
                    cut.speed = abs(v1 - v0) / (t1 - t0)
                    cut.reversed = v1 < v0
                    let used = duration * cut.speed
                    cut.sourceIn = cut.reversed ? asset.duration - used - (localStart - t0) * cut.speed
                                                : (localStart - t0) * cut.speed
                }
                if let t = item.elements(forName: "adjust-transform").first {
                    let p = numbers(t.attr("position"))
                    if p.count == 2 { cut.positionX = p[0]; cut.positionY = p[1] }
                    if let s = numbers(t.attr("scale")).first { cut.scale = s }
                    if let r = t.attr("rotation").flatMap(Double.init) { cut.rotation = r }
                    let keys = (try? t.nodes(forXPath: "param[@name='scale']/keyframeAnimation/keyframe"))?
                        .compactMap { ($0 as? XMLElement).flatMap { numbers($0.attr("value")).first } } ?? []
                    if let first = keys.first, let last = keys.last, keys.count >= 2 {
                        cut.scale = first
                        cut.scaleEnd = last
                    }
                }
                reel.cuts.append(cut)
            default:
                continue
            }
            // The logo (lane 1) and the song (lane -1), connected to this item.
            for child in item.children?.compactMap({ $0 as? XMLElement }) ?? [] {
                guard let lane = child.attr("lane").flatMap(Int.init), let ref = child.attr("ref") else { continue }
                let start = onReel(seconds(child.attr("offset")) ?? 0)
                let length = seconds(child.attr("duration")) ?? 0
                if lane > 0, child.name == "video" {
                    reel.logo = reel.logo ?? assets[ref]?.url
                    if reel.logoScale == nil, let t = child.elements(forName: "adjust-transform").first {
                        reel.logoScale = numbers(t.attr("scale")).first
                    }
                    let name = child.attr("name") ?? ""
                    if name.hasSuffix("(outro)") || (!name.hasSuffix("(intro)") && start > 0.01) {
                        reel.outroStart = start
                    } else {
                        reel.introEnd = start + length
                    }
                } else if lane < 0, reel.song == nil {
                    reel.song = assets[ref]?.url
                    reel.songIn = (seconds(child.attr("start")) ?? 0) - (assets[ref]?.start ?? 0)
                }
            }
        }
        guard reel.cuts.contains(where: { $0.url != nil }) else { throw ReadError.noCuts }
        return reel
    }

    /// "1001/30000s", "3s" → seconds.
    static func seconds(_ s: String?) -> Double? {
        guard var t = s?.trimmingCharacters(in: .whitespaces), t.hasSuffix("s") else { return nil }
        t.removeLast()
        let parts = t.split(separator: "/")
        if parts.count == 2, let a = Double(parts[0]), let b = Double(parts[1]), b != 0 { return a / b }
        return Double(t)
    }

    static func numbers(_ s: String?) -> [Double] {
        (s ?? "").split(separator: " ").compactMap { Double($0) }
    }

    /// The file a media-rep points at. (A file with "%" in its name went to Final Cut as a hard link under
    /// another name, which doesn't lead back to it: that clip comes back missing.)
    static func fileURL(_ src: String) -> URL? {
        guard let u = URL(string: src), u.isFileURL else { return nil }
        return u.standardizedFileURL
    }
}

extension XMLElement {
    func attr(_ name: String) -> String? { attribute(forName: name)?.stringValue }
}
