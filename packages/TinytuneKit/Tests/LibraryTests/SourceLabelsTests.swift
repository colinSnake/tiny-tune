import Domain
import Foundation
@testable import Library
import XCTest

final class SourceLabelsTests: XCTestCase {
    func testOnlyCollidingNamesNeedHintsAndAmbiguousParentsGetStableCodes() throws {
        let a = try XCTUnwrap(UUID(uuidString: "12345670-1111-1111-1111-111111111111"))
        let b = try XCTUnwrap(UUID(uuidString: "12345680-2222-2222-2222-222222222222"))
        let c = UUID()
        let names = [a: "Music", b: "ＭＵＳＩＣ", c: "Other"]
        let parents = [a: "North", b: "South", c: "Private"]
        let labels = SourceLabels(names: names, parents: parents)
        XCTAssertEqual(labels[a], "Music · North")
        XCTAssertEqual(labels[b], "ＭＵＳＩＣ · South")
        XCTAssertEqual(labels[c], "Other")
        for hints in [[a: "Disc", b: "disc"], [:], [a: "/private/path", b: ".hidden"]] {
            let first = SourceLabels(names: names, parents: hints)
            let reordered = SourceLabels(names: [c: "Other", b: "ＭＵＳＩＣ", a: "Music"], parents: hints)
            XCTAssertEqual(first[a], reordered[a])
            XCTAssertEqual(first[b], reordered[b])
            XCTAssertTrue(try XCTUnwrap(first[a]).hasSuffix("#1234567"))
            XCTAssertTrue(try XCTUnwrap(first[b]).hasSuffix("#1234568"))
            XCTAssertFalse(try XCTUnwrap(first[a]).contains("/"))
        }
    }

    @MainActor
    func testSameNamedFolderGrantsSurviveReopeningRenewalAndRemovingOneSource() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let data = try Data(contentsOf: XCTUnwrap(Bundle.module.url(forResource: "Numbered", withExtension: "m4a", subdirectory: "Fixtures")))
        let path = root.appending(path: "test.store")
        let parents = ["North", "South"]
        let folders = parents.map { root.appending(path: $0 + "/Music") }
        for folder in folders {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try data.write(to: folder.appending(path: "Song.m4a"))
        }
        func labels(_ snapshot: LibrarySnapshot) throws -> SourceLabels {
            let names = Dictionary(uniqueKeysWithValues: snapshot.sources.map { ($0.id, $0.name) })
            var hints = [UUID: String]()
            for source in snapshot.sources {
                let lease = try FolderAccess.open(source.bookmark)
                hints[source.id] = lease.parentLabel
            }
            return SourceLabels(names: names, parents: hints)
        }
        let grants = try folders.map(FolderAccess.prepare)
        let store = try await LibraryStore.open(location: path)
        for (folder, grant) in zip(folders, grants) {
            _ = try await store.confirm(AudioScanner.scanDirectory(folder, source: grant) { _ in })
        }
        let library = try await store.snapshot()
        let originalIDs = Set(library.tracks.map(\.id))
        XCTAssertEqual(originalIDs.count, 2)
        let reopened = try await LibraryStore.open(location: path)
        let current = try await reopened.snapshot()
        let north = try XCTUnwrap(current.sources.first { $0.identity == grants[0].identity })
        let south = try XCTUnwrap(current.sources.first { $0.identity == grants[1].identity })
        let before = try labels(current)
        XCTAssertEqual(before[north.id], "Music · North")
        XCTAssertEqual(before[south.id], "Music · South")
        _ = try await reopened.renewAccess(to: north.id, with: FolderAccess.prepare(folders[0]))
        let renewed = try await reopened.snapshot()
        XCTAssertEqual(try labels(renewed)[north.id], before[north.id])
        XCTAssertEqual(Set(renewed.tracks.map(\.id)), originalIDs)
        XCTAssertEqual(renewed.sources.map(\.name), ["Music", "Music"])
        let result = try await reopened.removeSource(north.id)
        XCTAssertEqual(try labels(result)[south.id], "Music")
        XCTAssertEqual(result.tracks.map(\.rootID), [south.id])
        for folder in folders { XCTAssertEqual(try Data(contentsOf: folder.appending(path: "Song.m4a")), data) }
    }
}
