import Foundation

/// Personal lists contain stable library IDs only. File names, audio and bookmarks stay in the catalog.
public struct ListeningLibrary: Codable, Equatable, Sendable {
    public struct Playlist: Codable, Equatable, Identifiable, Sendable {
        public let id: UUID
        public fileprivate(set) var name: String
        public fileprivate(set) var songIDs: [UUID]
    }

    public static let recentLimit = 100
    private let version: Int
    public private(set) var favorites: [UUID] = []
    public private(set) var recent: [UUID] = []
    public private(set) var playlists: [Playlist] = []

    private var lyricOffsets: [UUID: Int]?
    public init() { version = 1 }

    public func lyricOffset(for song: UUID) -> Int { lyricOffsets?[song] ?? 0 }

    public mutating func setLyricOffset(_ value: Int, for song: UUID) {
        if value == 0 { lyricOffsets?.removeValue(forKey: song); return }
        if lyricOffsets == nil { lyricOffsets = [:] }
        lyricOffsets?[song] = min(10_000, max(-10_000, value))
    }

    public func playlist(_ id: UUID) -> Playlist? {
        playlists.first { $0.id == id }
    }

    public mutating func toggleFavorite(_ id: UUID) {
        if let index = favorites.firstIndex(of: id) { favorites.remove(at: index) }
        else { favorites.insert(id, at: 0) }
    }

    public mutating func recordPlayback(_ id: UUID) {
        guard recent.first != id else { return }
        recent.removeAll { $0 == id }
        recent.insert(id, at: 0)
        if recent.count > Self.recentLimit { recent.removeLast() }
    }

    public mutating func clearRecent() { recent.removeAll() }

    public func acceptsName(_ name: String, excluding id: UUID? = nil) -> Bool {
        let key = name.trimmingCharacters(in: .whitespacesAndNewlines)
        return !key.isEmpty && !playlists.contains {
            $0.id != id && $0.name.localizedCaseInsensitiveCompare(key) == .orderedSame
        }
    }

    @discardableResult
    public mutating func create(_ name: String, firstSong: UUID? = nil) -> UUID? {
        guard acceptsName(name) else { return nil }
        let id = UUID()
        playlists.append(.init(id: id, name: name.trimmingCharacters(in: .whitespacesAndNewlines),
                               songIDs: firstSong.map { [$0] } ?? []))
        return id
    }

    public mutating func rename(_ id: UUID, to name: String) {
        guard let index = playlists.firstIndex(where: { $0.id == id }), acceptsName(name, excluding: id) else { return }
        playlists[index].name = name.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    public mutating func delete(_ id: UUID) { playlists.removeAll { $0.id == id } }

    public mutating func add(_ ids: [UUID], to playlist: UUID) {
        guard let index = playlists.firstIndex(where: { $0.id == playlist }) else { return }
        var seen = Set(playlists[index].songIDs)
        playlists[index].songIDs += ids.filter { seen.insert($0).inserted }
    }

    public mutating func remove(_ song: UUID, from playlist: UUID) {
        guard let index = playlists.firstIndex(where: { $0.id == playlist }) else { return }
        playlists[index].songIDs.removeAll { $0 == song }
    }

    public mutating func move(_ song: UUID, in playlist: UUID, by offset: Int,
                              isVisible: (UUID) -> Bool = { _ in true }) {
        guard offset == 1 || offset == -1, isVisible(song),
              let index = playlists.firstIndex(where: { $0.id == playlist }),
              let row = playlists[index].songIDs.firstIndex(of: song) else { return }
        var target = row + offset
        while playlists[index].songIDs.indices.contains(target) {
            if isVisible(playlists[index].songIDs[target]) {
                playlists[index].songIDs.swapAt(row, target)
                return
            }
            target += offset
        }
    }

    /// A temporary offline, missing or damaged file still owns its ID.
    public mutating func reconcile(with library: LibrarySnapshot) {
        var existing = Set(library.tracks.map(\.id))
        existing.formUnion(library.missingTracks.map(\.id))
        existing.formUnion(library.unplayableTracks.map(\.id))
        lyricOffsets = lyricOffsets?.filter { existing.contains($0.key) }
        favorites.removeAll { !existing.contains($0) }
        recent.removeAll { !existing.contains($0) }
        for index in playlists.indices { playlists[index].songIDs.removeAll { !existing.contains($0) } }
    }

    public static var localURL: URL {
        URL.applicationSupportDirectory.appending(path: "Tinytune/ListeningLibrary.json")
    }

    public static func load(from url: URL = localURL) throws -> Self {
        let data: Data
        do { data = try Data(contentsOf: url) }
        catch let error as CocoaError where error.code == .fileReadNoSuchFile { return .init() }
        let state = try JSONDecoder().decode(Self.self, from: data)
        guard state.version == 1, state.lyricOffsets?.values.allSatisfy({ (-10_000...10_000).contains($0) }) != false, state.recent.count <= recentLimit,
              Set(state.playlists.map(\.id)).count == state.playlists.count,
              ([state.favorites, state.recent] + state.playlists.map(\.songIDs)).allSatisfy({ Set($0).count == $0.count })
        else { throw CocoaError(.fileReadCorruptFile) }
        return state
    }

    public func save(to url: URL = localURL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONEncoder().encode(self).write(to: url, options: .atomic)
    }
}
