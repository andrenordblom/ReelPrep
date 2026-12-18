import AppKit
import CryptoKit
import Foundation
import Observation
import UniformTypeIdentifiers
import FCPXMLKit
import ReelCore
import ReelMedia

/// The app's state: everything dropped on the window, and the cuts and per-clip choices.
/// Drops are sorted into clips, the song and the logo and loaded in place; the timeline fills itself.
@MainActor @Observable
public final class ReelProject {
    public private(set) var clipURLs: [URL] = []
    public private(set) var songURL: URL?
    public private(set) var logoURL: URL?
    /// Messages about files that were left out or replaced (shown until the next drop).
    public var notices: [String] = []

    /// All clips, in reel order (what doesn't fit the song comes last, unused); empty slots too.
    public private(set) var clips: [ClipInfo] = [] { didSet { edited() } }
    /// Clips the user left out of the reel (still in the library).
    public var excluded: Set<URL> = [] { didSet { edited() } }
    /// The clips the reel is planned from; `Slot.clipIndex` indexes this.
    public var reelClips: [ClipInfo] { clips.filter { !excluded.contains($0.url) } }
    public private(set) var song: SongInfo?
    public private(set) var logo: LogoInfo?
    public private(set) var proxies: [URL: URL] = [:]
    public let beats = BeatEditorModel()
    /// Where the user put each clip's window (seconds from the clip's start) and its framing.
    public var inPoints: [URL: Double] = [:] { didSet { edited() } }
    /// The framing in the reel's current shape; the other shape's waits in `shelvedReframes` (each shape keeps its own).
    public var reframes: [URL: Reframe] = [:] { didSet { edited() } }
    /// The reel's frame: vertical (9:16) or landscape (16:9). Change it with `switchShape`.
    public private(set) var shape: ReelShape = .vertical { didSet { edited() } }
    /// The framing in the other shape, kept for switching back and for exporting both.
    public private(set) var shelvedReframes: [URL: Reframe] = [:] { didSet { edited() } }
    /// Cut lengths in half beats the user set by dragging a cut's edge on the timeline (5 = 2½ beats).
    public var halfBeatCounts: [URL: Int] = [:] { didSet { edited() } }
    /// Clips played backwards (their window, last frame first).
    public var reversed: Set<URL> = [] { didSet { edited(); makeReversedProxies() } }
    /// The preview copies played backwards, for the reversed clips (made when a clip is first reversed).
    public private(set) var reversedProxies: [URL: URL] = [:]
    @ObservationIgnored private var reversing: Set<URL> = []
    public var settings: PlanSettings { didSet { saveSettings(); edited() } }
    public var selectedClip: URL?
    public private(set) var loading = false
    public private(set) var loadingStatus = ""
    public private(set) var loadingProgress = 0.0
    public var exportMessage: String?
    /// The editor "Open in Editor" writes for and opens (remembered; not an edit to undo).
    public var editor: Editor = .finalCut { didSet { defaults.set(editor.rawValue, forKey: "editor") } }
    /// The level grid over the preview, while the tilt is being set.
    public var levelGrid = false
    @ObservationIgnored private var refreshAgain = false

    /// The customers (templates: logo, settings, music library), by name; and the one this reel is for.
    public internal(set) var customers: [Customer] = []
    public internal(set) var customerID: UUID? { didSet { defaults.set(customerID?.uuidString, forKey: "customer") } }
    public var customer: Customer? { customers.first { $0.id == customerID } }
    /// Where the customers are kept; nil: not saved (tests).
    @ObservationIgnored public var customerStore: CustomerStore? = CustomerStore() { didSet { customers = customerStore?.all() ?? [] } }

    /// Undo: everything the user edits (the cuts and their order, empty slots, left-out clips, in-points,
    /// framing, cut lengths, logo and cut settings, beats), as snapshots. Changes close together (a drag,
    /// a slider) are one step: a step ends after 0.6 s without changes.
    struct EditState {
        var clipURLs: [URL], clips: [ClipInfo], excluded: Set<URL>, inPoints: [URL: Double], reframes: [URL: Reframe]
        var shape: ReelShape = .vertical, shelvedReframes: [URL: Reframe] = [:]
        var halfBeatCounts: [URL: Int], reversed: Set<URL>, settings: PlanSettings, beats: BeatList
    }
    @ObservationIgnored private var undoStack: [EditState] = []
    @ObservationIgnored private var redoStack: [EditState] = []
    /// The state before the change being made now (or the current one when nothing is changing).
    @ObservationIgnored private var settled: EditState?
    @ObservationIgnored private var burst: Task<Void, Never>?
    /// Off while restoring a step and while files are loading (a drop isn't an edit to undo).
    @ObservationIgnored private var recording = true
    /// Where the edit is saved as you work (one file per shoot folder); nil: not saved (tests).
    @ObservationIgnored public var projectsFolder: URL? = ReelProject.defaultProjectsFolder
    /// Off while a saved edit or an FCPXML is being opened (the half-loaded state isn't saved over it).
    @ObservationIgnored private var opening = false
    /// After Clear All, the next drop starts fresh instead of picking up the folder's saved edit.
    @ObservationIgnored private var freshStart = false
    @ObservationIgnored private var lastSaved: Data?
    /// How Clear All gets rid of the saved edit (tests delete instead of using the Trash).
    @ObservationIgnored var discard: (URL) -> Void = { try? FileManager.default.trashItem(at: $0, resultingItemURL: nil) }

    /// Where settings are remembered (tests use their own suite so they don't touch the user's).
    @ObservationIgnored var defaults = UserDefaults.standard

    public init() {
        var s = PlanSettings()
        if defaults.integer(forKey: "beatsPerCut") > 0 { s.beatsPerCut = defaults.integer(forKey: "beatsPerCut") }
        if defaults.double(forKey: "minCutLength") > 0 { s.minCutLength = defaults.double(forKey: "minCutLength") }
        s.fixedCuts = defaults.bool(forKey: "fixedCuts")
        settings = s
        editor = defaults.string(forKey: "editor").flatMap(Editor.init(rawValue:)) ?? .finalCut
        customers = customerStore?.all() ?? []
        customerID = defaults.string(forKey: "customer").flatMap(UUID.init(uuidString:)).flatMap { id in customers.contains { $0.id == id } ? id : nil }
        beats.undoHost = self
        settled = state
    }

    var state: EditState {
        EditState(clipURLs: clipURLs, clips: clips, excluded: excluded, inPoints: inPoints, reframes: reframes,
                  shape: shape, shelvedReframes: shelvedReframes, halfBeatCounts: halfBeatCounts,
                  reversed: reversed, settings: settings, beats: beats.beats)
    }

    /// Called on every edit: the first change of a step saves the state before it.
    func edited() {
        guard recording else { return }
        if burst == nil, let s = settled {
            undoStack.append(s)
            if undoStack.count > 200 { undoStack.removeFirst() }
            redoStack = []
            updateUndoButtons()
        }
        burst?.cancel()
        burst = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(600))
            if !Task.isCancelled { self?.settle() }
        }
    }

    private func settle() {
        burst?.cancel()
        burst = nil
        settled = state
        autosave()
    }

    public func undo() {
        settle()
        guard let previous = undoStack.popLast() else { return }
        redoStack.append(state)
        apply(previous)
    }

    public func redo() {
        settle()
        guard let next = redoStack.popLast() else { return }
        undoStack.append(state)
        apply(next)
    }

    private func apply(_ s: EditState) {
        recording = false
        clipURLs = s.clipURLs
        clips = s.clips
        excluded = s.excluded
        inPoints = s.inPoints
        reframes = s.reframes
        shape = s.shape
        shelvedReframes = s.shelvedReframes
        halfBeatCounts = s.halfBeatCounts
        reversed = s.reversed
        settings = s.settings
        beats.restore(s.beats)
        recording = true
        settled = s
        if let sel = selectedClip, !clips.contains(where: { $0.url == sel }) { selectedClip = nil }
        updateUndoButtons()
    }

    /// Forgets the undo history (a new reel, or a new song: older steps had other beats).
    func clearUndo() {
        undoStack = []
        redoStack = []
        settle()
        updateUndoButtons()
    }

    private func updateUndoButtons() {
        beats.canUndo = !undoStack.isEmpty
        beats.canRedo = !redoStack.isEmpty
    }

    func saveSettings() {
        defaults.set(settings.beatsPerCut, forKey: "beatsPerCut")
        defaults.set(settings.minCutLength, forKey: "minCutLength")
        defaults.set(settings.fixedCuts, forKey: "fixedCuts")
    }

    public var hasEverything: Bool { song != nil && clips.contains { !$0.isPlaceholder } }

    // MARK: Drops

    /// Adds dropped files (folders one level deep) and loads what's new.
    public func drop(_ urls: [URL]) async {
        // A project ReelPrep wrote for Final Cut: rebuild the reel from it.
        if let x = urls.first(where: { ["fcpxml", "fcpxmld"].contains($0.pathExtension.lowercased()) }) {
            await openFCPXML(x)
            return
        }
        let wasEmpty = clips.isEmpty && songURL == nil
        add(urls)
        // The same shoot dropped again: carry on with its saved edit (Clear All first to start over).
        if wasEmpty, !freshStart, let doc = savedDocument(for: exportFolder) {
            let notes = notices
            await open(doc)
            add(urls)
            notices = notes + notices
            await refresh()
            return
        }
        freshStart = false
        await refresh()
    }

    /// Sorts files into clips, the song and the logo (without loading them).
    public func add(_ urls: [URL]) {
        var newNotices: [String] = []
        var rejected: [String] = []
        var songs: [URL] = []
        for url in urls {
            var isDir: ObjCBool = false
            guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir) else { continue }
            let files = isDir.boolValue
                ? ((try? FileManager.default.contentsOfDirectory(at: url, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles])) ?? [])
                    .sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
                : [url]
            for f in files {
                switch MediaTypes.kind(of: f) {
                case .video: if !clipURLs.contains(f) { clipURLs.append(f) }
                case .audio: songs.append(f)
                case .logo:
                    if logoURL != nil && logoURL != f { newNotices.append("Logo replaced by \(f.lastPathComponent).") }
                    logoURL = f
                case nil:
                    if !(isDir.boolValue && f.hasDirectoryPath) { rejected.append(f.lastPathComponent) }
                }
            }
        }
        if let s = songs.first {
            if songURL != nil && songURL != s { newNotices.append("Song replaced by \(s.lastPathComponent).") }
            songURL = s
            addToCustomerLibrary(songs)
            if songs.count > 1 {
                newNotices.append("One song per reel: kept \(s.lastPathComponent), left out \(songs.dropFirst().map(\.lastPathComponent).joined(separator: ", ")).")
            }
        }
        if !rejected.isEmpty {
            newNotices.append("Not supported, left out: \(rejected.joined(separator: ", ")). Clips: .mov .mp4 .m4v · song: .mp3 .m4a .wav .aif .aac · logo: .png")
        }
        notices = newNotices
    }

    /// Removes a clip from the library (and the reel).
    public func removeClip(_ url: URL) {
        clipURLs.removeAll { $0 == url }
        clips.removeAll { $0.url == url }
        excluded.remove(url)
        inPoints[url] = nil
        reframes[url] = nil
        shelvedReframes[url] = nil
        halfBeatCounts[url] = nil
        reversed.remove(url)
        if selectedClip == url { selectedClip = nil }
    }

    /// Takes the song out (no beats, no cuts until another is dropped).
    public func removeSong() {
        beats.close()
        songURL = nil
        song = nil
    }

    /// Takes the logo out (and stops remembering it).
    public func removeLogo() {
        logoURL = nil
        logo = nil
        defaults.removeObject(forKey: "logoPath")
    }

    /// Clear All: starts over and forgets the reel's saved edit (to the Trash, so it can be put back), so it
    /// neither opens at the next launch nor comes back when the shoot's clips are dropped again.
    public func clearAll() {
        burst?.cancel()
        burst = nil
        if let url = documentURL(for: exportFolder), FileManager.default.fileExists(atPath: url.path) { discard(url) }
        defaults.removeObject(forKey: "lastProject")
        lastSaved = nil
        clear()
        // Working for a customer: the next reel starts with their logo, settings and the next song.
        if customer != nil { applyCustomer(nextSong: true) }
    }

    /// Starts a new reel: forgets the clips, the song and the logo; keeps the settings.
    public func clear() {
        removeLogo()
        beats.stop()
        clipURLs = []
        clips = []
        excluded = []
        inPoints = [:]
        reframes = [:]
        shelvedReframes = [:]
        halfBeatCounts = [:]
        reversed = []
        songURL = nil
        song = nil
        selectedClip = nil
        notices = []
        beats.close()
        clearUndo()
        freshStart = true
    }

    /// Loads whatever was dropped and isn't loaded yet: the logo, the song and its beats, new clips
    /// (added at the end of the reel in capture order), and their preview copies.
    public func refresh() async {
        if loading { refreshAgain = true; return }
        loading = true
        recording = false
        let songBefore = song?.url
        defer {
            recording = true
            if song?.url != songBefore { clearUndo() } else { settle() }
            loading = false
            loadingStatus = ""
            autosave()
            if refreshAgain { refreshAgain = false; Task { await refresh() } }
        }
        if let l = logoURL, logo?.url != l {
            do {
                logo = try MediaProbe.logo(l)
                defaults.set(l.path, forKey: "logoPath")
            } catch {
                notices.append("\(error)")
                logoURL = logo?.url
            }
        }
        if let s = songURL, song?.url != s {
            loadingStatus = "Finding the beats…"
            loadingProgress = 0
            do {
                let info = try await MediaProbe.song(s)
                await beats.open(s)
                if beats.songURL == s { song = info } else { throw MediaError.unsupported(beats.message ?? "Couldn't read \(s.lastPathComponent).") }
            } catch {
                notices.append("\(error)")
                songURL = song?.url
            }
        }
        let known = Set(clips.map(\.url))
        let new = clipURLs.filter { !known.contains($0) }
        if !new.isEmpty {
            loadingStatus = "Reading \(new.count) clip\(new.count == 1 ? "" : "s")…"
            var infos: [ClipInfo] = []
            var unreadable: [URL] = []
            for (i, u) in new.enumerated() {
                loadingProgress = Double(i) / Double(new.count)
                do { infos.append(try await MediaProbe.clip(u)) } catch { unreadable.append(u) }
            }
            clips += sortedByCaptureTime(infos)
            if !unreadable.isEmpty {
                clipURLs.removeAll { unreadable.contains($0) }
                notices.append("Couldn't read, left out: \(unreadable.map(\.lastPathComponent).joined(separator: ", "))")
            }
        }
        let todo = clips.filter { !$0.isPlaceholder && proxies[$0.url] == nil }.map(\.url)
        if !todo.isEmpty {
            var done = 0
            loadingProgress = 0
            loadingStatus = "Making preview copies… 0 of \(todo.count)"
            await withTaskGroup(of: (URL, URL?).self) { group in
                var it = todo.makeIterator()
                for _ in 0..<min(3, todo.count) { if let u = it.next() { group.addTask { (u, try? await Proxies.make(for: u)) } } }
                while let (u, p) = await group.next() {
                    if let p { proxies[u] = p }
                    done += 1
                    loadingProgress = Double(done) / Double(todo.count)
                    loadingStatus = "Making preview copies… \(done) of \(todo.count)"
                    if let n = it.next() { group.addTask { (n, try? await Proxies.make(for: n)) } }
                }
            }
        }
        if selectedClip == nil {
            selectedClip = plan.slots.first.flatMap { reelClips[safe: $0.clipIndex]?.url } ?? clips.first { !$0.isPlaceholder }?.url
        }
    }

    /// Loads everything, after any load already running (opening a saved edit needs the clips read first).
    func loadAll() async {
        while loading { try? await Task.sleep(for: .milliseconds(50)) }
        await refresh()
        while loading { try? await Task.sleep(for: .milliseconds(50)) }
    }

    /// The same as dropping these files and waiting for them to load (scripts and launch arguments).
    public func continueToEditor() async { await refresh() }

    // MARK: The edit

    public var plan: ReelPlan {
        guard let song else { return EditPlanner.plan(clips: [], beats: [], songDuration: 0, settings: settings) }
        var wanted: [Int: Double] = [:]
        let reel = reelClips
        var counts: [Int: Int] = [:]
        var backwards: Set<Int> = []
        for (i, c) in reel.enumerated() {
            if let w = inPoints[c.url] { wanted[i] = w }
            if let n = halfBeatCounts[c.url] { counts[i] = n }
            if reversed.contains(c.url) { backwards.insert(i) }
        }
        return EditPlanner.plan(clips: reel, beats: beats.beats.times, songDuration: song.duration.seconds,
                                settings: settings, inPoints: wanted, halfBeatCounts: counts, reversed: backwards)
    }

    /// Where the reel starts in the song, in song seconds (the beat it starts on, snapped to the frame grid).
    public var songStart: Double {
        let p = plan
        return (p.frameDuration * p.songInFrames).seconds
    }

    /// Starts the reel on the beat nearest `seconds` of song time, or at the song's first frame if that is nearer.
    public func setSongStart(near seconds: Double) {
        var best: Int?
        var bestDistance = abs(seconds)
        for (i, t) in beats.beats.times.enumerated() where abs(t - seconds) < bestDistance {
            best = i
            bestDistance = abs(t - seconds)
        }
        if settings.songStartBeat != best { settings.songStartBeat = best }
    }

    /// Whether the preview plays `url` from its backwards copy (reversed, and the copy is made).
    public func previewBackwards(_ url: URL) -> Bool { reversed.contains(url) && reversedProxies[url] != nil }

    /// The preview copy a clip plays from: the backwards one for a reversed clip once it's made.
    public func previewProxy(_ url: URL) -> URL? { previewBackwards(url) ? reversedProxies[url] : proxies[url] }

    /// Makes the backwards preview copies the reversed clips don't have yet (in the background).
    func makeReversedProxies() {
        for url in reversed where url.isFileURL && reversedProxies[url] == nil && !reversing.contains(url) {
            reversing.insert(url)
            Task { @MainActor in
                if let r = try? await Proxies.makeReversed(for: url) { reversedProxies[url] = r }
                reversing.remove(url)
            }
        }
    }

    public func moveClips(from: IndexSet, to: Int) { clips.move(fromOffsets: from, toOffset: to) }

    /// Puts `url` just before `target` in the reel order (nil: right after the last clip that's in the reel),
    /// and back in the reel if it was left out.
    public func move(_ url: URL, before target: URL?) {
        guard url != target, let from = clips.firstIndex(where: { $0.url == url }) else { return }
        excluded.remove(url)
        let lastPlaced = plan.slots.last.flatMap { reelClips[safe: $0.clipIndex]?.url }
        let c = clips.remove(at: from)
        var to: Int
        if let t = target, let i = clips.firstIndex(where: { $0.url == t }) {
            to = i
        } else if let l = lastPlaced, l != url, let i = clips.firstIndex(where: { $0.url == l }) {
            to = i + 1
        } else {
            to = from
        }
        clips.insert(c, at: min(max(0, to), clips.count))
    }

    /// Puts `url` (from the library) into the reel just before `target` (nil: after the last cut). The cuts
    /// after it move along by one; the first empty slot after it closes, so the cuts beyond that stay where
    /// they are. With no empty slot, the last cut that no longer fits the song spills off the end.
    public func insert(_ url: URL, before target: URL?) {
        guard url != target, let from = clips.firstIndex(where: { $0.url == url }), !clips[from].isPlaceholder else { return }
        let before = clips
        let lastPlaced = plan.slots.last.flatMap { reelClips[safe: $0.clipIndex]?.url }
        var list = clips
        let c = list.remove(at: from)
        let to: Int
        if let t = target, let i = list.firstIndex(where: { $0.url == t }) {
            to = i
        } else if let l = lastPlaced, l != url, let i = list.firstIndex(where: { $0.url == l }) {
            to = i + 1
        } else {
            to = list.count
        }
        list.insert(c, at: to)
        // The first empty slot after it takes up the shift.
        if let g = list[(to + 1)...].firstIndex(where: { $0.isPlaceholder && !excluded.contains($0.url) }) {
            halfBeatCounts[list[g].url] = nil
            list.remove(at: g)
        }
        if list.map(\.url) != before.map(\.url) { clips = list }
        excluded.remove(url)
        selectedClip = url
    }

    /// Tests: these clips, as if dropped and loaded (no undo step).
    func setClipsForTesting(_ list: [ClipInfo], excluded out: Set<URL> = []) {
        recording = false
        clips = list
        excluded = out
        recording = true
        clearUndo()
    }

    /// A cut's length as a drag on its end began, and the empty slot that takes up the change.
    public struct Resize: Sendable {
        public var halfBeats: Int
        /// The first empty slot after the cut, its place in `clips` and its length then.
        public var gap: URL?
        public var gapIndex = 0
        public var gapHalves = 0
        /// Clips left over at the end then (a drag never adds to them).
        public var spilled = 0
    }

    public func beginResize(_ url: URL) -> Resize? {
        let plan = self.plan
        guard let s = slot(for: url, in: plan), let i = clips.firstIndex(where: { $0.url == url }) else { return nil }
        var r = Resize(halfBeats: s.halfBeats, spilled: spilled(plan).count)
        if let g = clips[(i + 1)...].firstIndex(where: { $0.isPlaceholder && !excluded.contains($0.url) }),
           let gs = slot(for: clips[g].url, in: plan) {
            r.gap = clips[g].url
            r.gapIndex = g
            r.gapHalves = gs.halfBeats
        }
        return r
    }

    /// Makes `url`'s cut `halfBeats` long (a drag on its end). The first empty slot after it gives up what the cut
    /// gains (and takes what it gives back), so the cuts after the slot stay where they are; once the slot is
    /// eaten it's gone (back again if the drag comes back), and the cuts after it move along. The song's end is a
    /// wall: the cut grows only as far as no clip falls off that was in the reel when the drag began.
    public func resize(_ url: URL, to halfBeats: Int, from start: Resize) {
        func apply(_ n: Int) {
            if let g = start.gap {
                let left = start.gapHalves - (n - start.halfBeats)
                let at = clips.firstIndex { $0.url == g }
                if left >= 1 {
                    if at == nil { clips.insert(.placeholder(id: g), at: min(start.gapIndex, clips.count)) }
                    if halfBeatCounts[g] != left { halfBeatCounts[g] = left }
                } else if let at {
                    clips.remove(at: at)
                    halfBeatCounts[g] = nil
                }
            }
            if halfBeatCounts[url] != n { halfBeatCounts[url] = n }
        }
        var n = max(1, halfBeats)
        apply(n)
        while n > start.halfBeats, spilled(plan).count > start.spilled {
            n -= 1
            apply(n)
        }
    }

    /// Tests: a song with these beats, as if loaded (no undo step).
    func setSongForTesting(_ info: SongInfo, beats times: [Double]) {
        recording = false
        song = info
        beats.restore(BeatList(times, duration: info.duration.seconds))
        recording = true
        clearUndo()
    }

    /// Clips in the reel that don't fit the song (after the last cut, shown greyed on the timeline).
    public func spilled(_ plan: ReelPlan) -> [ClipInfo] {
        let reel = reelClips
        let last = plan.slots.last?.clipIndex ?? -1
        return reel.indices.filter { $0 > last && !reel[$0].isPlaceholder }.map { reel[$0] }
    }

    /// Takes a cut out of the reel and leaves an empty slot of the same length in its place
    /// (the clip goes back to the library). An empty slot is removed, closing the gap.
    public func removeFromReel(_ url: URL) {
        guard let i = clips.firstIndex(where: { $0.url == url }) else { return }
        if clips[i].isPlaceholder {
            clips.remove(at: i)
            halfBeatCounts[url] = nil
            selectedClip = nil
            return
        }
        guard let s = slot(for: url, in: plan) else { return }
        let gap = ClipInfo.placeholder()
        clips.insert(gap, at: i)
        halfBeatCounts[gap.url] = s.halfBeats
        excluded.insert(url)
        selectedClip = gap.url
    }

    /// Replaces the cut `target` with `url` in the same place and for the same number of beats; `target`
    /// goes back to the library (left out). If `url` was in the reel elsewhere, that spot becomes an empty slot.
    public func replace(_ target: URL, with url: URL) {
        guard url != target, let ti = clips.firstIndex(where: { $0.url == target }), !clips[ti].isPlaceholder,
              clips.contains(where: { $0.url == url && !$0.isPlaceholder }),
              let s = slot(for: target, in: plan) else { return }
        let replaced = clips[ti]
        let gap = ClipInfo.placeholder()
        halfBeatCounts[gap.url] = halfBeatCounts[target] ?? s.halfBeats
        halfBeatCounts[target] = nil
        clips[ti] = gap
        clips.append(replaced)
        excluded.insert(target)
        fill(gap.url, with: url)
    }

    /// Puts `url` into the empty slot `gap` (keeping the slot's length). Dragged from the timeline, the
    /// spot it left becomes an empty slot in turn; from the library, it just moves there.
    public func fill(_ gap: URL, with url: URL) {
        guard url != gap, let gi = clips.firstIndex(where: { $0.url == gap }), clips[gi].isPlaceholder,
              let ci = clips.firstIndex(where: { $0.url == url }), !clips[ci].isPlaceholder else { return }
        let length = halfBeatCounts[gap]
        let clip = clips[ci]
        if !excluded.contains(url), let s = slot(for: url, in: plan) {
            let hole = ClipInfo.placeholder()
            halfBeatCounts[hole.url] = s.halfBeats
            clips[ci] = hole
        } else {
            clips.remove(at: ci)
        }
        if let at = clips.firstIndex(where: { $0.url == gap }) { clips[at] = clip }
        excluded.remove(url)
        halfBeatCounts[gap] = nil
        if let length { halfBeatCounts[url] = length }
        selectedClip = url
    }

    public func setLeftOut(_ url: URL, _ out: Bool) {
        if out { excluded.insert(url) } else { excluded.remove(url) }
    }
    public func slot(for url: URL, in plan: ReelPlan) -> Slot? {
        guard let i = reelClips.firstIndex(where: { $0.url == url }) else { return nil }
        return plan.slots.first { $0.clipIndex == i }
    }

    public func reframe(for clip: ClipInfo) -> Reframe {
        (reframes[clip.url] ?? .centred).clamped(w: Double(clip.width), h: Double(clip.height), in: shape)
    }

    /// A clip's framing in either shape: the current one's, the other's as kept, or (never framed in that
    /// shape) the current framing carried over, the middle of it kept.
    public func framing(of clip: ClipInfo, in s: ReelShape) -> Reframe {
        if s == shape { return reframe(for: clip) }
        if let r = shelvedReframes[clip.url] { return r.clamped(w: Double(clip.width), h: Double(clip.height), in: s) }
        return reframe(for: clip).carried(w: Double(clip.width), h: Double(clip.height), from: shape, to: s)
    }

    /// Sets a clip's framing in the current shape (clamped; centred is stored as none).
    public func setFraming(_ r: Reframe, for clip: ClipInfo) {
        let t = r.clamped(w: Double(clip.width), h: Double(clip.height), in: shape)
        reframes[clip.url] = t == .centred ? nil : t
    }

    /// Switches the reel to `new`: the current framing is kept for switching back. `crop`: every clip's framing in
    /// `new` is made again from the current one (landscape to vertical: a crop down the middle of the landscape
    /// framing, zoom and tilt kept); otherwise the framing `new` had is used, and clips never framed in it are cropped.
    public func switchShape(to new: ReelShape, crop: Bool) {
        guard new != shape else { return }
        var next: [URL: Reframe] = [:]
        for c in clips where !c.isPlaceholder {
            let r = crop || shelvedReframes[c.url] == nil ? reframe(for: c).carried(w: Double(c.width), h: Double(c.height), from: shape, to: new)
                                                          : shelvedReframes[c.url]!
            if r != .centred { next[c.url] = r }
        }
        shelvedReframes = reframes
        reframes = next
        shape = new
    }

    /// Whether the other shape has framing of its own (so switching can keep it instead of cropping again).
    public var otherShapeFramed: Bool { !shelvedReframes.isEmpty }

    public var projectName: String {
        guard let first = clipURLs.first else { return "Reel" }
        let folder = first.deletingLastPathComponent()
        // "…/Main Street 1/Clips" → "Main Street 1"
        return folder.lastPathComponent.lowercased() == "clips" ? folder.deletingLastPathComponent().lastPathComponent : folder.lastPathComponent
    }

    /// Default place for the FCPXML: the shoot folder (the one holding the clips folder, if it's called Clips).
    public var exportFolder: URL {
        guard let first = clipURLs.first else { return FileManager.default.homeDirectoryForCurrentUser }
        let folder = first.deletingLastPathComponent()
        return folder.lastPathComponent.lowercased() == "clips" ? folder.deletingLastPathComponent() : folder
    }

    // MARK: Export

    /// The reel as a timeline (cuts, framing, logo, song), for the FCPXML or the video render. `forFinalCut`
    /// hands files with "%" in their names over as clean-named links (Final Cut freezes on them).
    func timeline(name: String, forFinalCut: Bool, shape s: ReelShape? = nil) throws -> FCPTimeline? {
        let s = s ?? shape
        guard var song else { return nil }
        let plan = self.plan
        guard !plan.slots.isEmpty else { return nil }
        let reel = reelClips
        var exportClips = reel
        var logoOpt = logo
        if forFinalCut { _ = try ReelExporter.prepareMedia(clips: &exportClips, song: &song, logo: &logoOpt) }
        var transforms: [Int: FCPTransform] = [:]
        for (i, c) in reel.enumerated() { transforms[i] = framing(of: c, in: s).fcpTransform(w: Double(c.width), h: Double(c.height), in: s) }
        return ReelTimelineBuilder.timeline(plan: plan, clips: exportClips, song: song, logo: logoOpt,
                                            settings: settings, projectName: name, transforms: transforms, format: s.format)
    }

    /// Progress of a video render (0...1), nil when none is running.
    public var renderProgress: Double?

    /// The files to write for `url`: just it in the reel's shape, or with `both` one per shape side by side in its
    /// folder ("Name vertical.mp4", "Name landscape.mp4").
    public func targets(_ url: URL, both: Bool) -> [(URL, ReelShape)] {
        guard both else { return [(url, shape)] }
        let ext = url.pathExtension, folder = url.deletingLastPathComponent()
        var base = url.deletingPathExtension().lastPathComponent
        for s in ReelShape.allCases where base.lowercased().hasSuffix(" " + s.rawValue) { base = String(base.dropLast(s.rawValue.count + 1)) }
        return [ReelShape.vertical, .landscape].map { s in
            (folder.appendingPathComponent("\(base) \(s.rawValue)").appendingPathExtension(ext), s)
        }
    }

    /// The name offered for an export: the project's, with "landscape" when the reel is landscape.
    public var exportName: String { shape == .landscape ? projectName + " landscape" : projectName }

    /// Renders the reel to a video file (no stabilization or grading) and shows it in the Finder; with `both`,
    /// the vertical and the landscape reel side by side.
    public func renderVideo(to url: URL, both: Bool = false) async {
        guard renderProgress == nil else { return }
        let jobs = targets(url, both: both)
        do {
            var timelines: [(URL, FCPTimeline)] = []
            for (u, s) in jobs {
                guard let t = try timeline(name: u.deletingPathExtension().lastPathComponent, forFinalCut: false, shape: s) else {
                    exportMessage = "No cuts to export."
                    return
                }
                timelines.append((u, t))
            }
            renderProgress = 0
            exportMessage = nil
            let start = Date()
            for (n, (u, t)) in timelines.enumerated() {
                let share = 1.0 / Double(timelines.count)
                try await ReelRenderer.render(t, to: u) { p in
                    Task { @MainActor in if self.renderProgress != nil { self.renderProgress = (Double(n) + p) * share } }
                }
            }
            renderProgress = nil
            markSongUsed()
            exportMessage = String(format: "Wrote %@ in %.0f s.", timelines.map { $0.0.lastPathComponent }.joined(separator: " and "),
                                   Date().timeIntervalSince(start))
            NSWorkspace.shared.activateFileViewerSelecting(timelines.map(\.0))
        } catch {
            renderProgress = nil
            exportMessage = "Export failed: \(error)"
        }
    }

    /// Writes the reel for `editor` (the chosen one by default) to `url` and opens it there: FCPXML for
    /// Final Cut Pro, Final Cut Pro 7 XML for Premiere Pro and DaVinci Resolve. With `both`, the vertical and the
    /// landscape reel side by side (two projects).
    public func export(to url: URL, editor: Editor? = nil, open: Bool = true, both: Bool = false) {
        let editor = editor ?? self.editor
        var wrote: [String] = [], opened = ""
        do {
            for (u, s) in targets(url, both: both) {
                guard var timeline = try timeline(name: u.deletingPathExtension().lastPathComponent,
                                                  forFinalCut: editor == .finalCut, shape: s) else {
                    exportMessage = "No cuts to export."
                    return
                }
                if editor == .finalCut {
                    if let p = defaults.string(forKey: "libraryPath"), FileManager.default.fileExists(atPath: p) {
                        timeline.libraryLocation = URL(fileURLWithPath: p)
                    } else {
                        timeline.libraryLocation = ReelExporter.mostRecentLibrary()
                    }
                }
                try ReelExporter.write(timeline, to: u, for: editor)
                wrote.append(u.lastPathComponent)
                guard open else { continue }
                opened = try ReelExporter.open(u, in: editor)
                if editor == .finalCut, editor.installedApp != nil, let l = timeline.libraryLocation {
                    opened += " into the library \(l.deletingPathExtension().lastPathComponent)"
                }
            }
            markSongUsed()
            exportMessage = "Wrote \(wrote.joined(separator: " and "))" + (opened.isEmpty ? "." : " and \(opened).")
        } catch {
            exportMessage = "Export failed: \(error)"
        }
    }

    // MARK: Saving and opening

    public static var defaultProjectsFolder: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("ReelPrep/Projects", isDirectory: true)
    }

    /// The edit as saved: the files and every choice on them.
    public var document: ReelDocument {
        var d = ReelDocument()
        d.clips = clips.map { ReelDocument.key($0.url) }
        d.excluded = excluded.map(ReelDocument.key).sorted()
        d.song = songURL?.path
        d.logo = logoURL?.path
        d.inPoints = Dictionary(uniqueKeysWithValues: inPoints.map { (ReelDocument.key($0.key), $0.value) })
        d.reframes = Dictionary(uniqueKeysWithValues: reframes.map { (ReelDocument.key($0.key), $0.value) })
        d.shape = shape
        d.otherReframes = shelvedReframes.isEmpty ? nil
            : Dictionary(uniqueKeysWithValues: shelvedReframes.map { (ReelDocument.key($0.key), $0.value) })
        d.halfBeatCounts = Dictionary(uniqueKeysWithValues: halfBeatCounts.map { (ReelDocument.key($0.key), $0.value) })
        d.reversed = reversed.map(ReelDocument.key).sorted()
        d.settings = settings
        d.beats = beats.songURL != nil ? beats.beats.times : nil
        d.selected = selectedClip.map(ReelDocument.key)
        d.customer = customerID?.uuidString
        return d
    }

    /// The saved edit's file for a shoot folder: "<folder name> <hash of its path>.json".
    func documentURL(for folder: URL) -> URL? {
        guard let projectsFolder else { return nil }
        let digest = SHA256.hash(data: Data(folder.standardizedFileURL.path.utf8)).map { String(format: "%02x", $0) }.joined()
        let name = folder.lastPathComponent.replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: ":", with: "-")
        return projectsFolder.appendingPathComponent("\(name) \(digest.prefix(10)).json")
    }

    func savedDocument(for folder: URL) -> ReelDocument? {
        guard let url = documentURL(for: folder), let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(ReelDocument.self, from: data)
    }

    /// Saves the edit (after every change, once a change settles); the last one saved opens at the next launch.
    func autosave() {
        guard !opening, !loading, recording, song != nil, clips.contains(where: { !$0.isPlaceholder }),
              let url = documentURL(for: exportFolder) else { return }
        var d = document
        d.saved = nil
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        guard let data = try? encoder.encode(d), data != lastSaved else { return }
        d.saved = Date()
        do {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try encoder.encode(d).write(to: url, options: .atomic)
            lastSaved = data
            defaults.set(url.path, forKey: "lastProject")
        } catch {
            notices.append("Couldn't save the edit: \(error.localizedDescription)")
        }
    }

    /// At launch: the reel worked on last, as it was left.
    public func reopenLast() async {
        guard clips.isEmpty, songURL == nil, let p = defaults.string(forKey: "lastProject"),
              let data = FileManager.default.contents(atPath: p),
              let doc = try? JSONDecoder().decode(ReelDocument.self, from: data) else {
            if clips.isEmpty, songURL == nil, customer != nil { applyCustomer(nextSong: true) }
            return
        }
        await open(doc)
    }

    /// Opens a saved edit: loads its files, then puts back the order, empty slots and every choice.
    public func open(_ doc: ReelDocument) async {
        opening = true
        defer { opening = false }
        clear()
        freshStart = false
        let fm = FileManager.default
        let files = doc.clips.map(ReelDocument.url).filter(\.isFileURL)
        let missing = files.filter { !fm.fileExists(atPath: $0.path) }
        clipURLs = files.filter { !missing.contains($0) }
        if let s = doc.song, fm.fileExists(atPath: s) { songURL = URL(fileURLWithPath: s) }
        if let l = doc.logo, fm.fileExists(atPath: l) { logoURL = URL(fileURLWithPath: l) }
        await loadAll()

        recording = false
        var loaded = Dictionary(clips.map { ($0.url, $0) }, uniquingKeysWith: { a, _ in a })
        var ordered: [ClipInfo] = []
        for key in doc.clips {
            let u = ReelDocument.url(key)
            if u.scheme == ClipInfo.placeholderScheme { ordered.append(.placeholder(id: u)) }
            else if let c = loaded.removeValue(forKey: u) { ordered.append(c) }
        }
        ordered += clips.filter { loaded[$0.url] != nil }
        clips = ordered
        func urls<V>(_ m: [String: V]) -> [URL: V] {
            Dictionary(m.map { (ReelDocument.url($0.key), $0.value) }, uniquingKeysWith: { a, _ in a })
        }
        excluded = Set(doc.excluded.map(ReelDocument.url))
        inPoints = urls(doc.inPoints)
        reframes = urls(doc.reframes)
        shape = doc.shape ?? .vertical
        shelvedReframes = urls(doc.otherReframes ?? [:])
        halfBeatCounts = urls(doc.halfBeatCounts)
        settings = doc.settings
        if let b = doc.beats, beats.songURL != nil { beats.restore(BeatList(b, duration: beats.beats.duration)) }
        reversed = Set(doc.reversed.map(ReelDocument.url))
        if let c = doc.customer.flatMap(UUID.init(uuidString:)), customers.contains(where: { $0.id == c }) { customerID = c }
        selectedClip = doc.selected.map(ReelDocument.url).flatMap { u in clips.contains { $0.url == u } ? u : nil } ?? selectedClip
        recording = true
        clearUndo()
        lastSaved = nil
        if !missing.isEmpty {
            notices.append("Not found, left out: \(missing.map(\.lastPathComponent).joined(separator: ", ")).")
        }
        if doc.song != nil && song == nil { notices.append("The song wasn't found: drop it again.") }
    }

    /// Asks for an FCPXML ReelPrep wrote and rebuilds the reel from it.
    public func chooseFCPXML() {
        let panel = NSOpenPanel()
        panel.title = "Open a ReelPrep project"
        panel.message = "Pick an FCPXML ReelPrep wrote: the reel is laid out again from it."
        panel.allowedContentTypes = [UTType(filenameExtension: "fcpxml"), UTType(filenameExtension: "fcpxmld")].compactMap { $0 }
        panel.directoryURL = clipURLs.isEmpty ? nil : exportFolder
        guard panel.runModal() == .OK, let url = panel.url else { return }
        Task { await openFCPXML(url) }
    }

    /// Rebuilds the reel from an FCPXML ReelPrep wrote: the cuts in order with their lengths, in-points, framing
    /// and direction, empty slots, the song's start and the logo. The other clips in the same folder come into
    /// the library, left out. Beats are the song's (as corrected in the beat editor).
    public func openFCPXML(_ url: URL) async {
        let reel: FCPImportedReel
        do { reel = try FCPXMLReader.read(url) } catch {
            notices = ["Couldn't open \(url.lastPathComponent): \(error)."]
            return
        }
        opening = true
        defer { opening = false }
        clear()
        freshStart = false
        let fm = FileManager.default
        let used = reel.cuts.compactMap(\.url)
        let present = used.filter { fm.fileExists(atPath: $0.path) }
        let missing = used.filter { !fm.fileExists(atPath: $0.path) }
        var others: [URL] = []
        for folder in Set(present.map { $0.deletingLastPathComponent() }) {
            let items = (try? fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles])) ?? []
            others += items.filter { MediaTypes.kind(of: $0) == .video && !present.contains($0) }
        }
        var seen = Set<URL>()
        clipURLs = (present + others).filter { seen.insert($0).inserted }
        if let s = reel.song, fm.fileExists(atPath: s.path) { songURL = s }
        if let l = reel.logo, fm.fileExists(atPath: l.path) { logoURL = l }
        await loadAll()
        guard let song else {
            notices.append("The song in \(url.lastPathComponent) wasn't found: drop it to carry on.")
            return
        }

        recording = false
        let loaded = Dictionary(clips.map { ($0.url, $0) }, uniquingKeysWith: { a, _ in a })
        var cutClips: [ClipInfo] = []
        var placed = Set<URL>()
        for cut in reel.cuts {
            // A missing (or repeated) clip keeps its place as an empty slot.
            if let u = cut.url, let c = loaded[u], placed.insert(u).inserted { cutClips.append(c) } else { cutClips.append(.placeholder()) }
        }
        let fileShape = ReelShape(width: reel.width ?? 1080, height: reel.height ?? 1920)
        let e = ReelImport.edit(from: reel, clips: cutClips, beats: beats.beats.times, songDuration: song.duration.seconds,
                                settings: settings, logo: logo, frameWidth: fileShape.width, frameHeight: fileShape.height)
        let rest = clips.filter { !placed.contains($0.url) }
        clips = cutClips + rest
        excluded = Set(rest.map(\.url))
        func byURL<V>(_ m: [Int: V]) -> [URL: V] { Dictionary(uniqueKeysWithValues: m.map { (cutClips[$0.key].url, $0.value) }) }
        halfBeatCounts = byURL(e.halfBeatCounts)
        inPoints = byURL(e.inPoints)
        reframes = byURL(e.reframes)
        shape = fileShape
        shelvedReframes = [:]
        settings = e.settings
        reversed = Set(e.reversed.map { cutClips[$0].url })
        selectedClip = cutClips.first { !$0.isPlaceholder }?.url
        recording = true
        clearUndo()
        opening = false
        lastSaved = nil
        autosave()

        let back = plan.slots.count
        var note = "Opened \(url.lastPathComponent): \(back) cut\(back == 1 ? "" : "s")"
        if back != reel.cuts.count { note += " (the file has \(reel.cuts.count): the beats may have changed since)" }
        notices.append(note + ".")
        if !missing.isEmpty {
            notices.append("Not found, empty slots instead: \(missing.map(\.lastPathComponent).joined(separator: ", ")).")
        }
    }
}

// MARK: Customers

extension ReelProject {
    /// Starts working for `id` (nil: no customer): their logo, settings and format, and (with `nextSong`, or when
    /// there is no song yet) the next song in their rotation.
    public func selectCustomer(_ id: UUID?) {
        customerID = id
        guard id != nil else { return }
        applyCustomer(nextSong: songURL == nil)
    }

    /// Puts the customer's template on the reel: logo, settings (keeping where the song starts), format and,
    /// with `nextSong`, the next song in the rotation.
    func applyCustomer(nextSong: Bool) {
        guard let c = customer else { return }
        if let l = c.logo, FileManager.default.fileExists(atPath: l) { logoURL = URL(fileURLWithPath: l) }
        var s = c.settings
        s.songStartBeat = settings.songStartBeat
        if settings != s { settings = s }
        if let shape = c.shape, shape != self.shape { switchShape(to: shape, crop: false) }
        if nextSong { playNextSong() } else { Task { await refresh() } }
    }

    /// The next song in the customer's rotation (never used first, then the one used longest ago), starting
    /// where the last reel with it started.
    public func playNextSong() {
        guard let c = customer else { return }
        let next = c.nextSong(after: songURL?.path) { FileManager.default.fileExists(atPath: $0) }
        if let next { useSong(next) } else { Task { await refresh() } }
    }

    /// Uses a song from the customer's library, starting on the beat the last reel with it started on.
    public func useSong(_ entry: CustomerSong) {
        let url = URL(fileURLWithPath: entry.path)
        guard FileManager.default.fileExists(atPath: entry.path) else {
            notices = ["\(entry.name) wasn't found (moved or deleted?)."]
            return
        }
        beats.stop()
        if songURL != url {
            if songURL != nil { notices = ["Song: \(url.lastPathComponent)."] }
            songURL = url
        }
        if settings.songStartBeat != entry.startBeat { settings.songStartBeat = entry.startBeat }
        Task { await refresh() }
    }

    /// Adds songs to the customer's library (dropped on the window, or chosen in the library sheet).
    public func addToCustomerLibrary(_ urls: [URL]) {
        guard var c = customer else { return }
        var added = false
        for u in urls where MediaTypes.kind(of: u) == .audio { added = c.addSong(u.path) || added }
        if added { saveCustomer(c) }
    }

    public func removeFromCustomerLibrary(_ path: String) {
        guard var c = customer else { return }
        c.removeSong(path)
        saveCustomer(c)
    }

    /// After an export: the song counts as used for the customer (to the back of the rotation), with its start.
    func markSongUsed() {
        guard var c = customer, let s = songURL else { return }
        c.markUsed(s.path, startBeat: settings.songStartBeat)
        saveCustomer(c)
    }

    /// A new customer from this reel: its logo, settings, format and song.
    @discardableResult
    public func newCustomer(named name: String) -> Customer {
        var c = Customer(name: name.trimmingCharacters(in: .whitespacesAndNewlines), logo: logoURL?.path,
                         settings: settings, shape: shape)
        if let s = songURL { c.addSong(s.path) }
        saveCustomer(c)
        customerID = c.id
        return c
    }

    /// Saves this reel's logo, settings and format as the customer's template (their music library stays).
    public func updateCustomerFromReel() {
        guard var c = customer else { return }
        c.logo = logoURL?.path ?? c.logo
        c.settings = settings
        c.settings.songStartBeat = nil
        c.shape = shape
        if let s = songURL { c.addSong(s.path) }
        saveCustomer(c)
        notices = ["Saved this reel's logo and settings for \(c.name)."]
    }

    public func renameCustomer(_ name: String) {
        guard var c = customer else { return }
        let n = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !n.isEmpty else { return }
        c.name = n
        saveCustomer(c)
    }

    /// Deletes the customer (their file to the Trash); the reel stays as it is.
    public func deleteCustomer() {
        guard let c = customer else { return }
        customerStore?.delete(c.id)
        customers.removeAll { $0.id == c.id }
        customerID = nil
    }

    func saveCustomer(_ c: Customer) {
        if let i = customers.firstIndex(where: { $0.id == c.id }) { customers[i] = c } else { customers.append(c) }
        customers.sort { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        do { try customerStore?.save(c) } catch { notices.append("Couldn't save \(c.name): \(error.localizedDescription)") }
    }
}

