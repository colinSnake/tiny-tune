import Foundation
@testable import Library
import XCTest

final class ImportPolicyTests: XCTestCase {
    func testOnlyCompleteFirstUSBDeliveryCanBypassReview() {
        let source = SourceDraft(name: "USB", identity: "local", bookmark: Data())
        var skip = SkipInfo()
        skip.add("broken")
        for mask in 0..<64 {
            let draft = ImportDraft(source: source, audio: [], skipped: mask & 32 == 0 ? [:] : [.invalidAudio: skip])
            let result = draft.canAutoConfirm(firstTransfer: mask & 1 == 0, local: mask & 2 == 0,
                                              hasSources: mask & 4 != 0, firstImport: mask & 8 == 0,
                                              added: mask & 16 == 0 ? 1 : 0)
            XCTAssertEqual(result, mask == 0, "Unexpected decision for mask \(mask)")
        }
    }

    func testStaleAndNonFileBookmarksNeverStartAccess() throws {
        var calls = 0
        func begin(_ allowed: Bool) -> Bool { calls += 1; return allowed }
        let file = URL(fileURLWithPath: "/fixture")
        let remote = try XCTUnwrap(URL(string: "https://example.invalid/"))
        for (root, stale) in [(file, true), (remote, false)] {
            XCTAssertThrowsError(try FolderAccess.startAccess(to: root, stale: stale, start: begin(true))) {
                XCTAssertEqual($0 as? FolderError, .chooseAgain)
            }
        }
        XCTAssertEqual(calls, 0)
        XCTAssertThrowsError(try FolderAccess.startAccess(to: file, stale: false, start: begin(false)))
        try FolderAccess.startAccess(to: file, stale: false, start: begin(true))
        XCTAssertEqual(calls, 2)
    }
}
