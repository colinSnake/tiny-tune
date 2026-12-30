import AVFoundation
import Domain
import Foundation
@testable import Library
import XCTest

final class LibraryRecoveryTests: XCTestCase {
    private func song(album: String) -> Track {
        .init(rootID: UUID(), path: RelativeAudioPath("Sample.wav")!,
              metadata: .init(title: "Sample", artist: "Singer", albumArtist: nil, album: album),
              duration: 90)
    }

    func testBackupFileReservesExactIDsAndSkipsContestedMatches() throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = directory.appending(path: "backup.json")
        let a = song(album: "First"), b = song(album: "Second")
        let otherA = song(album: "First"), otherB = song(album: "Second")
        for sources in [[a, b], [b, a]] {
            var lists = ListeningLibrary()
            for source in sources { lists.toggleFavorite(source.id) }
            let list = try XCTUnwrap(lists.create("Travel"))
            lists.add(sources.map(\.id), to: list)
            try PlaylistBackup(library: lists, catalog: .init(tracks: sources)).data().write(to: file)

            for (catalog, expected) in [([otherA], [UUID]()), ([a], [a.id]),
                                        ([otherA, otherB], sources.map { $0.id == a.id ? otherA.id : otherB.id })] {
                let plan = try PlaylistBackup.preview(file: file, catalog: .init(tracks: catalog))
                XCTAssertEqual(plan.matched, expected.count)
                XCTAssertEqual(plan.ambiguous, 2 - expected.count)
                XCTAssertEqual(plan.unmatched, 0)
                XCTAssertEqual(plan.favorites, Array(expected.reversed()))
                var restored = ListeningLibrary()
                let additions = plan.additions(to: restored)
                XCTAssertEqual(additions.favorites, expected.count)
                XCTAssertEqual(additions.entries, expected.count)
                XCTAssertEqual(additions.playlists, expected.isEmpty ? 0 : 1)
                plan.merge(into: &restored)
                XCTAssertTrue(plan.additions(to: restored) == (0, 0, 0))
                plan.merge(into: &restored)
                XCTAssertEqual(restored.favorites, Array(expected.reversed()))
                XCTAssertEqual(restored.playlists.first?.songIDs ?? [], expected)
                XCTAssertEqual(restored.playlists.count, expected.isEmpty ? 0 : 1)
                print("Backup restore: matched=\(plan.matched) ambiguous=\(plan.ambiguous) preview=\(plan.favorites.count) saved=\(restored.favorites.count)")
            }
        }
    }

    private func silence(at url: URL, seconds: Int) throws {
        let format = try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate: 8000, channels: 1))
        let frames = AVAudioFrameCount(seconds * 8000)
        let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames))
        buffer.frameLength = frames
        buffer.floatChannelData?[0].update(repeating: 0, count: Int(frames))
        let file = try AVAudioFile(forWriting: url, settings: format.settings)
        try file.write(from: buffer)
    }

    @MainActor
    func testOnlyCurrentConfirmationRemovesSourceAndKeepsAudioOnDisk() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        let folder = root.appending(path: "Library")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let url = folder.appending(path: "Keep.wav")
        let missing = folder.appending(path: "Moved.wav")
        let damaged = folder.appending(path: "Broken.wav")
        for file in [url, missing, damaged] { try silence(at: file, seconds: 2) }
        let bytes = try Data(contentsOf: url)
        let source = try FolderAccess.prepare(folder)
        let location = root.appending(path: "Catalog.store")
        let store = try await LibraryStore.open(location: location)
        let first = try await store.confirm(AudioScanner.scanDirectory(folder, source: source) { _ in })
        let id = try XCTUnwrap(first.sources.first?.id)
        let keptID = try XCTUnwrap(first.tracks.first { $0.path.rawValue == "Keep.wav" }?.id)
        var lists = ListeningLibrary()
        lists.toggleFavorite(keptID)
        let list = try XCTUnwrap(lists.create("Demo", firstSong: keptID))
        var removal = SourceRemovalPrompt()
        removal.request(id, in: first)
        removal.cancel()
        XCTAssertNil(removal.confirm(id, in: first))
        let afterCancel = try await store.snapshot()
        XCTAssertEqual(afterCancel.tracks.count, 3)
        lists.reconcile(with: afterCancel)
        XCTAssertEqual(lists.favorites, [keptID])
        XCTAssertEqual(lists.playlist(list)?.songIDs, [keptID])

        removal.request(id, in: first)
        try FileManager.default.moveItem(at: missing, to: root.appending(path: "Moved.wav"))
        try Data("broken".utf8).write(to: damaged, options: .atomic)
        let latest = try await store.confirm(AudioScanner.scanDirectory(folder, source: source) { _ in })
        XCTAssertEqual(latest.missingTracks.count, 1)
        XCTAssertEqual(latest.unplayableTracks.count, 1)
        XCTAssertNil(removal.confirm(id, in: latest))
        removal.request(id, in: latest)
        XCTAssertEqual(removal.songCount, 3)
        XCTAssertNil(removal.confirm(UUID(), in: latest))
        let confirmed = try XCTUnwrap(removal.confirm(id, in: latest))
        XCTAssertNil(removal.confirm(id, in: latest))
        let changes = try await store.removeSourceChanges(confirmed.id)
        let final = latest.applying(changes)
        lists.reconcile(with: final)
        XCTAssertTrue(lists.favorites.isEmpty)
        XCTAssertEqual(lists.playlist(list)?.songIDs, [])
        XCTAssertTrue(final.sources.isEmpty)
        let reopened = try await LibraryStore.open(location: location)
        let persisted = try await reopened.snapshot()
        XCTAssertTrue(persisted.sources.isEmpty)
        XCTAssertEqual(try Data(contentsOf: url), bytes)
        print("Removal: cancel=\(afterCancel.tracks.count) confirmed=\(persisted.tracks.count) originalBytes=\(bytes.count) unchanged")
    }

    @MainActor
    func testHealthUsesLiveDurationAfterAudioReplacementWithoutRescanning() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let file = root.appending(path: "track.wav"), lrc = root.appending(path: "track.lrc")
        let text = Data("[00:01]First\n[00:08]Last\n".utf8)
        try text.write(to: lrc)
        let source = try FolderAccess.prepare(root)
        let store = try await LibraryStore.open(inMemory: true)
        let lyrics = ImportedLyricsStore(directory: root.appending(path: "private"))
        for (before, after) in [(12, 2), (2, 12)] {
            try silence(at: file, seconds: before)
            let catalog = try await store.confirm(AudioScanner.scanDirectory(root, source: source) { _ in })
            let track = try XCTUnwrap(catalog.tracks.first)
            XCTAssertEqual(track.duration, Double(before), accuracy: 0.01)
            let initial = try await LibraryHealth.inspect(catalog, lyrics: lyrics) { _ in }
            XCTAssertEqual(initial.issues[.invalidLyrics]?.count ?? 0, before == 2 ? 1 : 0)
            try silence(at: file, seconds: after)
            let original = try Data(contentsOf: file)
            let report = try await LibraryHealth.inspect(catalog, lyrics: lyrics) { _ in }
            XCTAssertNil(report.issues[.offline])
            XCTAssertTrue(report.issues[.unplayable, default: []].isEmpty)
            XCTAssertNil(initial.issues[.durationChanged])
            XCTAssertEqual(report.issues[.durationChanged]?.first?.id, track.id)
            XCTAssertEqual(try XCTUnwrap(report.durations[track.id]), Double(after), accuracy: 0.01)
            XCTAssertEqual(report.issues[.invalidLyrics]?.count ?? 0, after == 2 ? 1 : 0)
            let stored = try await store.snapshot()
            XCTAssertEqual(stored.tracks.first?.duration, track.duration)
            XCTAssertEqual(try Data(contentsOf: file), original)
            XCTAssertEqual(try Data(contentsOf: lrc), text)
            print("Health: indexed=\(before)s file=\(after)s cue=8s invalid=\(report.issues[.invalidLyrics]?.count ?? 0)")
        }
    }
}
