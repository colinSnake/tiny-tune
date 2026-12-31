import CoreGraphics
import Foundation
import ImageIO
import MediaPlayer
@testable import Playback
import XCTest

@MainActor
final class SystemPlaybackArtworkTests: XCTestCase {
    func testRetriesThumbnailThatBecomesReadableDuringLoad() async throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }

        let artworkURL = directory.appending(path: "cover.png")
        let artworkData = try pngData()
        let writer = Task.detached(priority: .utility) {
            try await Task.sleep(for: .milliseconds(220))
            try artworkData.write(to: artworkURL, options: .atomic)
        }

        let artwork = SystemPlaybackArtwork(fallback: { nil })
        let firstMiss = expectation(description: "first miss releases the metadata")
        let loaded = expectation(description: "system artwork loaded")
        artwork.update(url: artworkURL) {
            XCTAssertFalse(artwork.awaitingFirstRead)
            if artwork.value == nil { firstMiss.fulfill() } else { loaded.fulfill() }
        }
        XCTAssertTrue(artwork.awaitingFirstRead)
        await fulfillment(of: [firstMiss, loaded], timeout: 3, enforceOrder: true)
        try await writer.value
        XCTAssertNotNil(artwork.value)
    }

    private func pngData() throws -> Data {
        let context = try XCTUnwrap(CGContext(data: nil, width: 2, height: 2, bitsPerComponent: 8,
                                              bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                              bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.setFillColor(CGColor(red: 0.78, green: 0.24, blue: 0.44, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: 2, height: 2))
        let image = try XCTUnwrap(context.makeImage())
        let output = NSMutableData()
        let destination = try XCTUnwrap(CGImageDestinationCreateWithData(output, "public.png" as CFString, 1, nil))
        CGImageDestinationAddImage(destination, image, nil)
        XCTAssertTrue(CGImageDestinationFinalize(destination))
        return output as Data
    }
}
