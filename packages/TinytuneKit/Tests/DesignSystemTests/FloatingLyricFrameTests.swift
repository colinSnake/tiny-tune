#if os(macOS)
import DesignSystem
import Domain
import XCTest

final class FloatingLyricFrameTests: XCTestCase {
    private let document = LyricsDocument.parse("""
    [offset:250]
    [00:01]First
    [00:03]
    [00:04]
    [00:05]Second
    [00:05]Translation
    [00:08]Last
    [00:11]
    """)

    private func frame(_ position: Double, showsNext: Bool = true) -> FloatingLyricFrame {
        FloatingLyricFrame(document: document, position: position, showsNext: showsNext)
    }

    func testTimingAndSeekingRespectOffsetsAndExplicitGaps() {
        XCTAssertNil(frame(0).current)
        XCTAssertEqual(frame(0).next, "First")
        XCTAssertEqual(frame(0.75).current, "First")
        XCTAssertEqual(frame(0.75).next, "Second")
        XCTAssertNil(frame(2.75).current)
        XCTAssertEqual(frame(2.75).next, "Second")
        XCTAssertEqual(frame(7.75).current, "Last")
        XCTAssertNil(frame(7.75).next)
        XCTAssertNil(frame(10.75).current)
        XCTAssertNil(frame(10.75).next)
        XCTAssertEqual(frame(4).next, "Second")
        XCTAssertNil(frame(4).current)
    }

    func testTranslationTakesPrecedenceOverPreview() {
        XCTAssertEqual(frame(4.75).current, "Second\nTranslation")
        XCTAssertNil(frame(4.75).next)
        XCTAssertEqual(frame(1, showsNext: false).current, "First")
        XCTAssertNil(frame(1, showsNext: false).next)
        XCTAssertNil(frame(3, showsNext: false).next)
    }

    func testUntimedTextAndInvalidClocksNeverProduceActiveLines() {
        for value in [Double.nan, .infinity, -1] {
            XCTAssertNil(frame(value).current)
            XCTAssertNil(frame(value).next)
        }
        let plain = FloatingLyricFrame(document: .parse("Plain text"), position: 0, showsNext: true)
        XCTAssertNil(plain.current)
        XCTAssertNil(plain.next)
    }
}
#endif
