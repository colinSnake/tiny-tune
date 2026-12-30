import Domain
import Foundation
@testable import Library
import XCTest

final class LibraryExpansionTests: XCTestCase {
    private func song(_ name: String, _ singer: String = "A", _ duration: Double = 90, _ added: Double = 0) -> Track {
        .init(rootID: UUID(), path: RelativeAudioPath("\(name).wav")!,
              metadata: .init(title: name, artist: singer, albumArtist: nil, album: "Test"),
              duration: duration, dateAdded: Date(timeIntervalSince1970: added))
    }

    func testOldLibraryAndSmartLists() throws {
        let tracks = [song("B", "C", 90, 80), song("A", "B"), song("C", "A")]
        let index = LibraryIndex(tracks: tracks)
        XCTAssertEqual(index.byArtistName.map(\.id), tracks.reversed().map(\.id))
        let url = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: url) }
        try Data(#"{"version":1,"favorites":[],"recent":[],"playlists":[]}"#.utf8).write(to: url)
        var library = try ListeningLibrary.load(from: url)
        let old = Date.now.addingTimeInterval(-31 * 86400)
        let ids = tracks.map(\.id)
        library.recordPlayback(ids[0], at: old)
        library.recordPlayback(ids[0], at: old)
        library.recordPlayback(ids[1])
        library.setLyricOffset(500, for: ids[0])
        try library.save(to: url)
        library = try ListeningLibrary.load(from: url)
        XCTAssertEqual(library.songs(in: .added, index: index).first, ids[0])
        XCTAssertEqual(library.songs(in: .frequent, index: index), Array(ids.prefix(2)))
        XCTAssertEqual(library.songs(in: .unplayed, index: index), [ids[2]])
        XCTAssertEqual(library.songs(in: .forgotten, index: index), [ids[0]])
        for _ in 0..<230 { library.recordPlayback(UUID()) }
        XCTAssertEqual(library.shuffleHistory(limit: 200).count, 200)
        XCTAssertEqual(library.shuffleHistory(limit: 50), Array(library.recent.prefix(50)))
        library.clearRecent()
        XCTAssertTrue(library.shuffleHistory(limit: 200).isEmpty)
        XCTAssertNil(library.statistics)
        XCTAssertEqual(library.lyricOffset(for: ids[0]), 500)
        library.reconcile(with: .init())
        XCTAssertEqual(library.lyricOffset(for: ids[0]), 0)
    }

    func testBackupRemapsAcrossDevicesWithoutGuessingOrOverwriting() throws {
        let source = [song("A"), song("B"), song("C")]
        let other = [song("A"), song("B"), song("B"), song("C", "A", 100)]
        var library = ListeningLibrary()
        library.toggleFavorite(source[0].id)
        let id = try XCTUnwrap(library.create("Road"))
        library.add(source.map(\.id), to: id)
        let data = try PlaylistBackup(library: library, catalog: .init(tracks: source)).data()
        XCTAssertFalse(String(decoding: data, as: UTF8.self).contains(".wav"))
        let preview = try PlaylistBackup.preview(data: data, catalog: .init(tracks: other))
        XCTAssertEqual(preview.matched, 1)
        XCTAssertEqual(preview.ambiguous, 1)
        XCTAssertEqual(preview.unmatched, 1)
        var dest = ListeningLibrary()
        let target = try XCTUnwrap(dest.create("road", firstSong: other[1].id))
        preview.merge(into: &dest)
        preview.merge(into: &dest)
        XCTAssertEqual(dest.favorites, [other[0].id])
        XCTAssertEqual(dest.playlist(target)?.songIDs, [other[1].id, other[0].id])
        XCTAssertEqual(dest.playlists.count, 1)
        XCTAssertThrowsError(try PlaylistBackup.preview(data: Data(), catalog: .init()))
        XCTAssertEqual(Set(LibraryHealth.suspectedDuplicates(other)), Set(other[1...2]))
    }

    @MainActor
    func testScanReuseRechecksScopeChangesAndCacheDamage() async throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let cache = folder.appending(path: ".cache")
        let file = folder.appending(path: "A.m4a")
        let sample = try XCTUnwrap(Bundle.module.url(forResource: "Numbered", withExtension: "m4a", subdirectory: "Fixtures"))
        try FileManager.default.copyItem(at: sample, to: file)
        let source = SourceDraft(name: "test", identity: "id", bookmark: Data())
        func scan() async throws -> ImportDraft {
            try await AudioScanner.scanDirectory(folder, source: source, cacheURL: cache) { _ in }
        }
        let first = try await scan()
        let second = try await scan()
        XCTAssertEqual(first.audio.count, 1)
        XCTAssertEqual(second.reusedCount, 1)
        try Data("broken".utf8).write(to: cache)
        let recovered = try await scan()
        XCTAssertEqual(recovered.reusedCount, 0)
        XCTAssertEqual(recovered.audio.count, 1)
        try Data("invalid".utf8).write(to: file, options: .atomic)
        let updated = try await scan()
        XCTAssertTrue(updated.audio.isEmpty)
        XCTAssertEqual(updated.reusedCount, 0)
        XCTAssertThrowsError(try AudioScanner.verifyAccepted(second, in: folder))
    }

    @MainActor
    func testLyricRevisionAndTiming() async throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = ImportedLyricsStore(directory: folder)
        let track = song("Test")
        let file = folder.appending(path: track.id.uuidString + ".lrc")
        try Data("[00:01] [00:03]测试<00:01.20>行".utf8).write(to: file)
        func read(_ revision: Int, _ delay: Int) async throws -> LyricsDocument? {
            try await store.displayedLyrics(for: track.id, bookmark: nil, audioPath: track.path,
                                            revision: revision, delay: delay)?.document
        }
        let initial = try await read(1, 100)
        XCTAssertEqual(initial?.cues.map(\.milliseconds), [1100, 3100])
        XCTAssertEqual(initial?.cues.first?.lines, ["测试行"])
        XCTAssertEqual(initial?.shifted(by: -4000).cues.count, 1)
        try Data("[00:02]新行".utf8).write(to: file)
        let cached = try await read(1, 100)
        XCTAssertEqual(cached, initial)
        let fresh = try await read(2, 100)
        XCTAssertEqual(fresh?.cues.map(\.milliseconds), [2100])
    }
}

extension LibraryExpansionTests {
    @MainActor
    func testReadOnlyHealthChecksRealFilesAndLyricsOverride() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let fixture = try XCTUnwrap(Bundle.module.url(forResource: "Numbered", withExtension: "m4a", subdirectory: "Fixtures"))
        let original = try Data(contentsOf: fixture)
        let file = root.appending(path: "A.m4a")
        try original.write(to: file)
        let source = try FolderAccess.prepare(root)
        let store = try await LibraryStore.open(inMemory: true)
        let library = try await store.confirm(AudioScanner.scanDirectory(root, source: source) { _ in })
        let id = try XCTUnwrap(library.tracks.first?.id)
        let lyrics = ImportedLyricsStore(directory: root.appending(path: "private"))
        let first = try await LibraryHealth.inspect(library, lyrics: lyrics) { _ in }
        XCTAssertEqual(first.checked, 1)
        XCTAssertEqual(first.issues[.noLyrics]?.map(\.id), [id])
        let sidecar = root.appending(path: "A.lrc")
        try Data([0xFF, 0xFF]).write(to: sidecar)
        let bad = try await LibraryHealth.inspect(library, lyrics: lyrics) { _ in }
        XCTAssertEqual(bad.issues[.invalidLyrics]?.map(\.id), [id])
        let candidate = root.appending(path: "B.lrc")
        try Data("[00:00]测试".utf8).write(to: candidate)
        try await lyrics.save(lyrics.prepareImport(from: candidate), for: id)
        let valid = try await LibraryHealth.inspect(library, lyrics: lyrics) { _ in }
        XCTAssertNil(valid.issues[.invalidLyrics])
        XCTAssertNil(valid.issues[.noLyrics])
        XCTAssertEqual(try Data(contentsOf: file), original)
        XCTAssertEqual(try Data(contentsOf: sidecar), Data([0xFF, 0xFF]))
        try Data("invalid".utf8).write(to: file, options: .atomic)
        let damaged = try await LibraryHealth.inspect(library, lyrics: lyrics) { _ in }
        XCTAssertEqual(damaged.issues[.unplayable]?.map(\.id), [id])
    }
}
