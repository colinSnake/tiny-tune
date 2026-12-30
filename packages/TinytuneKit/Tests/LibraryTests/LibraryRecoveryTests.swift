import AVFoundation
import Domain
import Foundation
@testable import Library
import XCTest

final class LibraryRecoveryTests: XCTestCase {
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
}
