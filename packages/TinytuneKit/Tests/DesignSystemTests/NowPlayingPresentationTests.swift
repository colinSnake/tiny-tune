import CoreGraphics
import Domain
@testable import DesignSystem
import SwiftUI
import XCTest

final class NowPlayingPresentationTests: XCTestCase {
    func testStackedRecordYieldsSpaceForWrappedLyricsOnBothPlatforms() {
        for (art, minimum, maximum) in [(NowPlayingRecordGeometry.phone, CGFloat(160), CGFloat(340)),
                                        (NowPlayingRecordGeometry(), CGFloat(144), CGFloat(366))] {
            let width = art.fittedWidth(height: 230, minimum: minimum, maximum: maximum)
            let wrapped = art.fittedWidth(height: 165, minimum: minimum, maximum: maximum)
            XCTAssertEqual(width * art.size.height / art.size.width, 230, accuracy: 0.1)
            XCTAssertEqual(wrapped * art.size.height / art.size.width, 165, accuracy: 0.1)
            XCTAssertLessThan(wrapped, width)
            XCTAssertEqual(art.fittedWidth(height: 440, minimum: minimum, maximum: maximum), maximum)
            XCTAssertEqual(art.fittedWidth(height: -50, minimum: minimum, maximum: maximum), minimum)
        }
        #if os(macOS)
        XCTAssertEqual(NowPlayingRecord.stackedWidth(availableHeight: 495, detailHeight: 315, maximum: 366), 200)
        #endif
    }

    func testReservedRowsCountOnlySimultaneouslyVisibleLongAndBilingualCues() {
        let lyrics = LyricsDocument.parse("""
        [00:01]开头的长句
        [00:02]短句
        [00:03]短句
        [00:04]短句
        [00:05]短句
        [00:06]末尾的长句
        [00:07]
        [00:08]The river
        [00:08]河流
        [00:09]再接一句长句
        """)
        XCTAssertEqual(NowPlayingLyricWindow.maxWrappedRows(in: lyrics) { $0.count > 2 }, 3)
        XCTAssertEqual(NowPlayingLyricWindow.maxWrappedRows(in: lyrics) { _ in false }, 1)
        XCTAssertEqual(NowPlayingLyricWindow.maxWrappedRows(in: lyrics) { _ in true }, 5)
        XCTAssertEqual(NowPlayingLyricWindow.maxWrappedRows(in: .parse("[00:01]短句")) { _ in false }, 0)
        XCTAssertEqual(NowPlayingLyricWindow.maxWrappedRows(in: .parse("纯文本")) { _ in true }, 0)
    }

    func testCompactLyricsKeepFirstMiddleAndLastSungCuesAndSkipInstrumentalGaps() {
        let document = LyricsDocument.parse("""
        [00:01]一
        [00:02]二
        [00:03]
        [00:04]三
        [00:05]四
        [00:06]五
        [00:07]六
        [00:08]
        """)
        func compact(at time: Double) -> [Int] {
            NowPlayingLyricWindow(document: document, position: time).compactVisible
        }
        XCTAssertEqual(compact(at: 0), [0, 1, 3])
        XCTAssertEqual(compact(at: 1), [0, 1, 3])
        XCTAssertEqual(compact(at: 3), [3, 4, 5])
        XCTAssertEqual(compact(at: 5), [3, 4, 5])
        XCTAssertEqual(compact(at: 7), [4, 5, 6])
        XCTAssertEqual(compact(at: 8), [4, 5, 6])
        let single = NowPlayingLyricWindow(document: .parse("[00:01]一句"), position: 1)
        XCTAssertEqual(single.compactVisible, [0])
    }

    #if os(macOS)
    @MainActor
    func testMacLyricStripExpandsForLongAndBilingualCuesAtBothWidths() async throws {
        let short = LyricsDocument.parse((1...5).map { "[00:0\($0)]短句" }.joined(separator: "\n"))
        let long = LyricsDocument.parse((1...5).map { "[00:0\($0)]" + String(repeating: "一段长歌词", count: 5) }
            .joined(separator: "\n"))
        for width in [300, 428] {
            @MainActor func height(_ lyrics: LyricsDocument, at position: Double) throws -> Int {
                let strip = NowPlayingLyricStrip(document: lyrics, position: position, animates: false)
                    .frame(width: CGFloat(width)).environment(\.dynamicTypeSize, .large)
                let image = try XCTUnwrap(ImageRenderer(content: strip).cgImage)
                XCTAssertEqual(image.width, width)
                return image.height
            }
            let baseline = try height(short, at: 3)
            XCTAssertEqual(baseline, 200)
            let wrapped = try height(long, at: 3)
            XCTAssertGreaterThan(wrapped, baseline)
            XCTAssertEqual(try height(long, at: 1), wrapped)
            XCTAssertEqual(try height(long, at: 5), wrapped)
            let bilingualStrip = LyricsDocument.parse((1...5).map { "[00:0\($0)]A short line\n[00:0\($0)]中文" }
                .joined(separator: "\n"))
            XCTAssertGreaterThan(try height(bilingualStrip, at: 3), baseline)
        }
    }
    #endif

    func testLyricEdgesSoftenSymmetricallyWithoutBlurringTheFocus() {
        let lyrics = LyricsDocument.parse((1...8).map { "[00:0\($0)]Line \($0)" }.joined(separator: "\n"))
        let middle = NowPlayingLyricWindow(document: lyrics, position: 4)
        XCTAssertEqual(middle.visible.map(middle.softness), [1, 0.18, 0, 0.18, 1])
        for position in 0...8 {
            let window = NowPlayingLyricWindow(document: lyrics, position: Double(position))
            XCTAssertEqual(window.softness(at: window.current ?? window.upcoming!), 0)
        }
        let short = NowPlayingLyricWindow(document: .parse("[00:01]A\n[00:02]B"), position: 1)
        XCTAssertEqual(short.visible.map(short.softness), [0, 0])
    }

    func testCoverRotatesClockwiseAndKeepsItsAngleAcrossPause() {
        let start = ContinuousClock.now
        var rotation = RecordLabelRotation()
        rotation.setRunning(true, at: start)
        XCTAssertEqual(rotation.degrees(at: start + .seconds(4)), 90, accuracy: 0.001)
        rotation.setRunning(false, at: start + .seconds(5))
        XCTAssertEqual(rotation.degrees(at: start + .seconds(25)), 112.5, accuracy: 0.001)
        rotation.setRunning(true, at: start + .seconds(25))
        XCTAssertEqual(rotation.degrees(at: start + .seconds(38)), 45, accuracy: 0.001)
    }

    func testTonearmBendsFromTheOuterPivotIntoTheGrooves() {
        let record = NowPlayingRecordGeometry()
        XCTAssertGreaterThan(hypot(record.pivot.x - record.center.x, record.pivot.y - record.center.y), record.radius)
        XCTAssertLessThan(record.pivot.y, record.cartridge.y)
        XCTAssertTrue(record.tube.contains(where: { segment in
            segment.end.x < segment.control1.x && segment.control2.x < segment.control1.x
        }))
        let distance = hypot(record.cartridge.x - record.center.x, record.cartridge.y - record.center.y)
        XCTAssertLessThan(distance, record.radius)
        XCTAssertGreaterThan(distance, record.labelRadius)
    }

    func testTonearmUsesTheApprovedUpperRightProfileOnBothPlatforms() {
        for geometry in [NowPlayingRecordGeometry(), .phone] {
            let radius = geometry.radius
            let center = geometry.center
            let tip = geometry.needleTip
            XCTAssertEqual((geometry.pivot.x - center.x) / radius, 133.0 / 134, accuracy: 0.001)
            XCTAssertEqual((center.y - geometry.pivot.y) / radius, 122.0 / 134, accuracy: 0.001)
            XCTAssertEqual((geometry.cartridge.x - center.x) / radius, 95.0 / 134, accuracy: 0.001)
            XCTAssertEqual((tip.x - center.x) / radius, 85.8581 / 134, accuracy: 0.001)
            XCTAssertEqual((center.y - tip.y) / radius, 57.9206 / 134, accuracy: 0.001)
            XCTAssertEqual(geometry.tube.count, 2)
            XCTAssertEqual(geometry.tube.last?.end, geometry.cartridge)
        }
    }

    func testPhoneRecordCentersDiscAndPlacesNeedleOnPlayableGrooves() {
        let geometry = NowPlayingRecordGeometry.phone
        XCTAssertEqual(geometry.center.x, geometry.size.width / 2)
        let tip = geometry.needleTip
        let distance = hypot(tip.x - geometry.center.x, tip.y - geometry.center.y)
        XCTAssertGreaterThan(distance, geometry.labelRadius + 6)
        XCTAssertLessThan(distance, geometry.radius - 5)
        XCTAssertLessThanOrEqual(geometry.pivot.x + 20, geometry.size.width)
    }

    func testArtworkOccupiesAboutTwoThirdsOfTheDiscOnBothPlatforms() {
        for geometry in [NowPlayingRecordGeometry(), .phone] {
            XCTAssertGreaterThanOrEqual(geometry.labelRadius / geometry.radius, 0.66)
            XCTAssertLessThanOrEqual(geometry.labelRadius / geometry.radius, 0.72)
            let tip = geometry.needleTip
            let distance = hypot(tip.x - geometry.center.x, tip.y - geometry.center.y)
            XCTAssertGreaterThan(distance, geometry.labelRadius + 6)
            XCTAssertLessThan(distance, geometry.radius - 5)
        }
    }

    func testLyricWindowShowsFiveLinesAroundCurrentCueAndFillsAtSongEdges() {
        let document = LyricsDocument.parse("""
        [00:02.00]第一句
        [00:04.00]第二句
        [00:06.00]第三句
        [00:08.00]第四句
        [00:10.00]第五句
        [00:12.00]第六句
        [00:14.00]第七句
        """)
        XCTAssertEqual(NowPlayingLyricWindow.visibleLineCount, 5)
        let opening = NowPlayingLyricWindow(document: document, position: 0)
        XCTAssertNil(opening.current)
        XCTAssertEqual(opening.visible, [0, 1, 2, 3, 4])
        let first = NowPlayingLyricWindow(document: document, position: 2)
        XCTAssertEqual(first.current, 0)
        XCTAssertEqual(first.visible, [0, 1, 2, 3, 4])
        let middle = NowPlayingLyricWindow(document: document, position: 8)
        XCTAssertEqual(middle.current, 3)
        XCTAssertEqual(middle.visible, [1, 2, 3, 4, 5])
        let last = NowPlayingLyricWindow(document: document, position: 20)
        XCTAssertEqual(last.current, 6)
        XCTAssertEqual(last.visible, [2, 3, 4, 5, 6])
        XCTAssertEqual(NowPlayingLyricWindow(document: document, position: 2).visible, first.visible)
    }

    func testLyricContextSkipsEmptyCuesAndDoesNotKeepSungLinesDuringGaps() {
        let document = LyricsDocument.parse("""
        [00:02.00]已经唱过
        [00:04.00]
        [00:07.00]即将演唱
        [00:09.00]下一句
        [00:11.00]
        """)
        let gap = NowPlayingLyricWindow(document: document, position: 5)
        XCTAssertNil(gap.current)
        XCTAssertEqual(gap.visible, [2, 3])
        let ending = NowPlayingLyricWindow(document: document, position: 12)
        XCTAssertNil(ending.current)
        XCTAssertEqual(ending.visible, [0, 2, 3], "Keep recent sung lines visible during the instrumental outro")

        let longOutro = NowPlayingLyricWindow(document: LyricsDocument.parse("""
        [00:02]第一句
        [00:04]第二句
        [00:06]第三句
        [00:08]第四句
        [00:10]第五句
        [00:12]第六句
        [00:14]最后一句
        [00:16]
        """), position: 18)
        XCTAssertNil(longOutro.current)
        XCTAssertEqual(longOutro.visible, [2, 3, 4, 5, 6])
    }

    func testLyricContextHandlesPlainTextAndShortSongsWithoutSyntheticRows() {
        let plain = NowPlayingLyricWindow(document: .parse("没有时间戳的歌词"), position: 10)
        XCTAssertTrue(plain.visible.isEmpty)
        let short = NowPlayingLyricWindow(document: .parse("[00:02.00]唯一一句"), position: 2)
        XCTAssertEqual(short.current, 0)
        XCTAssertEqual(short.visible, [0])
    }

    func testLyricWindowUsesUpcomingLineWithoutKeepingOldLyricsInAnInstrumentalGap() {
        let document = LyricsDocument.parse("""
        [00:02.00]第一句
        [00:04.00]
        [00:07.00]第二句
        [00:09.00]最后一句
        """)
        let opening = NowPlayingLyricWindow(document: document, position: 0)
        XCTAssertNil(opening.current)
        XCTAssertEqual(opening.upcoming, 0)
        let singing = NowPlayingLyricWindow(document: document, position: 2)
        XCTAssertEqual(singing.current, 0)
        XCTAssertEqual(singing.upcoming, 2)
        let instrumental = NowPlayingLyricWindow(document: document, position: 5)
        XCTAssertNil(instrumental.current)
        XCTAssertEqual(instrumental.upcoming, 2)
        let end = NowPlayingLyricWindow(document: document, position: 10)
        XCTAssertEqual(end.current, 3)
        XCTAssertNil(end.upcoming)
    }
}
