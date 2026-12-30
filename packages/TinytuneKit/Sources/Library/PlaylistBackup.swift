import Domain
import Foundation

/// Portable references only. Never export paths, security bookmarks or listening history.
public struct PlaylistBackup: Codable, Sendable {
    private struct Song: Codable, Sendable {
        let id: UUID
        let title: String
        let artist: String
        let album: String
        let duration: Double

        init(_ track: Track) {
            id = track.id
            let metadata = track.automaticMetadata
            title = metadata.title
            artist = metadata.artist ?? ""
            album = metadata.album ?? ""
            duration = track.duration
        }

        var key: [String] { [title, artist].map(MusicOrdering.key) }
    }

    private struct List: Codable, Sendable {
        let name: String
        let ids: [UUID]
    }

    private let version: Int
    private let songs: [Song]
    private let favorites: [UUID]
    private let playlists: [List]
    private static let limit = 16 * 1024 * 1024

    public init(library: ListeningLibrary, catalog: LibrarySnapshot) {
        version = 1
        let required = Set(library.favorites + library.playlists.flatMap(\.songIDs))
        songs = (catalog.tracks + catalog.missingTracks + catalog.unplayableTracks)
            .filter { required.contains($0.id) }.map(Song.init)
        favorites = library.favorites
        playlists = library.playlists.map { List(name: $0.name, ids: $0.songIDs) }
    }

    public func data() throws -> Data {
        guard Set(songs.map(\.id)) == Set(favorites + playlists.flatMap(\.ids)) else {
            throw CocoaError(.fileReadCorruptFile)
        }
        let bytes = try JSONEncoder().encode(self)
        guard bytes.count <= Self.limit else { throw CocoaError(.fileWriteOutOfSpace) }
        return bytes
    }

    public struct Preview: Sendable {
        public let matched: Int
        public let unmatched: Int
        public let ambiguous: Int
        public var names: [String] { lists.map(\.name) }
        public let favorites: [UUID]
        fileprivate let lists: [(name: String, ids: [UUID])]

        public func additions(to library: ListeningLibrary) -> (favorites: Int, playlists: Int, entries: Int) {
            var result = library
            merge(into: &result)
            let before = library.playlists.reduce(0) { $0 + $1.songIDs.count }
            let after = result.playlists.reduce(0) { $0 + $1.songIDs.count }
            return (result.favorites.count - library.favorites.count, result.playlists.count - library.playlists.count,
                    after - before)
        }

        public func merge(into library: inout ListeningLibrary) {
            library.mergeFavorites(favorites)
            for list in lists {
                let match = library.playlists.first { $0.name.localizedCaseInsensitiveCompare(list.name) == .orderedSame }
                if let id = match?.id ?? library.create(list.name) { library.add(list.ids, to: id) }
            }
        }
    }

    public static func preview(file url: URL, catalog: LibrarySnapshot) throws -> Preview {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        let values = try url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
        guard values.isRegularFile == true, values.isSymbolicLink != true,
              let size = values.fileSize, size <= limit else { throw CocoaError(.fileReadCorruptFile) }
        let file = try FileHandle(forReadingFrom: url)
        defer { try? file.close() }
        return try preview(data: file.read(upToCount: limit + 1) ?? Data(), catalog: catalog)
    }

    public static func preview(data: Data, catalog: LibrarySnapshot) throws -> Preview {
        guard data.count <= limit else { throw CocoaError(.fileReadCorruptFile) }
        let backup = try JSONDecoder().decode(Self.self, from: data)
        let refs = Set(backup.favorites + backup.playlists.flatMap(\.ids))
        guard backup.version == 1, backup.songs.count == refs.count, Set(backup.songs.map(\.id)) == refs,
              backup.playlists.allSatisfy({ !$0.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }),
              backup.songs.allSatisfy({ $0.duration.isFinite && $0.duration > 0 }) else {
            throw CocoaError(.fileReadCorruptFile)
        }
        let local = (catalog.tracks + catalog.missingTracks + catalog.unplayableTracks).map(Song.init)
        let ids = Set(local.map(\.id))
        let byName = Dictionary(grouping: local, by: \.key)
        var matches = [UUID: UUID]()
        var claims = [UUID: [UUID]]()
        var ambiguous = 0
        for song in backup.songs {
            try Task.checkCancellation()
            if ids.contains(song.id) { matches[song.id] = song.id; continue }
            let candidates = byName[song.key, default: []].filter { abs($0.duration - song.duration) <= 0.5 }
            let album = MusicOrdering.key(song.album)
            let exact = album.isEmpty ? [] : candidates.filter { MusicOrdering.key($0.album) == album }
            let options = exact.isEmpty ? candidates : exact
            if options.count == 1, let only = options.first { claims[only.id, default: []].append(song.id) }
            else if options.count > 1 { ambiguous += 1 }
        }
        // Resolve fallback claims only after every exact ID has been reserved.
        for (target, claimants) in claims {
            if matches[target] == nil, claimants.count == 1 {
                matches[claimants[0]] = target
            } else {
                ambiguous += claimants.count
            }
        }
        let lists = backup.playlists.compactMap { list -> (String, [UUID])? in
            let result = list.ids.compactMap { matches[$0] }
            let name = list.name.trimmingCharacters(in: .whitespacesAndNewlines)
            return result.isEmpty && !list.ids.isEmpty ? nil : (name, result)
        }
        return Preview(matched: matches.count, unmatched: refs.count - matches.count - ambiguous,
                       ambiguous: ambiguous, favorites: backup.favorites.compactMap { matches[$0] }, lists: lists)
    }
}
