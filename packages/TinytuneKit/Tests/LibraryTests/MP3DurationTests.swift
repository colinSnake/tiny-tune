import Domain
import Foundation
@testable import Library
@testable import Playback
import XCTest

final class MP3DurationTests: XCTestCase {
    private let expectedDuration = 10.031

    private func fixture() throws -> URL {
        try XCTUnwrap(Bundle.module.url(forResource: "UnindexedVBR", withExtension: "mp3", subdirectory: "Fixtures"))
    }

    func testRescanCorrectsEstimatedDurationWithoutReplacingTheTrack() async throws {
        let path = try XCTUnwrap(RelativeAudioPath("UnindexedVBR.mp3"))
        let source = SourceDraft(name: "Fixture", identity: "vbr", bookmark: Data())
        let fixture = try fixture()
        let directory = FileManager.default.temporaryDirectory.appending(component: UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: directory) }
        try FileManager.default.copyItem(at: fixture, to: directory.appending(component: path.rawValue))

        let library = try await LibraryStore.open(inMemory: true)
        let old = try await library.confirm(.init(source: source, audio: [
            .init(path: path, metadata: .resolve(path, tags: .init()), duration: 12.957),
        ]))
        let track = try XCTUnwrap(old.tracks.first)
        _ = try await library.setDisplayNames(for: track.id, title: "Kept title", artist: nil)

        let scan = try await AudioScanner.scanDirectory(directory, source: source) { _ in }
        let corrected = try await library.confirm(scan)
        let updated = try XCTUnwrap(corrected.tracks.first)
        XCTAssertEqual(updated.duration, expectedDuration, accuracy: 0.05)
        XCTAssertEqual(updated.id, track.id)
        XCTAssertEqual(updated.metadata.title, "Kept title")
    }

    @MainActor
    func testPlayerUsesActualDurationEvenWithAnOlderCatalogEstimate() async throws {
        let audio = try fixture()
        let directory = FileManager.default.temporaryDirectory.appending(component: UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: directory) }
        let player = Player(snapshotStore: .init(url: directory.appending(component: "PlaybackSnapshot.json")))
        player.volume = 0
        defer { player.pause() }
        player.configure { _ in PlayableResource(url: audio, retaining: audio) }
        let path = try XCTUnwrap(RelativeAudioPath(audio.lastPathComponent))
        let track = Track(rootID: UUID(), path: path, metadata: .resolve(path, tags: .init()), duration: 12.957)

        player.play(track, in: [track])
        let deadline = ContinuousClock.now + .seconds(5)
        while player.phase == .loading, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTAssertEqual(player.phase, .playing)
        XCTAssertEqual(player.duration, expectedDuration, accuracy: 0.05)
    }
}
