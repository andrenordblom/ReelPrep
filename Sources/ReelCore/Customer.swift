import Foundation

/// A song in a customer's music library: when it was added, how often and when it was last used in a reel, and
/// the beat the reel started on then (so the chosen part of the song comes back with it).
public struct CustomerSong: Codable, Equatable, Sendable, Identifiable {
    public var path: String
    public var added: Date
    public var lastUsed: Date?
    public var timesUsed = 0
    /// The beat the last reel with this song started on (nil: the song's first frame).
    public var startBeat: Int?
    public var id: String { path }
    public var name: String { URL(fileURLWithPath: path).deletingPathExtension().lastPathComponent }

    public init(path: String, added: Date = Date()) {
        self.path = path
        self.added = added
    }
}

/// A customer's template: the logo, the reel settings and format, and the music library to rotate through, so a
/// reel for them starts with one click.
public struct Customer: Codable, Equatable, Sendable, Identifiable {
    public var id: UUID
    public var name: String
    /// The logo PNG's path.
    public var logo: String?
    /// The reel settings (cut lengths, longest reel, logos…). Where a song starts is kept per song instead.
    public var settings: PlanSettings
    public var shape: ReelShape?
    /// The music library, in the order the songs were added.
    public var songs: [CustomerSong] = []

    public init(id: UUID = UUID(), name: String, logo: String? = nil, settings: PlanSettings = PlanSettings(), shape: ReelShape? = nil) {
        self.id = id
        self.name = name
        self.logo = logo
        self.settings = settings
        self.settings.songStartBeat = nil
        self.shape = shape
    }

    /// The next song in the rotation: songs never used first (in the order added), then the one used longest ago.
    /// Skips `current` (unless it is the only one) and songs whose file `exists` says is gone.
    public func nextSong(after current: String? = nil, exists: (String) -> Bool = { _ in true }) -> CustomerSong? {
        let present = songs.filter { exists($0.path) }
        let order = present.enumerated().sorted { a, b in
            switch (a.element.lastUsed, b.element.lastUsed) {
            case (nil, nil): return a.offset < b.offset
            case (nil, _): return true
            case (_, nil): return false
            case let (x?, y?): return x != y ? x < y : a.offset < b.offset
            }
        }.map(\.element)
        return order.first { $0.path != current } ?? order.first
    }

    /// Adds a song to the library (once).
    @discardableResult
    public mutating func addSong(_ path: String, now: Date = Date()) -> Bool {
        guard !songs.contains(where: { $0.path == path }) else { return false }
        songs.append(CustomerSong(path: path, added: now))
        return true
    }

    public mutating func removeSong(_ path: String) { songs.removeAll { $0.path == path } }

    /// A reel with `path` was exported: counts it, moves it to the back of the rotation and remembers its start.
    public mutating func markUsed(_ path: String, startBeat: Int?, now: Date = Date()) {
        addSong(path, now: now)
        guard let i = songs.firstIndex(where: { $0.path == path }) else { return }
        songs[i].lastUsed = now
        songs[i].timesUsed += 1
        songs[i].startBeat = startBeat
    }
}

/// The customers, one JSON file each ("<id>.json") in ~/Library/Application Support/ReelPrep/Customers.
public struct CustomerStore: Sendable {
    public var folder: URL

    public init(folder: URL = CustomerStore.defaultFolder) { self.folder = folder }

    public static var defaultFolder: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("ReelPrep/Customers", isDirectory: true)
    }

    func url(_ id: UUID) -> URL { folder.appendingPathComponent("\(id.uuidString).json") }

    /// Every customer, by name.
    public func all() -> [Customer] {
        let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return files.filter { $0.pathExtension == "json" }
            .compactMap { try? decoder.decode(Customer.self, from: Data(contentsOf: $0)) }
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    public func save(_ c: Customer) throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        try encoder.encode(c).write(to: url(c.id), options: .atomic)
    }

    /// Moves the customer's file to the Trash (`discard` deletes instead in tests).
    public func delete(_ id: UUID, discard: (URL) -> Void = { try? FileManager.default.trashItem(at: $0, resultingItemURL: nil) }) {
        let u = url(id)
        if FileManager.default.fileExists(atPath: u.path) { discard(u) }
    }
}
