import CoreGraphics
import Foundation
import ImageIO
@testable import DesignSystem
import XCTest

final class ArtworkImageLoaderTests: XCTestCase {
    func testRetriesWhenThumbnailBecomesReadableAfterInitialFailure() async throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }

        let artworkURL = directory.appending(path: "cover.png")
        let artworkData = try pngData()
        let writer = Task.detached(priority: .utility) {
            try await Task.sleep(for: .milliseconds(220))
            try artworkData.write(to: artworkURL, options: .atomic)
        }

        let image = await ArtworkImageLoader.load(at: artworkURL)
        try await writer.value
        XCTAssertNotNil(image)
    }

    private func pngData() throws -> Data {
        let context = try XCTUnwrap(CGContext(data: nil, width: 2, height: 2, bitsPerComponent: 8,
                                              bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                              bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.setFillColor(CGColor(red: 1, green: 0, blue: 0, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: 2, height: 2))
        let image = try XCTUnwrap(context.makeImage())
        let output = NSMutableData()
        let destination = try XCTUnwrap(CGImageDestinationCreateWithData(output, "public.png" as CFString, 1, nil))
        CGImageDestinationAddImage(destination, image, nil)
        XCTAssertTrue(CGImageDestinationFinalize(destination))
        return output as Data
    }
}
