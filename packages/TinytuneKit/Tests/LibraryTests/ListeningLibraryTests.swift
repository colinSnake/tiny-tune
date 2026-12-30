import Domain
import Foundation
import Library
import XCTest

final class ListeningLibraryTests: XCTestCase {
    func testMoveAcrossMissingSongsPreservesHiddenSlots() throws {
        let ids = (0..<5).map { _ in UUID() }
        var library = ListeningLibrary()
        let list = try XCTUnwrap(library.create("Test"))
        library.add(ids, to: list)
        let visible = Set([ids[0], ids[3], ids[4]])
        library.move(ids[3], in: list, by: -1, isVisible: visible.contains)
        XCTAssertEqual(library.playlist(list)?.songIDs, [ids[3], ids[1], ids[2], ids[0], ids[4]])
        XCTAssertEqual(library.playlist(list)?.songIDs.filter(visible.contains), [ids[3], ids[0], ids[4]])
        library.move(ids[3], in: list, by: 1, isVisible: visible.contains)
        XCTAssertEqual(library.playlist(list)?.songIDs, ids)
    }

    func testListsRemainDistinctAndReconcileAfterRemoval() throws {
        let tracks = (0...2).map { number in
            let path = RelativeAudioPath("\(number).wav")!
            return Track(rootID: UUID(), path: path, metadata: .resolve(path, tags: .init()), duration: 30)
        }
        let ids = tracks.map(\.id)
        var library = ListeningLibrary()
        library.toggleFavorite(ids[0])
        library.toggleFavorite(ids[1])
        library.toggleFavorite(ids[0])
        XCTAssertEqual(library.favorites, [ids[1]])
        library.recordPlayback(ids[2])
        XCTAssertNil(library.create(" \t"))
        let first = try XCTUnwrap(library.create("  Night  ", firstSong: ids[0]))
        XCTAssertNil(library.create("night"))
        let second = try XCTUnwrap(library.create("Day"))
        library.rename(first, to: "DAY")
        XCTAssertEqual(library.playlist(first)?.name, "Night")
        library.rename(first, to: "Moon")
        library.add([ids[1], ids[0], ids[2], ids[1]], to: first)
        library.move(ids[2], in: first, by: -1)
        library.move(ids[0], in: first, by: -1)
        XCTAssertEqual(library.playlist(first)?.songIDs, [ids[0], ids[2], ids[1]])
        library.remove(ids[0], from: first)
        library.delete(second)
        XCTAssertEqual(library.playlists.count, 1)
        library.reconcile(with: LibrarySnapshot(tracks: Array(tracks.prefix(2))))
        XCTAssertEqual(library.playlist(first)?.songIDs, [ids[1]])
        XCTAssertEqual(library.playlist(first)?.name, "Moon")
        XCTAssertEqual(library.favorites, [ids[1]])
        XCTAssertTrue(library.recent.isEmpty)
    }

    func testRecentIsUniqueBoundedAndPersistsSeparately() throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let file = root.appending(path: "ListeningLibrary.json")
        var library = try ListeningLibrary.load(from: file)
        let ids = (0..<110).map { _ in UUID() }
        for id in ids { library.recordPlayback(id) }
        library.recordPlayback(ids[45])
        XCTAssertEqual(library.recent.count, 100)
        XCTAssertEqual(library.recent.first, ids[45])
        XCTAssertEqual(library.recent.last, ids[10])
        XCTAssertEqual(Set(library.recent).count, 100)
        library.toggleFavorite(ids[45])
        library.create("Evening", firstSong: ids[7])
        try library.save(to: file)
        var copy = try ListeningLibrary.load(from: file)
        XCTAssertEqual(copy, library)
        copy.clearRecent()
        XCTAssertTrue(copy.recent.isEmpty)
        XCTAssertEqual(copy.playlists, library.playlists)
        XCTAssertEqual(copy.favorites, library.favorites)
        let bytes = try Data(contentsOf: file)
        var json = try XCTUnwrap(JSONSerialization.jsonObject(with: bytes) as? [String: Any])
        json["version"] = 99
        let future = try JSONSerialization.data(withJSONObject: json)
        try future.write(to: file)
        XCTAssertThrowsError(try ListeningLibrary.load(from: file))
        XCTAssertEqual(try Data(contentsOf: file), future)
    }
}
