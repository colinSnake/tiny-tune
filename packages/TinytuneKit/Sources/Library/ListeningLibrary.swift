import Domain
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

    // Optional fields keep pre-statistics version 1 files readable.
    public struct Plays: Codable, Equatable, Sendable {
        public fileprivate(set) var count: Int
        public fileprivate(set) var last: Date
    }
    public private(set) var statistics: [UUID: Plays]?
    private var recentWindow: [UUID]?
    private var lyricOffsets: [UUID: Int]?
    public init() { version = 1 }

    public func shuffleHistory(limit: Int) -> [UUID] {
        Array((recentWindow ?? recent).prefix(min(200, max(0, limit))))
    }

    public func lyricOffset(for song: UUID) -> Int { lyricOffsets?[song] ?? 0 }

    public mutating func setLyricOffset(_ value: Int, for song: UUID) {
        if value == 0 { lyricOffsets?.removeValue(forKey: song); return }
        if lyricOffsets == nil { lyricOffsets = [:] }
        lyricOffsets?[song] = min(10_000, max(-10_000, value))
    }

    public enum SmartList: String, CaseIterable, Sendable {
        case added, frequent, forgotten, unplayed
    }

    public func songs(in list: SmartList, index: LibraryIndex, now: Date = .now) -> [UUID] {
        let plays = statistics ?? [:]
        switch list {
        case .added: return index.newestFirst.prefix(100).map(\.id)
        case .unplayed:
            let known = Set(recentWindow ?? recent)
            return index.catalogTracks.map(\.id).filter { plays[$0] == nil && !known.contains($0) }
        case .frequent, .forgotten:
            let cutoff = now.addingTimeInterval(-30 * 86400)
            return index.catalogTracks.compactMap { song -> (UUID, Plays)? in
                guard let value = plays[song.id], list == .frequent || value.last < cutoff else { return nil }
                return (song.id, value)
            }.sorted { lhs, rhs in
                if list == .forgotten { return lhs.1.last < rhs.1.last }
                return lhs.1.count == rhs.1.count ? lhs.1.last > rhs.1.last : lhs.1.count > rhs.1.count
            }.map { $0.0 }
        }
    }

    public func playlist(_ id: UUID) -> Playlist? {
        playlists.first { $0.id == id }
    }

    mutating func mergeFavorites(_ ids: [UUID]) {
        var known = Set(favorites)
        favorites.insert(contentsOf: ids.filter { known.insert($0).inserted }, at: 0)
    }

    public mutating func toggleFavorite(_ id: UUID) {
        if let index = favorites.firstIndex(of: id) { favorites.remove(at: index) }
        else { favorites.insert(id, at: 0) }
    }

    public mutating func recordPlayback(_ id: UUID, at date: Date = .now) {
        if statistics == nil { statistics = [:] }
        let count = statistics?[id]?.count ?? 0
        statistics?[id] = Plays(count: count == Int.max ? count : count + 1, last: date)
        guard recent.first != id else { return }
        var window = recentWindow ?? recent
        window.removeAll { $0 == id }
        window.insert(id, at: 0)
        recentWindow = Array(window.prefix(200))
        recent.removeAll { $0 == id }
        recent.insert(id, at: 0)
        if recent.count > Self.recentLimit { recent.removeLast() }
    }

    public mutating func clearRecent() {
        recent.removeAll()
        recentWindow = nil
        statistics = nil
    }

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
        statistics = statistics?.filter { existing.contains($0.key) }
        lyricOffsets = lyricOffsets?.filter { existing.contains($0.key) }
        recentWindow?.removeAll { !existing.contains($0) }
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
        guard state.version == 1, (state.recentWindow?.count ?? 0) <= 200,
              state.statistics?.values.allSatisfy({ $0.count > 0 }) != false,
              state.lyricOffsets?.values.allSatisfy({ (-10_000...10_000).contains($0) }) != false, state.recent.count <= recentLimit,
              Set(state.playlists.map(\.id)).count == state.playlists.count,
              ([state.favorites, state.recent, state.recentWindow ?? []] + state.playlists.map(\.songIDs)).allSatisfy({ Set($0).count == $0.count })
        else { throw CocoaError(.fileReadCorruptFile) }
        return state
    }

    public func save(to url: URL = localURL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONEncoder().encode(self).write(to: url, options: .atomic)
    }
}
