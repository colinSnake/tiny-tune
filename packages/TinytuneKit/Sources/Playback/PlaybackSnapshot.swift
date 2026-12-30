import Domain
import Foundation

struct PlaybackSnapshot: Codable, Equatable {
    private static let supportedVersion = 2

    let queue: PlaybackQueue
    fileprivate(set) var position: Double
    fileprivate var revision: UUID?
    let repeatMode: RepeatMode
    let ended: Bool
    let songsHandoff: SongsHandoff?

    struct SongsHandoff: Codable, Equatable {
        var excludedTrackIDs: Set<UUID> = []
    }

    private enum CodingKeys: String, CodingKey {
        case version, queue, ids, currentID, position, repeatMode, ended, songsHandoff, revision
    }

    init(queue: PlaybackQueue, position: Double, repeatMode: RepeatMode, ended: Bool = false,
         songsHandoff: SongsHandoff? = nil) {
        self.queue = queue
        self.position = position
        self.repeatMode = repeatMode
        self.ended = ended
        self.songsHandoff = songsHandoff
    }

    init(from decoder: any Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        let version = try values.decode(Int.self, forKey: .version)
        switch version {
        case 1:
            let ids = try values.decode([UUID].self, forKey: .ids)
            let current = try values.decodeIfPresent(UUID.self, forKey: .currentID)
            guard let legacy = PlaybackQueue(legacyIDs: ids, current: current) else {
                throw DecodingError.dataCorruptedError(forKey: .ids, in: values, debugDescription: "Invalid legacy queue")
            }
            queue = legacy
        case Self.supportedVersion:
            queue = try values.decode(PlaybackQueue.self, forKey: .queue)
            revision = try values.decodeIfPresent(UUID.self, forKey: .revision)
        default:
            throw DecodingError.dataCorruptedError(forKey: .version, in: values, debugDescription: "Unsupported checkpoint version")
        }
        position = try values.decode(Double.self, forKey: .position)
        repeatMode = try values.decode(RepeatMode.self, forKey: .repeatMode)
        ended = try values.decode(Bool.self, forKey: .ended)
        songsHandoff = try values.decodeIfPresent(SongsHandoff.self, forKey: .songsHandoff)
    }

    func encode(to encoder: any Encoder) throws {
        var values = encoder.container(keyedBy: CodingKeys.self)
        try values.encode(Self.supportedVersion, forKey: .version)
        try values.encode(queue, forKey: .queue)
        try values.encodeIfPresent(revision, forKey: .revision)
        try values.encode(position, forKey: .position)
        try values.encode(repeatMode, forKey: .repeatMode)
        try values.encode(ended, forKey: .ended)
        try values.encodeIfPresent(songsHandoff, forKey: .songsHandoff)
    }

    func hasSameContext(as other: Self) -> Bool {
        repeatMode == other.repeatMode && ended == other.ended && songsHandoff == other.songsHandoff && queue == other.queue
    }

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.position == rhs.position && lhs.hasSameContext(as: rhs)
    }

    var isValid: Bool {
        position.isFinite && position >= 0 && (queue.current != nil || (position == 0 && !ended))
    }
}

/// A container-local checkpoint. The library remains the only source of paths and authorizations.
struct PlaybackSnapshotStore {
    private enum StoreError: Error { case invalidSnapshot }

    // A fresh revision per full write makes stale progress harmless, even on the same song.
    private struct Progress: Codable {
        let revision: UUID
        let position: Double
    }

    let url: URL
    var progressURL: URL { url.deletingPathExtension().appendingPathExtension("progress.json") }

    static var local: Self {
        .init(url: URL.applicationSupportDirectory
            .appendingPathComponent("Tinytune", isDirectory: true)
            .appendingPathComponent("PlaybackSnapshot.json", isDirectory: false))
    }

    func load() throws -> PlaybackSnapshot? {
        let data: Data
        do { data = try Data(contentsOf: url) }
        catch let error as CocoaError where error.code == .fileReadNoSuchFile { return nil }
        var snapshot = try JSONDecoder().decode(PlaybackSnapshot.self, from: data)
        guard snapshot.isValid else { return nil }
        if let revision = snapshot.revision, snapshot.queue.current != nil, !snapshot.ended,
           let data = try? Data(contentsOf: progressURL),
           let progress = try? JSONDecoder().decode(Progress.self, from: data),
           progress.revision == revision, progress.position.isFinite, progress.position >= 0 {
            snapshot.position = progress.position
        }
        return snapshot
    }

    @discardableResult
    func save(_ snapshot: PlaybackSnapshot, replacing previous: PlaybackSnapshot? = nil) throws -> PlaybackSnapshot {
        guard snapshot.isValid else { throw StoreError.invalidSnapshot }
        var saved = snapshot
        if let previous, let revision = previous.revision, snapshot.queue.current != nil,
           !snapshot.ended, snapshot.hasSameContext(as: previous) {
            let progress = Progress(revision: revision, position: snapshot.position)
            do {
                try JSONEncoder().encode(progress).write(to: progressURL, options: .atomic)
                saved.revision = revision
                return saved
            } catch {
                // Fall back to a complete checkpoint if the progress file cannot be written.
            }
        }
        saved.revision = UUID()
        let data = try JSONEncoder().encode(saved)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: url, options: .atomic)
        return saved
    }
}
