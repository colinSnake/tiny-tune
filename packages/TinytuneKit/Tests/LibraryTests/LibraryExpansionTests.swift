import Domain
import Foundation
@testable import Library
import XCTest

final class LibraryExpansionTests: XCTestCase {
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
}
