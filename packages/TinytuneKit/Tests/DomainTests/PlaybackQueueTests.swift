import Domain
import Foundation
import XCTest

final class PlaybackQueueTests: XCTestCase {
    func testShufflePreservesExplicitRequeueOfPlayedSongs() throws {
        let songs = (0..<6).map { _ in UUID() }
        var queue = PlaybackQueue(ids: songs)
        for _ in 0..<3 { queue.advance(mode: .off, automatic: false) }
        queue.enqueue(songs[0], at: .next)
        queue.enqueue(songs[2], at: .last)
        queue = try JSONDecoder().decode(PlaybackQueue.self, from: JSONEncoder().encode(queue))
        queue.setShuffle(true, recent: Array(songs.prefix(4).reversed()))
        XCTAssertEqual(queue.upcoming.first, songs[0])
        XCTAssertEqual(queue.upcoming.last, songs[2])
        XCTAssertEqual(Set(queue.upcoming), [songs[0], songs[2], songs[4], songs[5]])
        XCTAssertEqual(queue.upcoming.count, 4)
        queue.setShuffle(false)
        queue.setShuffle(true)
        XCTAssertEqual(queue.upcoming.first, songs[0])
        XCTAssertEqual(queue.upcoming.last, songs[2])
    }

    func testRewindToManuallyRequeuedSongCannotDuplicateCurrentOnShuffle() throws {
        let songs = (0..<4).map { _ in UUID() }
        var queue = PlaybackQueue(ids: songs)
        queue.advance(mode: .off, automatic: false)
        queue.enqueue(songs[0], at: .next)
        XCTAssertEqual(queue.previous(), songs[0])
        queue.setShuffle(true)
        XCTAssertFalse(queue.upcoming.contains(songs[0]))
        XCTAssertEqual(Set(queue.upcoming), Set(songs.dropFirst()))
        XCTAssertEqual(try JSONDecoder().decode(PlaybackQueue.self, from: JSONEncoder().encode(queue)), queue)
    }

    func testEnqueueBuildsSilentQueueAndMovesInsteadOfDuplicating() throws {
        let a = UUID(), b = UUID(), c = UUID()
        var queue = PlaybackQueue()
        queue.enqueue(a, at: .last)
        queue.enqueue(b, at: .last)
        queue.enqueue(c, at: .next)
        queue.enqueue(a, at: .last)
        XCTAssertNil(queue.current)
        XCTAssertEqual(queue.upcoming, [c, b, a])
        XCTAssertEqual(queue.ids, queue.upcoming)
        XCTAssertEqual(try JSONDecoder().decode(PlaybackQueue.self, from: JSONEncoder().encode(queue)), queue)
        XCTAssertEqual(queue.advance(mode: .off, automatic: false), c)
        let before = queue
        XCTAssertFalse(queue.enqueue(c, at: .last))
        XCTAssertEqual(queue, before)
    }

    func testManualOrderAfterRewindPreservesHistoryAndReplayOnce() throws {
        let skipped = UUID(), a = UUID(), b = UUID(), c = UUID(), d = UUID(), extra = UUID()
        var queue = PlaybackQueue(ids: [skipped, a, b, c, d], start: a)
        XCTAssertEqual(queue.advance(mode: .off, automatic: true), b)
        XCTAssertEqual(queue.advance(mode: .off, automatic: true), c)
        XCTAssertEqual(queue.previous(), b)
        queue.enqueue(extra, at: .next)
        queue.enqueue(a, at: .last)
        queue.enqueue(d, at: .next)
        XCTAssertEqual(queue.history, [a])
        XCTAssertEqual(queue.upcoming, [d, extra, c, a])
        XCTAssertEqual(queue.ids, [skipped, b, d, extra, c, a])
        queue = try JSONDecoder().decode(PlaybackQueue.self, from: JSONEncoder().encode(queue))
        XCTAssertEqual(queue.advance(mode: .one, automatic: true), b)
        XCTAssertEqual(queue.advance(mode: .one, automatic: false), d)
        XCTAssertEqual(queue.previous(), b)
        XCTAssertEqual(queue.upcoming, [d, extra, c, a])
        queue.removeUpcoming(extra)
        queue.setShuffle(true)
        queue.setShuffle(false)
        XCTAssertEqual(queue.upcoming, [d, c, a])
    }

    func testEnqueueInShuffleOnlyMovesRequestedSongAndKeepsSourceOrder() throws {
        let songs = (0..<6).map { _ in UUID() }
        var queue = PlaybackQueue(ids: songs)
        var rng = FixtureRNG(state: 24)
        queue.setShuffle(true, using: &rng)
        let order = queue.upcoming
        let extra = UUID()
        queue.enqueue(order[3], at: .next)
        queue.enqueue(extra, at: .last)
        XCTAssertEqual(queue.upcoming, [order[3], order[0], order[1], order[2], order[4], extra])
        XCTAssertTrue(queue.isShuffled)
        XCTAssertEqual(try JSONDecoder().decode(PlaybackQueue.self, from: JSONEncoder().encode(queue)), queue)
        queue.setShuffle(false)
        XCTAssertEqual(queue.upcoming, Array(songs.dropFirst()) + [extra])
    }

    func testQueueWithoutManualOrderFlagStillDecodes() throws {
        let original = PlaybackQueue(ids: [UUID(), UUID()])
        var json = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(original)) as? [String: Any])
        json.removeValue(forKey: "hasManualOrder")
        let data = try JSONSerialization.data(withJSONObject: json)
        XCTAssertEqual(try JSONDecoder().decode(PlaybackQueue.self, from: data), original)
    }

    func testJumpSkipsPendingItemsWithoutInventingHistory() {
        let songs = (0..<5).map { _ in UUID() }
        var queue = PlaybackQueue(ids: songs, start: songs[0])
        XCTAssertTrue(queue.jump(to: songs[3]))
        XCTAssertEqual(queue.history, [songs[0]])
        XCTAssertEqual(queue.upcoming, [songs[4]])
        XCTAssertEqual(queue.previous(), songs[0])
        XCTAssertEqual(queue.upcoming, [songs[3], songs[4]])
        XCTAssertEqual(queue.advance(mode: .off, automatic: false), songs[3])
        XCTAssertEqual(queue.advance(mode: .off, automatic: true), songs[4])
    }

    func testStartingInMiddleDoesNotInventPriorPlayback() {
        let songs = (0..<4).map { _ in UUID() }
        var queue = PlaybackQueue(ids: songs, start: songs[2])
        XCTAssertNil(queue.previous())
        XCTAssertEqual(queue.upcoming, [songs[3]])
    }

    func testShuffleIsSeededAndDoesNotReplaceCurrentOrConsumeRepeatOne() {
        let songs = (0..<5).map { _ in UUID() }
        var left = PlaybackQueue(ids: songs, start: songs[1])
        var right = left
        var rng = FixtureRNG(state: 73)
        var other = FixtureRNG(state: 73)
        left.setShuffle(true, using: &rng)
        right.setShuffle(true, using: &other)
        XCTAssertEqual(left.current, songs[1])
        let pending = left.upcoming
        XCTAssertEqual(pending, right.upcoming)
        XCTAssertEqual(pending.count, 4)
        XCTAssertEqual(Set(pending), Set(songs.filter { $0 != songs[1] }))
        XCTAssertEqual(left.advance(mode: .one, automatic: true, using: &rng), songs[1])
        XCTAssertEqual(left.upcoming, pending)
        XCTAssertTrue(left.history.isEmpty)
        XCTAssertEqual(left.advance(mode: .one, automatic: false, using: &rng), pending[0])
        XCTAssertEqual(left.previous(), songs[1])
        XCTAssertEqual(left.upcoming, pending)
        left.setShuffle(false, using: &rng)
        XCTAssertFalse(left.isShuffled)
        XCTAssertEqual(left.current, songs[1])
        XCTAssertEqual(left.upcoming, Array(songs.dropFirst(2)))
    }

    func testShuffleDefersRecentSongsWithoutDroppingAnyFromTheRound() {
        let songs = (0..<351).map { _ in UUID() }
        let recent = Array(songs.prefix(91))
        for seed in 1...12 {
            var rng = FixtureRNG(state: UInt64(seed))
            var queue = PlaybackQueue(ids: songs)
            queue.setShuffle(true, recent: recent, using: &rng)
            XCTAssertEqual(Set(queue.upcoming.prefix(260)), Set(songs.dropFirst(91)))
            XCTAssertEqual(Set(queue.upcoming.suffix(90)), Set(recent.dropFirst()))
            var heard = [songs[0]]
            while let id = queue.advance(mode: .off, automatic: heard.count.isMultiple(of: 2), using: &rng) {
                heard.append(id)
            }
            XCTAssertEqual(heard.count, songs.count)
            XCTAssertEqual(Set(heard), Set(songs))
        }
    }

    func testShuffleOfFullyRecentCollectionStartsFromOlderHalf() throws {
        let songs = (0..<6).map { _ in UUID() }
        var queue = PlaybackQueue(shuffling: songs, recent: [UUID()] + songs)
        let first = try XCTUnwrap(queue.current)
        XCTAssertEqual(Set([first] + queue.upcoming.prefix(2)), Set(songs.suffix(3)))
        XCTAssertEqual(Set(queue.upcoming.suffix(3)), Set(songs.prefix(3)))
        queue.setShuffle(false)
        XCTAssertEqual(queue.ids, songs)
        XCTAssertEqual(PlaybackQueue(shuffling: [songs[0]], recent: songs).current, songs[0])
    }

    func testShuffleFinishesWithoutRepeatAndLoopsInASeparateRoundWithoutBoundaryRepeat() throws {
        let songs = (0..<6).map { _ in UUID() }
        var queue = PlaybackQueue(ids: songs, start: songs[0])
        var rng = FixtureRNG(state: 21)
        queue.setShuffle(true, using: &rng)
        var firstRound = [songs[0]]
        while let id = queue.advance(mode: .off, automatic: true, using: &rng) { firstRound.append(id) }
        XCTAssertEqual(Set(firstRound), Set(songs))
        XCTAssertEqual(firstRound.count, songs.count)
        let boundary = try XCTUnwrap(queue.advance(mode: .all, automatic: true, using: &rng))
        XCTAssertNotEqual(boundary, firstRound.last)
        XCTAssertEqual(Set([boundary] + queue.upcoming), Set(songs))
        XCTAssertEqual(queue.upcoming.count, songs.count - 1)
        XCTAssertEqual(queue.previous(), firstRound.last)
        XCTAssertEqual(queue.advance(mode: .all, automatic: false, using: &rng), boundary)
    }

    func testPreviousAndNextAcrossLoopBoundaryLeaveNewRoundIntact() throws {
        let a = UUID(), b = UUID()
        var queue = PlaybackQueue(ids: [a, b], start: a)
        var rng = FixtureRNG(state: 9)
        queue.setShuffle(true, using: &rng)
        XCTAssertEqual(queue.advance(mode: .all, automatic: false, using: &rng), b)
        XCTAssertEqual(queue.advance(mode: .all, automatic: false, using: &rng), a)
        XCTAssertEqual(queue.upcoming, [b])
        XCTAssertEqual(queue.previous(), b)
        XCTAssertEqual(queue.upcoming, [a])
        queue = try JSONDecoder().decode(PlaybackQueue.self, from: JSONEncoder().encode(queue))
        XCTAssertEqual(queue.advance(mode: .off, automatic: false, using: &rng), a)
        XCTAssertEqual(queue.upcoming, [b])
        XCTAssertEqual(queue.advance(mode: .off, automatic: false, using: &rng), b)
        XCTAssertNil(queue.advance(mode: .off, automatic: false, using: &rng))
    }

    func testShuffledRemovalEliminatesAllReferencesAcrossRounds() throws {
        let songs = (0..<4).map { _ in UUID() }
        var queue = PlaybackQueue(ids: songs, start: songs[0])
        var rng = FixtureRNG(state: 49)
        queue.setShuffle(true, using: &rng)
        let remove = try XCTUnwrap(queue.advance(mode: .off, automatic: false, using: &rng))
        XCTAssertEqual(queue.previous(), songs[0])
        queue.removeUpcoming(remove)
        XCTAssertFalse(queue.upcoming.contains(remove))
        XCTAssertFalse(queue.ids.contains(remove))
        XCTAssertFalse(queue.history.contains(remove))
        for _ in 0..<12 { XCTAssertNotEqual(queue.advance(mode: .all, automatic: true, using: &rng), remove) }
    }

    func testMissingShuffledCurrentRetainsShuffledTailWithoutBringingBackHistory() throws {
        let songs = (0..<5).map { _ in UUID() }
        var queue = PlaybackQueue(ids: songs, start: songs[0])
        var rng = FixtureRNG(state: 5)
        queue.setShuffle(true, using: &rng)
        let current = try XCTUnwrap(queue.advance(mode: .off, automatic: false, using: &rng))
        let pending = queue.upcoming
        queue.removeTracks([current])
        XCTAssertNil(queue.current)
        XCTAssertEqual(queue.upcoming, pending)
        XCTAssertTrue(queue.history.isEmpty)
        XCTAssertTrue(queue.isShuffled)
        XCTAssertFalse(queue.ids.contains(songs[0]))
        XCTAssertEqual(queue.advance(mode: .off, automatic: false, using: &rng), pending[0])
    }

    func testSingleSongShuffleCanRepeatWithoutCreatingFakePrevious() {
        let song = UUID()
        var queue = PlaybackQueue(ids: [song], start: song)
        var rng = FixtureRNG(state: 7)
        queue.setShuffle(true, using: &rng)
        XCTAssertNil(queue.advance(mode: .off, automatic: true, using: &rng))
        XCTAssertEqual(queue.advance(mode: .all, automatic: true, using: &rng), song)
        XCTAssertNil(queue.previous())
    }
}

private struct FixtureRNG: RandomNumberGenerator {
    var state: UInt64

    mutating func next() -> UInt64 {
        state &+= 0x9e3779b97f4a7c15
        var value = state
        value = (value ^ (value >> 30)) &* 0xbf58476d1ce4e5b9
        value = (value ^ (value >> 27)) &* 0x94d049bb133111eb
        return value ^ (value >> 31)
    }
}

extension PlaybackQueueTests {
    func testShuffleHintsPreserveManualPositionsAndHistoryBands() throws {
        let ids = (0..<9).map { _ in UUID() }
        let artists = Dictionary(uniqueKeysWithValues: ids.enumerated().map { ($0.element, String($0.offset % 2)) })
        for _ in 0..<30 {
            var queue = PlaybackQueue(ids: ids)
            queue.enqueue(ids[1], at: .next)
            queue.enqueue(ids[8], at: .last)
            queue.setShuffle(true, recent: [ids[6], ids[7]], hints: .init(artists: artists, preferred: [ids[2]]))
            let upcoming = queue.upcoming
            XCTAssertEqual(upcoming.first, ids[1])
            XCTAssertEqual(upcoming[1], ids[2])
            XCTAssertEqual(upcoming.last, ids[8])
            XCTAssertEqual(Set(upcoming[5...6]), Set(ids[6...7]))
            XCTAssertEqual(Set(upcoming), Set(ids.dropFirst()))
            XCTAssertEqual(try JSONDecoder().decode(PlaybackQueue.self, from: JSONEncoder().encode(queue)), queue)
        }
    }
}
