#if os(macOS)
import AppKit
import DesignSystem
import SwiftUI
import XCTest

final class TrackRowHighlightTests: XCTestCase {
    @MainActor
    func testPlaybackHighlightMovesFromTheOldTrackToTheCurrentTrack() throws {
        for scheme in [ColorScheme.light, .dark] {
            // These can be rows in Songs, different artist albums, or different discs.
            let first = UUID(), second = UUID()
            let initial = try renderRows(ids: [first, second], current: first, scheme: scheme)
            let advanced = try renderRows(ids: [first, second], current: second, scheme: scheme)
            XCTAssertGreaterThan(try alpha(initial, y: 20), 0)
            XCTAssertEqual(try alpha(initial, y: 60), 0)
            XCTAssertEqual(try alpha(advanced, y: 20), 0, "The old row must lose playback selection")
            XCTAssertGreaterThan(try alpha(advanced, y: 60), 0, "The new row must be highlighted without a click")
        }
    }

    @MainActor
    func testOffscreenCurrentTrackDoesNotLeaveAnyRowHighlighted() throws {
        let bitmap = try renderRows(ids: [UUID(), UUID()], current: UUID(), scheme: .light)
        XCTAssertEqual(try alpha(bitmap, y: 20), 0)
        XCTAssertEqual(try alpha(bitmap, y: 60), 0)
    }

    @MainActor
    func testClearingPlaybackRemovesTheCurrentRowHighlight() throws {
        let bitmap = try renderRows(ids: [UUID(), UUID()], current: nil, scheme: .light)
        XCTAssertEqual(try alpha(bitmap, y: 20), 0)
        XCTAssertEqual(try alpha(bitmap, y: 60), 0)
    }

    @MainActor
    func testKeyboardFocusRemainsDistinctFromPlaybackSelection() throws {
        func render(current: Bool, focused: Bool) throws -> NSBitmapImageRep {
            let view = Color.clear.frame(width: 100, height: 40)
                .trackRowHighlight(isCurrent: current, isFocused: focused)
                .environment(\.colorScheme, .light)
            return NSBitmapImageRep(cgImage: try XCTUnwrap(ImageRenderer(content: view).cgImage))
        }
        let current = try render(current: true, focused: false)
        let focusedCurrent = try render(current: true, focused: true)
        let keyboardOnly = try render(current: false, focused: true)
        XCTAssertGreaterThan(try alpha(keyboardOnly, y: 20), 0, "Single-click and keyboard navigation keep a focus cue")
        XCTAssertEqual(try alpha(current, y: 20), try alpha(focusedCurrent, y: 20), accuracy: 0.01,
                       "Playback highlight must not depend on which row still has keyboard focus")
        XCTAssertNotEqual(try alpha(current, y: 20), try alpha(keyboardOnly, y: 20),
                          "Keyboard browsing must not look like the current playing row")
    }

    @MainActor
    private func renderRows(ids: [UUID], current: UUID?, scheme: ColorScheme) throws -> NSBitmapImageRep {
        let view = VStack(spacing: 0) {
            ForEach(ids, id: \.self) { id in
                Color.clear.frame(width: 100, height: 40)
                    .trackRowHighlight(isCurrent: current == id)
            }
        }
        .environment(\.colorScheme, scheme)
        return NSBitmapImageRep(cgImage: try XCTUnwrap(ImageRenderer(content: view).cgImage))
    }

    private func alpha(_ bitmap: NSBitmapImageRep, y: Int) throws -> CGFloat {
        try XCTUnwrap(bitmap.colorAt(x: 50, y: y)).alphaComponent
    }
}
#endif
