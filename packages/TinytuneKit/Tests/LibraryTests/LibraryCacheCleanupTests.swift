import CoreGraphics
import Domain
import Foundation
import ImageIO
@testable import Library
import XCTest

@MainActor
final class LibraryCacheCleanupTests: XCTestCase {
    func testLyricsCleanupRemovesOnlyUnreferencedTrackCopies() async throws {
        let directory = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: directory) }
        let kept = UUID(), removed = UUID()
        let chosen = directory.appending(path: "original.lrc")
        try "[00:01.00]Original lyrics".write(to: chosen, atomically: true, encoding: .utf8)
        let copies = directory.appending(path: "copies")
        let store = ImportedLyricsStore(directory: copies)
        let candidate = try await store.prepareImport(from: chosen)
        try await store.save(candidate, for: kept)
        try await store.save(candidate, for: removed)
        let unrelated = copies.appending(path: "notes.txt")
        try Data([1]).write(to: unrelated)
        await store.removeUnreferenced(keeping: [kept])
        let keptLyrics = try await store.read(for: kept)
        let removedLyrics = try await store.read(for: removed)
        XCTAssertEqual(keptLyrics, candidate.document)
        XCTAssertNil(removedLyrics)
        XCTAssertTrue(FileManager.default.fileExists(atPath: unrelated.path))
        XCTAssertEqual(try String(contentsOf: chosen, encoding: .utf8), "[00:01.00]Original lyrics")
        await store.removeUnreferenced(keeping: [])
        XCTAssertFalse(FileManager.default.fileExists(atPath: copies.appending(path: "\(kept.uuidString).lrc").path))
    }

    func testArtworkCleanupKeepsSharedCoversAndDoesNotTouchUnrelatedFiles() throws {
        let directory = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: directory) }
        let kept = String(repeating: "a", count: 64), removed = String(repeating: "b", count: 64)
        let keptFile = directory.appending(path: "\(kept).jpg")
        let removedFile = directory.appending(path: "\(removed).jpg")
        let unrelated = directory.appending(path: "notes.jpg")
        let bytes = Data([12, 34, 56])
        for file in [keptFile, removedFile, unrelated] { try bytes.write(to: file) }
        let subdirectory = directory.appending(path: "\(String(repeating: "c", count: 64)).jpg")
        try FileManager.default.createDirectory(at: subdirectory, withIntermediateDirectories: false)
        ArtworkCache.removeUnreferenced(keeping: [kept], in: directory)
        XCTAssertEqual(try Data(contentsOf: keptFile), bytes, "Other sources may share this thumbnail")
        XCTAssertFalse(FileManager.default.fileExists(atPath: removedFile.path))
        XCTAssertEqual(try Data(contentsOf: unrelated), bytes)
        XCTAssertTrue(FileManager.default.fileExists(atPath: subdirectory.path))
        ArtworkCache.removeUnreferenced(keeping: [], in: directory)
        XCTAssertFalse(FileManager.default.fileExists(atPath: keptFile.path))
    }

    func testRescanRepairsCorruptCachedThumbnail() throws {
        let thumbnail = try pngData()
        let key = try XCTUnwrap(ArtworkCache.writeThumbnail(thumbnail))
        let cachedFile = try XCTUnwrap(ArtworkCache.url(for: key))
        defer { try? FileManager.default.removeItem(at: cachedFile) }

        try Data([0, 1, 2, 3]).write(to: cachedFile, options: .atomic)
        XCTAssertEqual(ArtworkCache.writeThumbnail(thumbnail), key)

        let source = try XCTUnwrap(CGImageSourceCreateWithURL(cachedFile as CFURL, nil))
        XCTAssertNotNil(CGImageSourceCreateImageAtIndex(source, 0, nil))
    }

    func testFLACPictureSurvivesRescanAndLegacyNegativeCache() async throws {
        let directory = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appending(path: "Sample.flac")
        let source = SourceDraft(name: "Album", identity: "FLAC", bookmark: Data())
        let cache = directory.appending(path: ".cache")
        let sample = try XCTUnwrap(Bundle.module.url(forResource: "Numbered", withExtension: "flac", subdirectory: "Fixtures"))
        let bytes = try Data(contentsOf: sample)
        let image = try pngData()
        let key = FolderAccess.digest(image)
        let cachedURL = try XCTUnwrap(ArtworkCache.url(for: key))
        defer { try? FileManager.default.removeItem(at: cachedURL) }

        func word(_ value: Int) -> Data {
            withUnsafeBytes(of: UInt32(value).bigEndian) { Data($0) }
        }
        // Insert a front-cover picture block after the mandatory STREAMINFO block.
        let mime = Data("image/png".utf8)
        var picture = word(3) + word(mime.count) + mime + word(0)
        for n in [2, 2, 32, 0, image.count] { picture.append(word(n)) }
        picture.append(image)
        var tagged = Data(bytes.prefix(42))
        tagged.append(word((6 << 24) | picture.count))
        tagged.append(picture)
        tagged.append(bytes.dropFirst(42))
        try tagged.write(to: url)
        let first = try await AudioScanner.scanDirectory(directory, source: source, cacheURL: cache) { _ in }
        XCTAssertEqual(first.audio.first?.artworkKey, key)
        let raw = try PropertyListSerialization.propertyList(from: Data(contentsOf: cache), format: nil)
        var old = try XCTUnwrap(raw as? [[String: Any]])
        var audio = try XCTUnwrap(old.first?["audio"] as? [String: Any])
        audio.removeValue(forKey: "artworkKey")
        old[0]["audio"] = audio
        old[0].removeValue(forKey: "checkedFLACPicture")
        try PropertyListSerialization.data(fromPropertyList: old, format: .binary, options: 0).write(to: cache)
        let repaired = try await AudioScanner.scanDirectory(directory, source: source, cacheURL: cache) { _ in }
        XCTAssertEqual(repaired.reusedCount, 0)
        XCTAssertEqual(repaired.audio.first?.artworkKey, key)
        let next = try await AudioScanner.scanDirectory(directory, source: source, cacheURL: cache) { _ in }
        XCTAssertEqual(next.reusedCount, 1)
        XCTAssertEqual(next.audio.first?.artworkKey, key)
        XCTAssertEqual(try Data(contentsOf: url), tagged)
    }

    func testCancelledSweepDoesNotRemoveArtworkOrLyrics() async throws {
        let directory = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: directory) }
        let copiedLyrics = directory.appending(path: "\(UUID().uuidString).lrc")
        let artwork = directory.appending(path: "\(String(repeating: "a", count: 64)).jpg")
        try Data([1]).write(to: copiedLyrics)
        try Data([1]).write(to: artwork)
        let lyrics = ImportedLyricsStore(directory: directory)
        await Task.detached {
            withUnsafeCurrentTask { $0?.cancel() }
            await lyrics.removeUnreferenced(keeping: [])
            ArtworkCache.removeUnreferenced(keeping: [], in: directory)
        }.value
        XCTAssertTrue(FileManager.default.fileExists(atPath: copiedLyrics.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: artwork.path))
    }

    private func temporaryFolder() throws -> URL {
        let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return directory
    }

    private func pngData() throws -> Data {
        let context = try XCTUnwrap(CGContext(data: nil, width: 2, height: 2, bitsPerComponent: 8,
                                              bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                              bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.setFillColor(CGColor(red: .random(in: 0...1), green: .random(in: 0...1), blue: .random(in: 0...1), alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: 2, height: 2))
        let image = try XCTUnwrap(context.makeImage())
        let output = NSMutableData()
        let destination = try XCTUnwrap(CGImageDestinationCreateWithData(output, "public.png" as CFString, 1, nil))
        CGImageDestinationAddImage(destination, image, nil)
        XCTAssertTrue(CGImageDestinationFinalize(destination))
        return output as Data
    }
}
