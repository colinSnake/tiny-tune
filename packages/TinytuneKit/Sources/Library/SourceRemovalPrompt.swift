import Foundation

/// A confirmation is valid only for the source and contents the user reviewed.
public struct SourceRemovalPrompt: Sendable {
    public private(set) var sourceID: UUID?
    public private(set) var songCount = 0
    private var revision: UUID?

    public init() {}

    public mutating func request(_ id: UUID, in catalog: LibrarySnapshot) {
        guard let contents = catalog.bySource[id] else { cancel(); return }
        sourceID = id
        revision = contents.revision
        songCount = contents.tracks.count + contents.missingTracks.count + contents.unplayableTracks.count
    }

    public mutating func cancel() { self = .init() }

    public mutating func confirm(_ id: UUID, in catalog: LibrarySnapshot) -> MusicSource? {
        guard sourceID == id else { return nil }
        defer { cancel() }
        guard catalog.bySource[id]?.revision == revision else { return nil }
        return catalog.sources.first { $0.id == id }
    }
}
