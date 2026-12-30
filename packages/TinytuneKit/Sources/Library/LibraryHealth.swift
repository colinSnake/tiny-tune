import Domain
import Foundation

/// Read-only, on-demand checks. Matching metadata is a review hint, never a deletion decision.
public struct LibraryHealth: Sendable {
    public enum Issue: CaseIterable, Sendable {
        case duplicate, missing, unplayable, offline, durationChanged, noLyrics, invalidLyrics, noArtwork, metadata
    }
    public private(set) var issues: [Issue: [Track]] = [:]
    public private(set) var checked = 0
    public private(set) var durations: [UUID: Double] = [:]

    public static func suspectedDuplicates(_ tracks: [Track], durations: [UUID: Double] = [:]) -> [Track] {
        func length(_ track: Track) -> Double { durations[track.id] ?? track.duration }
        let groups = Dictionary(grouping: tracks) {
            [MusicOrdering.key($0.metadata.title), MusicOrdering.key($0.metadata.artist ?? "")]
        }
        var result: [Track] = []
        for key in groups.keys.sorted(by: { $0.lexicographicallyPrecedes($1) }) {
            guard let values = groups[key], values.count > 1 else { continue }
            let sorted = values.sorted { length($0) < length($1) }
            for (i, track) in sorted.enumerated() where length(track) > 0 {
                if (i > 0 && length(track) - length(sorted[i - 1]) <= 1) ||
                    (i + 1 < sorted.count && length(sorted[i + 1]) - length(track) <= 1) {
                    result.append(track)
                }
            }
        }
        return result
    }

    public static func inspect(_ catalog: LibrarySnapshot, lyrics: ImportedLyricsStore,
                               progress: @Sendable (Int) -> Void) async throws -> Self {
        var result = Self()
        result.issues[.missing] = catalog.missingTracks
        result.issues[.unplayable] = catalog.unplayableTracks
        for source in catalog.sources {
            try Task.checkCancellation()
            let lease = try? FolderAccess.open(source.bookmark)
            defer { withExtendedLifetime(lease) {} }
            for track in catalog.contents(for: source.id).tracks {
                try Task.checkCancellation()
                defer {
                    result.checked += 1
                    if result.checked.isMultiple(of: 10) { progress(result.checked) }
                }
                let tags = track.metadata
                if tags.artist?.isEmpty != false || tags.title.contains("\u{FFFD}") ||
                    tags.artist?.contains("\u{FFFD}") == true || tags.title.isEmpty {
                    result.issues[.metadata, default: []].append(track)
                }
                if track.artworkKey == nil { result.issues[.noArtwork, default: []].append(track) }
                guard let lease else { result.issues[.offline, default: []].append(track); continue }
                let duration: Double?
                do {
                    let url = try lease.audioURL(for: track.path)
                    duration = try await AudioScanner.probeDuration(url)
                    if let duration {
                        result.durations[track.id] = duration
                        if abs(duration - track.duration) > 0.5 {
                            result.issues[.durationChanged, default: []].append(track)
                        }
                    } else {
                        result.issues[.unplayable, default: []].append(track)
                    }
                } catch is CancellationError { throw CancellationError() }
                catch { result.issues[.offline, default: []].append(track); continue }
                do {
                    let imported = try await lyrics.read(for: track.id)
                    let document = try imported ?? LyricsSidecar.read(in: lease.directory, audioPath: track.path)
                    if document == nil { result.issues[.noLyrics, default: []].append(track) }
                    else if let duration, let end = document?.cues.last, end.seconds > duration + 2 {
                        result.issues[.invalidLyrics, default: []].append(track)
                    }
                } catch is CancellationError { throw CancellationError() }
                catch { result.issues[.invalidLyrics, default: []].append(track) }
            }
        }
        try Task.checkCancellation()
        let measured = catalog.tracks.filter { result.durations[$0.id] != nil }
        result.issues[.duplicate] = suspectedDuplicates(measured, durations: result.durations)
        progress(result.checked)
        return result
    }
}
