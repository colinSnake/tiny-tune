import CoreGraphics
import Domain
import Foundation
import ImageIO
import MediaPlayer
@testable import Playback
import XCTest

final class PlaybackResumeTests: XCTestCase {
    @MainActor
    func testChangingShuffleDuringNextKeepsTargetAndPlaybackIntent() async throws {
        for playing in [true, false] {
            let store = try tempStore()
            let songs = try [track("A"), track("B"), track("C"), track("D")]
            let audio = try fixture(store, "mode-switch")
            let player = Player(snapshotStore: store)
            player.configure { _ in PlayableResource(url: audio, retaining: audio) }
            player.playAll(songs)
            try await wait { player.phase == .playing }
            if !playing { player.pause() }
            player.cyclePlaybackMode()
            player.next()
            XCTAssertEqual(player.phase, .loading)
            player.cyclePlaybackMode()
            XCTAssertEqual(player.mode, .shuffle)
            try await wait { player.phase != .loading }
            XCTAssertEqual(player.phase, playing ? .playing : .paused)
            XCTAssertEqual(player.current?.id, songs[1].id)
            XCTAssertEqual(Set(player.upcoming.map(\.id)), Set(songs.dropFirst(2).map(\.id)))
            XCTAssertTrue(try XCTUnwrap(store.load()).queue.isShuffled)
            player.next()
            let expected = player.upcoming.first?.id
            player.cyclePlaybackMode()
            try await wait { player.phase != .loading }
            XCTAssertEqual(player.current?.id, expected)
            XCTAssertEqual(player.phase, playing ? .playing : .paused)
            XCTAssertFalse(try XCTUnwrap(store.load()).queue.isShuffled)
            player.pause()
        }
    }

    @MainActor
    func testRapidNextSkipsPendingTargetWithoutInventingHistory() async throws {
        let store = try tempStore()
        let songs = try [track("A"), track("B"), track("C")]
        let audio = try fixture(store, "rapid")
        let player = Player(snapshotStore: store)
        player.configure { _ in PlayableResource(url: audio, retaining: audio) }
        player.playAll(songs)
        try await wait { player.phase == .playing }
        player.next()
        player.next()
        player.next() // Extra tap at the end must not discard the last valid target.
        try await wait { player.phase != .loading }
        XCTAssertEqual(player.current?.id, songs[2].id)
        XCTAssertEqual(player.phase, .playing)
        XCTAssertEqual(try store.load()?.queue.history, [songs[0].id])
        XCTAssertTrue(player.upcoming.isEmpty)
        player.pause()
    }

    @MainActor
    func testTimedPausePreservesPositionAndDoesNotRecordPausedNavigation() async throws {
        let store = try tempStore()
        let audio = try fixture(store, "timed-pause")
        let songs = try [track("First"), track("Second")]
        try seed(store, ids: songs.map(\.id), currentID: songs[0].id, position: 2, repeatMode: .off)
        let player = Player(snapshotStore: store)
        var started: [UUID] = []
        player.onPlaybackStarted = { started.append($0) }
        player.volume = 0
        player.configure { _ in PlayableResource(url: audio, retaining: audio) }
        defer { player.pause() }
        player.restoreCheckpoint(tracks: songs)
        XCTAssertTrue(started.isEmpty)
        player.resume()
        try await wait { player.phase == .playing }
        player.setSleepTimer(.deadline(.now.addingTimeInterval(0.1)))
        player.setSleepTimer(nil)
        try await Task.sleep(for: .milliseconds(220))
        XCTAssertEqual(player.phase, .playing)
        player.setSleepTimer(.deadline(.now.addingTimeInterval(0.15)))
        try await wait { player.phase == .paused }
        XCTAssertNil(player.sleepTimer)
        XCTAssertGreaterThan(player.position, 2)
        XCTAssertEqual(try store.load()?.position, player.position)
        XCTAssertEqual(player.upcoming.map(\.id), [songs[1].id])
        player.setSleepTimer(.trackEnd)
        player.next()
        try await wait { player.current?.id == songs[1].id && player.phase == .paused }
        XCTAssertNil(player.sleepTimer)
        XCTAssertEqual(started, [songs[0].id])
    }

    @MainActor
    func testSleepAtTrackEndOverridesRepeatAndKeepsQueue() async throws {
        let store = try tempStore()
        let audio = try fixture(store, "end-of-track", seconds: 1)
        let songs = try [track("First"), track("Second")]
        let player = Player(snapshotStore: store)
        player.volume = 0
        player.configure { _ in PlayableResource(url: audio, retaining: audio) }
        defer { player.pause() }
        player.cyclePlaybackMode()
        player.playAll(songs)
        try await wait { player.phase == .playing }
        player.setSleepTimer(.trackEnd)
        try await wait { player.phase == .ended }
        XCTAssertNil(player.sleepTimer)
        XCTAssertEqual(player.mode, .repeatOne)
        XCTAssertEqual(player.current?.id, songs[0].id)
        XCTAssertEqual(player.upcoming.map(\.id), [songs[1].id])
        XCTAssertTrue(try XCTUnwrap(store.load()).ended)
    }

    @MainActor
    func testEditingQueueWhilePausedSurvivesRestoreAndBrowsingSongs() async throws {
        let store = try tempStore()
        let audio = try fixture(store, "edit-queue")
        let songs = try [track("Current"), track("Album"), track("Request"), track("Last")]
        let player = Player(snapshotStore: store)
        player.volume = 0
        player.configure { _ in PlayableResource(url: audio, retaining: audio) }
        player.playAll(Array(songs.prefix(2)), allowsSongsHandoff: true)
        try await wait { player.phase == .playing && player.seekingAvailable }
        player.pause()
        player.seek(4)
        try await wait { player.position >= 3.9 }
        XCTAssertFalse(player.enqueue(songs[0], at: .next))
        XCTAssertTrue(player.enqueue(songs[2], at: .next))
        XCTAssertTrue(player.enqueue(songs[3], at: .last))
        player.moveUpcoming(songs[1].id, to: .last)
        player.continueInSongs(songs)
        let expected = [songs[2].id, songs[3].id, songs[1].id]
        XCTAssertEqual(player.phase, .paused)
        XCTAssertEqual(player.upcoming.map(\.id), expected)
        XCTAssertEqual(player.position, 4, accuracy: 0.1)

        let restored = Player(snapshotStore: store)
        restored.volume = 0
        restored.configure { _ in PlayableResource(url: audio, retaining: audio) }
        defer { restored.pause() }
        restored.restoreCheckpoint(tracks: songs)
        XCTAssertEqual(restored.current?.id, songs[0].id)
        XCTAssertEqual(restored.phase, .paused)
        XCTAssertEqual(restored.position, 4, accuracy: 0.1)
        restored.play(songs[0], in: songs, allowsSongsHandoff: true)
        restored.continueInSongs(songs)
        try await wait { restored.phase == .playing }
        XCTAssertEqual(restored.upcoming.map(\.id), expected)
        restored.next()
        try await wait { restored.current?.id == songs[2].id && restored.phase == .playing }
        XCTAssertEqual(restored.upcoming.map(\.id), Array(expected.dropFirst()))
    }

    @MainActor
    func testEnqueueFromIdleWaitsForPlayAndGuardsInFlightAdvance() async throws {
        let store = try tempStore()
        let audio = try fixture(store, "idle-queue")
        let songs = try [track("First"), track("Second"), track("Third")]
        let player = Player(snapshotStore: store)
        player.enqueue(songs[1], at: .last)
        player.enqueue(songs[0], at: .next)
        XCTAssertNil(player.current)
        XCTAssertEqual(player.phase, .idle)
        XCTAssertTrue(player.hasContext)
        let probe = CandidateProbe(resources: [songs[0].id: audio], suspended: songs[0].id)
        let restored = Player(snapshotStore: store)
        restored.volume = 0
        restored.configure { try await probe.open($0.id) }
        defer { restored.pause() }
        restored.restoreCheckpoint(tracks: songs)
        XCTAssertEqual(restored.upcoming.map(\.id), [songs[0].id, songs[1].id])
        restored.resume()
        try await waitForCandidate(probe)
        XCTAssertFalse(restored.enqueue(songs[2], at: .next))
        await probe.releaseSuspended()
        try await wait { restored.phase == .playing }
        XCTAssertEqual(restored.current?.id, songs[0].id)
        XCTAssertTrue(restored.enqueue(songs[2], at: .next))
        XCTAssertEqual(restored.phase, .playing)
        XCTAssertEqual(restored.upcoming.map(\.id), [songs[2].id, songs[1].id])
        restored.removeTracks([songs[2].id])
        XCTAssertEqual(restored.upcoming.map(\.id), [songs[1].id])
    }

    @MainActor
    func testSingleTrackAlbumContinuesNaturallyInSongsOrder() async throws {
        let store = try tempStore()
        let songs = try [track("Before"), track("Album song"), track("Missing"), track("Tail Z"), track("Tail A")]
        let current = songs[1]
        let short = try fixture(store, "single-album", seconds: 1)
        let long = try fixture(store, "songs-tail")
        let player = Player(snapshotStore: store)
        player.volume = 0
        player.configure { track in
            if track.id == songs[2].id { throw CocoaError(.fileNoSuchFile) }
            let url = track.id == current.id ? short : long
            return PlayableResource(url: url, retaining: url)
        }
        defer { player.pause() }

        player.play(current, in: [current], allowsSongsHandoff: true)
        XCTAssertTrue(player.upcoming.isEmpty, "Remain in the album until Songs is opened")
        player.continueInSongs(songs)
        XCTAssertEqual(player.current?.id, current.id)
        XCTAssertEqual(player.upcoming.map(\.id), Array(songs.dropFirst(2).map(\.id)))
        XCTAssertTrue(player.canGoNext)
        try await wait { player.phase == .ended || (player.current?.id == songs[3].id && player.phase == .playing) }
        XCTAssertEqual(player.current?.id, songs[3].id)
        XCTAssertEqual(player.skippedTrackCount, 1)
        XCTAssertEqual(player.upcoming.map(\.id), [songs[4].id])
        XCTAssertEqual(try store.load()?.queue.history, [current.id])
    }

    @MainActor
    func testSongsHandoffWhilePausedPreservesPositionAndIsOneShot() async throws {
        let store = try tempStore()
        let audio = try fixture(store, "paused-handoff")
        let songs = try [track("Album song"), track("Next"), track("Last")]
        let player = Player(snapshotStore: store)
        player.volume = 0
        player.configure { _ in PlayableResource(url: audio, retaining: audio) }
        defer { player.pause() }

        player.play(songs[0], in: [songs[0]], allowsSongsHandoff: true)
        try await wait { player.phase == .playing && player.seekingAvailable }
        player.pause()
        player.seek(6)
        try await wait { player.position >= 5.9 }
        let position = player.position
        player.continueInSongs(songs)
        XCTAssertEqual(player.phase, .paused)
        XCTAssertEqual(player.position, position)
        XCTAssertEqual(player.current?.id, songs[0].id)
        XCTAssertEqual(player.upcoming.map(\.id), [songs[1].id, songs[2].id])
        XCTAssertEqual(try store.load()?.queue.upcoming, [songs[1].id, songs[2].id])
        player.removeUpcoming(songs[1].id)
        player.continueInSongs([songs[0], songs[2], songs[1]])
        XCTAssertEqual(player.upcoming.map(\.id), [songs[2].id], "Reopening Songs does not overwrite an edited queue")
    }

    @MainActor
    func testPausedSameTrackSelectionEnablesSongsHandoffAndContinues() async throws {
        let store = try tempStore()
        let songs = try [track("Search current", duration: 1), track("Library next")]
        let short = try fixture(store, "paused-search-current", seconds: 1)
        let long = try fixture(store, "paused-search-next")
        let player = Player(snapshotStore: store)
        player.volume = 0
        player.configure { track in
            let url = track.id == songs[0].id ? short : long
            return PlayableResource(url: url, retaining: url)
        }
        defer { player.pause() }

        player.play(songs[0], in: [songs[0]])
        try await wait { player.phase == .playing }
        player.pause()
        player.play(songs[0], in: [songs[0]], allowsSongsHandoff: true)
        player.continueInSongs(songs)

        XCTAssertEqual(player.upcoming.map(\.id), [songs[1].id])
        try await wait { player.current?.id == songs[1].id && player.phase == .playing }
    }

    @MainActor
    func testSongsHandoffAtListEndDoesNotWrapOrReorderLater() async throws {
        let store = try tempStore()
        let audio = try fixture(store, "last-song", seconds: 1)
        let songs = try [track("Before"), track("Album song")]
        let player = Player(snapshotStore: store)
        player.volume = 0
        player.configure { _ in PlayableResource(url: audio, retaining: audio) }
        defer { player.pause() }

        player.play(songs[1], in: [songs[1]], allowsSongsHandoff: true)
        player.continueInSongs(songs)
        player.continueInSongs(Array(songs.reversed()))
        XCTAssertFalse(player.canGoNext)
        try await wait { player.phase == .ended }
        XCTAssertEqual(player.current?.id, songs[1].id)
        XCTAssertTrue(player.upcoming.isEmpty)
    }

    @MainActor
    func testSongsHandoffFromMultiTrackAlbumContinuesNaturallyAndKeepsHistory() async throws {
        let store = try tempStore()
        let songs = try [track("Earlier in album"), track("Album song"), track("Library next"), track("Album next")]
        let short = try fixture(store, "album-current", seconds: 1)
        let long = try fixture(store, "album-other-songs")
        let probe = CandidateProbe(resources: [songs[0].id: long, songs[1].id: short, songs[2].id: long, songs[3].id: long])
        let player = Player(snapshotStore: store)
        player.volume = 0
        player.configure { try await probe.open($0.id) }
        defer { player.pause() }

        player.playAll([songs[0], songs[1], songs[3]], allowsSongsHandoff: true)
        try await wait { player.phase == .playing }
        player.next()
        try await wait { player.current?.id == songs[1].id && player.phase == .playing }
        XCTAssertEqual(player.upcoming.map(\.id), [songs[3].id])

        player.continueInSongs(songs)
        XCTAssertEqual(player.current?.id, songs[1].id)
        XCTAssertEqual(player.phase, .playing)
        XCTAssertEqual(player.upcoming.map(\.id), [songs[2].id, songs[3].id])
        XCTAssertEqual(try store.load()?.queue.history, [songs[0].id])
        try await wait { player.current?.id != songs[1].id || player.phase == .ended }
        XCTAssertEqual(player.current?.id, songs[2].id)
        XCTAssertEqual(player.phase, .playing)
        let attempts = await probe.attempts
        XCTAssertEqual(attempts, [songs[0].id, songs[1].id, songs[2].id], "The handoff does not reopen the current audio")
    }

    @MainActor
    func testSongsHandoffInShuffleUsesFullSongsListWithoutRepeatingCurrent() async throws {
        let store = try tempStore()
        let songs = try [track("Library before"), track("Album song"), track("Library after"), track("Album next")]
        let short = try fixture(store, "shuffle-current", seconds: 1)
        let long = try fixture(store, "shuffle-upcoming")
        let player = Player(snapshotStore: store)
        player.volume = 0
        player.configure { track in
            let url = track.id == songs[1].id ? short : long
            return PlayableResource(url: url, retaining: url)
        }
        defer { player.pause() }
        player.cyclePlaybackMode()
        player.cyclePlaybackMode()

        player.play(songs[1], in: [songs[1], songs[3]], allowsSongsHandoff: true)
        XCTAssertEqual(player.upcoming.map(\.id), [songs[3].id])
        player.continueInSongs(songs)
        XCTAssertEqual(player.current?.id, songs[1].id)
        XCTAssertEqual(player.mode, .shuffle)
        let upcoming = player.upcoming.map(\.id)
        XCTAssertEqual(upcoming.count, 3)
        XCTAssertEqual(Set(upcoming), Set([songs[0].id, songs[2].id, songs[3].id]))
        XCTAssertEqual(try store.load()?.queue.isShuffled, true)
        player.continueInSongs(Array(songs.reversed()))
        XCTAssertEqual(player.upcoming.map(\.id), upcoming, "Reopening Songs does not reshuffle")
        try await wait { player.current?.id != songs[1].id || player.phase == .ended }
        XCTAssertEqual(player.current?.id, upcoming.first)
        XCTAssertEqual(player.upcoming.map(\.id), Array(upcoming.dropFirst()))
    }

    @MainActor
    func testSongsHandoffInRepeatOneRepeatsCurrentAndUsesSongsForManualNext() async throws {
        let store = try tempStore()
        let songs = try [track("Album song"), track("Library next"), track("Album next")]
        let short = try fixture(store, "repeat-current", seconds: 1)
        let long = try fixture(store, "repeat-upcoming")
        let probe = CandidateProbe(resources: [songs[0].id: short, songs[1].id: long, songs[2].id: long])
        let player = Player(snapshotStore: store)
        player.volume = 0
        player.configure { try await probe.open($0.id) }
        defer { player.pause() }
        player.cyclePlaybackMode()

        player.play(songs[0], in: [songs[0], songs[2]], allowsSongsHandoff: true)
        player.continueInSongs(songs)
        XCTAssertEqual(player.mode, .repeatOne)
        XCTAssertEqual(player.upcoming.map(\.id), [songs[1].id, songs[2].id])
        let deadline = ContinuousClock.now + .seconds(5)
        while await probe.attempts.count < 2, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(20))
        }
        let attempts = await probe.attempts
        XCTAssertEqual(Array(attempts.prefix(2)), [songs[0].id, songs[0].id])
        try await wait { player.phase == .playing }
        XCTAssertEqual(player.current?.id, songs[0].id)
        player.next()
        try await wait { player.current?.id == songs[1].id && player.phase == .playing }
        XCTAssertEqual(player.mode, .repeatOne)
    }

    @MainActor
    func testSongsHandoffWaitsForPendingNavigation() async throws {
        let store = try tempStore()
        let songs = try [track("Album A"), track("Album B"), track("Library next"), track("Album C"),
                         track("Removed from library"), track("Unavailable source")]
        let audio = try fixture(store, "deferred-songs")
        let probe = CandidateProbe(resources: Dictionary(uniqueKeysWithValues: songs.map { ($0.id, audio) }), suspended: songs[1].id)
        let player = Player(snapshotStore: store)
        player.volume = 0
        player.configure { try await probe.open($0.id) }
        defer { player.pause() }
        player.playAll([songs[0], songs[1], songs[3]], allowsSongsHandoff: true)
        try await wait { player.phase == .playing }
        player.next()
        XCTAssertEqual(player.phase, .loading)
        // The pending track resolves successfully even though its source was marked unavailable by the catalog.
        player.continueInSongs(songs, excludingUnavailableSources: [songs[1].rootID, songs[5].rootID])
        player.continueInSongs(Array(songs.reversed()))
        player.removeTracks([songs[4].id])
        try await waitForCandidate(probe)
        await probe.releaseSuspended()
        try await wait { player.current?.id == songs[1].id && player.phase == .playing }
        XCTAssertEqual(player.upcoming.map(\.id), [songs[2].id, songs[3].id])
        XCTAssertEqual(try store.load()?.queue.history, [songs[0].id])
        let attempts = await probe.attempts
        XCTAssertEqual(attempts, [songs[0].id, songs[1].id])
    }

    @MainActor
    func testSongsHandoffAppliesAfterPausingPendingNavigation() async throws {
        let store = try tempStore()
        let songs = try [track("Album A"), track("Library next"), track("Album B")]
        let audio = try fixture(store, "deferred-pause")
        let probe = CandidateProbe(resources: Dictionary(uniqueKeysWithValues: songs.map { ($0.id, audio) }), suspended: songs[2].id)
        let player = Player(snapshotStore: store)
        player.volume = 0
        player.configure { try await probe.open($0.id) }
        defer { player.pause() }
        player.playAll([songs[0], songs[2]], allowsSongsHandoff: true)
        try await wait { player.phase == .playing }
        player.next()
        player.continueInSongs(songs)
        try await waitForCandidate(probe)
        player.pause()
        await probe.releaseSuspended()
        XCTAssertEqual(player.phase, .paused)
        XCTAssertEqual(player.current?.id, songs[0].id)
        XCTAssertEqual(player.upcoming.map(\.id), [songs[1].id, songs[2].id])
    }

    @MainActor
    func testSongsHandoffAppliesAfterFailedNavigationWithoutStartingPlayback() async throws {
        let store = try tempStore()
        let songs = try [track("Group start"), track("Library next"), track("Failed group next")]
        let audio = try fixture(store, "deferred-failure")
        let probe = CandidateProbe(resources: [songs[0].id: audio, songs[1].id: audio], suspended: songs[2].id)
        let player = Player(snapshotStore: store)
        player.volume = 0
        player.configure { try await probe.open($0.id) }
        defer { player.pause() }
        player.playAll([songs[0], songs[2]], allowsSongsHandoff: true)
        try await wait { player.phase == .playing }
        player.next()
        player.continueInSongs(songs)
        try await waitForCandidate(probe)
        await probe.releaseSuspended()
        try await wait { player.phase == .failed }

        XCTAssertTrue(player.exhaustedCandidates)
        XCTAssertEqual(player.current?.id, songs[0].id)
        XCTAssertEqual(player.upcoming.map(\.id), [songs[1].id, songs[2].id])
        let attemptsBeforeRetry = await probe.attempts
        XCTAssertEqual(attemptsBeforeRetry, [songs[0].id, songs[2].id])

        player.resume()
        try await wait { player.current?.id == songs[1].id && player.phase == .playing }
    }

    @MainActor
    func testSongsHandoffDoesNotReuseDeferredRequestAfterNewQueue() async throws {
        let store = try tempStore()
        let songs = try [track("Old album"), track("Old album next"), track("New album"), track("Library next"), track("New album next")]
        let audio = try fixture(store, "deferred-replacement")
        let probe = CandidateProbe(resources: Dictionary(uniqueKeysWithValues: songs.map { ($0.id, audio) }), suspended: songs[1].id)
        let player = Player(snapshotStore: store)
        player.volume = 0
        player.configure { try await probe.open($0.id) }
        defer { player.pause() }
        player.playAll(Array(songs.prefix(2)), allowsSongsHandoff: true)
        try await wait { player.phase == .playing }
        player.next()
        player.continueInSongs(songs)
        try await waitForCandidate(probe)
        player.playAll([songs[2], songs[4]], allowsSongsHandoff: true)
        await probe.releaseSuspended()
        try await wait { player.current?.id == songs[2].id && player.phase == .playing }
        XCTAssertEqual(player.upcoming.map(\.id), [songs[4].id])
        player.continueInSongs(songs)
        XCTAssertEqual(player.upcoming.map(\.id), [songs[3].id, songs[4].id])
    }

    @MainActor
    func testSongsHandoffDoesNotReinsertRemovedTrack() throws {
        let store = try tempStore()
        let songs = try [track("Group start"), track("Removed from queue"), track("Library next")]
        let player = Player(snapshotStore: store)
        player.configure { _ in throw CocoaError(.fileNoSuchFile) }
        player.playAll(Array(songs.prefix(2)), allowsSongsHandoff: true)
        player.removeUpcoming(songs[1].id)
        player.continueInSongs(songs)
        XCTAssertEqual(player.upcoming.map(\.id), [songs[2].id])
        XCTAssertFalse(try XCTUnwrap(store.load()).queue.ids.contains(songs[1].id))
    }

    @MainActor
    func testSongsHandoffEligibilityAndRemovalSurviveRelaunchOnlyUntilUsed() async throws {
        let store = try tempStore()
        let songs = try [track("Group start"), track("Removed from queue"), track("Library next"), track("Group next")]
        let audio = try fixture(store, "handoff-relaunch")
        let original = Player(snapshotStore: store)
        original.volume = 0
        original.configure { _ in PlayableResource(url: audio, retaining: audio) }
        original.playAll([songs[0], songs[1], songs[3]], allowsSongsHandoff: true)
        try await wait { original.phase == .playing }
        original.pause()
        original.seek(6)
        try await wait { original.position >= 5.9 }
        original.removeUpcoming(songs[1].id)

        let restored = Player(snapshotStore: store)
        restored.restoreCheckpoint(tracks: songs)
        let restoredPosition = restored.position
        XCTAssertGreaterThanOrEqual(restoredPosition, 5.9)
        restored.continueInSongs(songs)
        XCTAssertEqual(restored.phase, .paused)
        XCTAssertEqual(restored.position, restoredPosition)
        XCTAssertEqual(restored.current?.id, songs[0].id)
        XCTAssertEqual(restored.upcoming.map(\.id), [songs[2].id, songs[3].id])

        let reopened = Player(snapshotStore: store)
        reopened.restoreCheckpoint(tracks: songs)
        reopened.continueInSongs([songs[0], songs[1], songs[3], songs[2]])
        XCTAssertEqual(reopened.upcoming.map(\.id), [songs[2].id, songs[3].id])
    }

    @MainActor
    func testV2CheckpointWithoutHandoffMetadataKeepsItsQueue() throws {
        let store = try tempStore()
        let songs = try [track("Current"), track("Library next"), track("Saved next")]
        let queue = PlaybackQueue(ids: [songs[0].id, songs[2].id])
        let data = try JSONSerialization.data(withJSONObject: [
            "version": 2, "queue": JSONSerialization.jsonObject(with: JSONEncoder().encode(queue)),
            "position": 2.5, "repeatMode": "off", "ended": false,
        ])
        try data.write(to: store.url)
        let player = Player(snapshotStore: store)
        player.restoreCheckpoint(tracks: songs)
        player.continueInSongs(songs)
        XCTAssertEqual(player.position, 2.5)
        XCTAssertEqual(player.upcoming.map(\.id), [songs[2].id])
    }

    @MainActor
    private func waitForCandidate(_ probe: CandidateProbe) async throws {
        let deadline = ContinuousClock.now + .seconds(3)
        while !(await probe.isWaiting), ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(20))
        }
        let isWaiting = await probe.isWaiting
        XCTAssertTrue(isWaiting)
    }

    @MainActor
    func testSongsDoesNotReplaceNonAlbumQueues() throws {
        let store = try tempStore()
        let songs = try [track("Album song"), track("Album track 2"), track("Library next")]
        let player = Player(snapshotStore: store)
        player.configure { _ in throw CocoaError(.fileNoSuchFile) }

        player.play(songs[0], in: [songs[0]], allowsSongsHandoff: true)
        player.play(songs[1], in: [songs[1]])
        player.continueInSongs(songs)
        XCTAssertTrue(player.upcoming.isEmpty, "A new row selection discards album handoff eligibility")

        player.playAll([songs[0]])
        player.continueInSongs(songs)
        XCTAssertTrue(player.upcoming.isEmpty, "Play All outside an album keeps its own scope")
        player.pause()
    }

    @MainActor
    func testPlayingPausedRowResumesWithoutReplacingQueue() async throws {
        let store = try tempStore()
        let current = try track("Current", album: "First album")
        let next = try track("Next", album: "Second album")
        let alternate = try track("Alternate", album: "Third album")
        let audio = try fixture(store, "row-resume")
        let player = Player(snapshotStore: store)
        player.volume = 0
        player.configure { _ in PlayableResource(url: audio, retaining: audio) }
        defer { player.pause() }

        player.play(current, in: [current, next])
        try await wait { player.phase == .playing && player.seekingAvailable }
        player.pause()
        player.seek(6)
        try await wait { player.position >= 5.9 }
        player.play(current, in: [current, alternate])
        try await wait { player.phase == .playing }
        XCTAssertGreaterThanOrEqual(player.position, 5.9)
        XCTAssertEqual(player.upcoming.map(\.id), [next.id])
        try await wait {
            player.checkpoint()
            return player.position > 6.1
        }
        player.next()
        try await wait { player.current?.id == next.id && player.phase == .playing }

        player.pause()
        player.play(alternate, in: [alternate, current])
        try await wait { player.current?.id == alternate.id && player.phase == .playing }
        XCTAssertEqual(player.upcoming.map(\.id), [current.id], "A different row uses its own collection")
    }

    @MainActor
    func testPlayingRestoredPausedRowResumesButPlayAllStartsFresh() async throws {
        let store = try tempStore()
        let tracks = try [track("Previous"), track("Current"), track("Next"), track("Alternate")]
        let originalQueue = Array(tracks.prefix(3))
        let current = tracks[1]
        let otherCollection = [current, tracks[3]]
        try seed(store, ids: originalQueue.map(\.id), currentID: current.id, position: 7, repeatMode: .off)
        let audio = try fixture(store, "row-checkpoint")
        let player = Player(snapshotStore: store)
        player.volume = 0
        player.configure { _ in PlayableResource(url: audio, retaining: audio) }
        defer { player.pause() }
        player.restoreCheckpoint(tracks: tracks)
        XCTAssertEqual(player.phase, .paused)

        player.play(current, in: otherCollection)
        try await wait { player.phase == .playing }
        XCTAssertGreaterThanOrEqual(player.position, 6.9)
        XCTAssertEqual(player.upcoming.map(\.id), [tracks[2].id])

        player.pause()
        player.playAll(otherCollection)
        XCTAssertEqual(player.current?.id, current.id)
        XCTAssertEqual(player.upcoming.map(\.id), [tracks[3].id])
        XCTAssertEqual(player.position, 0)
        try await wait { player.phase == .playing }
    }

    @MainActor
    func testSystemArtworkFollowsRestoredTrackAndRefreshedMetadata() async throws {
        let store = try tempStore()
        let initial = try track("Artwork", album: "Local album")
        func withArtwork(_ key: String?, metadata: TrackMetadata? = nil) -> Track {
            .init(id: initial.id, rootID: initial.rootID, path: initial.path, metadata: metadata ?? initial.metadata,
                  duration: initial.duration, dateAdded: initial.dateAdded, artworkKey: key)
        }
        func image(side: Int) throws -> CGImage {
            let context = try XCTUnwrap(CGContext(data: nil, width: side, height: side, bitsPerComponent: 8,
                                                bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
            context.setFillColor(red: 0.2, green: 0.6, blue: 0.4, alpha: 1)
            context.fill(CGRect(x: 0, y: 0, width: side, height: side))
            return try XCTUnwrap(context.makeImage())
        }
        let folder = store.url.deletingLastPathComponent()
        func writeImage(_ name: String, side: Int) throws {
            let cover = folder.appendingPathComponent(name + ".png")
            let png = try XCTUnwrap(CGImageDestinationCreateWithURL(cover as CFURL, "public.png" as CFString, 1, nil))
            CGImageDestinationAddImage(png, try image(side: side), nil)
            XCTAssertTrue(CGImageDestinationFinalize(png))
        }
        try writeImage("original", side: 64)

        try seed(store, ids: [initial.id], currentID: initial.id, position: 6, repeatMode: .off)
        let center = MPNowPlayingInfoCenter.default()
        let fallback = try image(side: 32)
        let player = Player(snapshotStore: store, artworkURL: { track in
            track.artworkKey.map { folder.appendingPathComponent($0 + ".png") }
        }, fallbackArtwork: { fallback })
        player.connectSystemControls()
        defer { player.removeTracks([initial.id]) }
        func artwork() -> MPMediaItemArtwork? { center.nowPlayingInfo?[MPMediaItemPropertyArtwork] as? MPMediaItemArtwork }

        player.restoreCheckpoint(tracks: [withArtwork("original")])
        try await wait { artwork()?.bounds.width == 64 }
        let published = try XCTUnwrap(artwork())
        XCTAssertEqual(published.image(at: CGSize(width: 16, height: 16))?.size.width, 16)
        XCTAssertEqual(center.nowPlayingInfo?[MPMediaItemPropertyTitle] as? String, "Artwork")
        XCTAssertEqual(center.nowPlayingInfo?[MPNowPlayingInfoPropertyElapsedPlaybackTime] as? Double, 6)
        player.pause()
        XCTAssertTrue(artwork() === published, "Pausing reuses the loaded cover")

        let persistent = Player.persistentMediaID(initial.id)
        func assertIdentity() {
            XCTAssertEqual(center.nowPlayingInfo?[MPNowPlayingInfoPropertyExternalContentIdentifier] as? String, initial.id.uuidString)
            XCTAssertEqual((center.nowPlayingInfo?[MPMediaItemPropertyPersistentID] as? NSNumber)?.uint64Value, persistent)
        }
        assertIdentity()
        let renamed = TrackMetadata(title: "Corrected", artist: "New artist", albumArtist: nil, album: nil)
        player.refreshCatalogMetadata([withArtwork("original", metadata: renamed)])
        XCTAssertEqual(center.nowPlayingInfo?[MPMediaItemPropertyTitle] as? String, "Corrected")
        XCTAssertEqual(center.nowPlayingInfo?[MPMediaItemPropertyArtist] as? String, "New artist")
        XCTAssertNil(center.nowPlayingInfo?[MPMediaItemPropertyAlbumTitle])
        XCTAssertTrue(artwork() === published, "Same artwork survives a catalog metadata correction")
        assertIdentity()

        player.refreshCatalogMetadata([withArtwork("missing")])
        assertIdentity()
        XCTAssertEqual(artwork()?.bounds.width, 32, "A previous cover must not remain while the new cover loads")
        try writeImage("missing", side: 48)
        // A rescan can repair an evicted thumbnail without changing its metadata.
        try await wait {
            player.refreshCatalogMetadata([withArtwork("missing")])
            return artwork()?.bounds.width == 48
        }

        player.refreshCatalogMetadata([withArtwork("original")])
        player.refreshCatalogMetadata([withArtwork(nil)])
        XCTAssertEqual(artwork()?.bounds.width, 32)
        assertIdentity()
        player.resume()
        XCTAssertEqual(player.phase, .failed)
        XCTAssertNil(center.nowPlayingInfo)
    }

    @MainActor
    func testRestoreUsesSavedOrderAndDoesNotOpenAudio() async throws {
        let store = try tempStore()
        let tracks = try [track("Previous"), track("Current"), track("Removed"), track("Next")]
        try seed(store, ids: tracks.map(\.id), currentID: tracks[1].id, position: 7, repeatMode: .all)
        let probe = ResolverProbe()
        let player = Player(snapshotStore: store)
        player.configure { _ in try await probe.open() }
        player.restoreCheckpoint(tracks: [tracks[3], tracks[1], tracks[0]])
        XCTAssertEqual(try store.load()?.queue.ids, [tracks[0].id, tracks[1].id, tracks[3].id],
                       "Persist pruning immediately so deleted songs cannot return on the next launch")

        XCTAssertEqual(player.current?.id, tracks[1].id)
        XCTAssertEqual(player.upcoming.map(\.id), [tracks[3].id])
        XCTAssertEqual(player.position, 7)
        XCTAssertEqual(player.phase, .paused)
        XCTAssertEqual(player.mode, .sequential)
        let untouched = await probe.calls
        XCTAssertEqual(untouched, 0)

        player.resume()
        try await wait { player.phase == .failed }
        let attempted = await probe.calls
        XCTAssertEqual(attempted, 1)
        XCTAssertEqual(player.current?.id, tracks[1].id)
        XCTAssertEqual(player.position, 7)
        XCTAssertEqual(try store.load()?.position, 7)
        XCTAssertEqual(player.upcoming.map(\.id), [tracks[3].id])
    }

    @MainActor
    func testRescanRefreshesRestoredDurationWithoutOpeningAudio() async throws {
        let old = try track("Current", duration: 20)
        let next = try track("Next")
        let corrected = Track(id: old.id, rootID: old.rootID, path: old.path, metadata: old.metadata, duration: 10)
        for (savedPosition, expectedPosition) in [(6.0, 6.0), (11.5, 0.0)] {
            let store = try tempStore()
            try seed(store, ids: [old.id, next.id], currentID: old.id, position: savedPosition, repeatMode: .off)
            let probe = ResolverProbe()
            let player = Player(snapshotStore: store)
            player.configure { _ in try await probe.open() }
            player.restoreCheckpoint(tracks: [old, next])

            player.refreshCatalogMetadata([corrected])

            XCTAssertEqual(player.phase, .paused)
            XCTAssertEqual(player.duration, 10)
            XCTAssertEqual(player.position, expectedPosition)
            XCTAssertEqual(try store.load()?.position, expectedPosition)
            XCTAssertEqual(player.upcoming.map(\.id), [next.id])
            let calls = await probe.calls
            XCTAssertEqual(calls, 0)
        }
    }

    @MainActor
    func testRestoreReconcilesPositionWithAlreadyCorrectedDuration() throws {
        let song = try track("Current", duration: 10)
        for (ended, expectedPosition) in [(false, 0.0), (true, 10.0)] {
            let store = try tempStore()
            try seed(store, ids: [song.id], currentID: song.id, position: 11.5, repeatMode: .off, ended: ended)
            let player = Player(snapshotStore: store)
            player.restoreCheckpoint(tracks: [song])
            XCTAssertEqual(player.phase, ended ? .ended : .paused)
            XCTAssertEqual(player.duration, 10)
            XCTAssertEqual(player.position, expectedPosition)
            XCTAssertEqual(try store.load()?.position, expectedPosition)
        }
    }

    @MainActor
    func testRescanDoesNotReplaceMeasuredDurationOfOpenAudio() async throws {
        let store = try tempStore()
        let audio = try fixture(store, "rescan-open-audio", seconds: 12)
        let old = try track("Current", duration: 20)
        let corrected = Track(id: old.id, rootID: old.rootID, path: old.path, metadata: old.metadata, duration: 10)
        let player = Player(snapshotStore: store)
        player.volume = 0
        player.configure { _ in PlayableResource(url: audio, retaining: audio) }
        defer { player.pause() }
        player.play(old, in: [old])
        try await wait { player.phase == .playing }
        player.pause()
        player.refreshCatalogMetadata([corrected])
        XCTAssertEqual(player.current?.duration, 10)
        XCTAssertEqual(player.duration, 12, accuracy: 0.05)
        XCTAssertEqual(player.phase, .paused)
    }

    @MainActor
    func testMissingCurrentRetainsOnlyTheUnplayedTail() async throws {
        let store = try tempStore()
        let tracks = try [track("History"), track("Deleted current"), track("Upcoming")]
        try seed(store, ids: tracks.map(\.id), currentID: tracks[1].id, position: 4, repeatMode: .off)
        let player = Player(snapshotStore: store)
        player.restoreCheckpoint(tracks: [tracks[0], tracks[2]])
        let persisted = try XCTUnwrap(store.load())
        XCTAssertFalse(persisted.queue.ids.contains(tracks[1].id))
        XCTAssertEqual(persisted.position, 0)
        XCTAssertNil(player.current)
        XCTAssertEqual(player.upcoming.map(\.id), [tracks[2].id])
        XCTAssertEqual(player.position, 0)
        XCTAssertTrue(player.canGoNext)
        player.removeUpcoming(tracks[2].id)
        let reopened = Player(snapshotStore: store)
        reopened.restoreCheckpoint(tracks: tracks)
        XCTAssertFalse(reopened.hasContext)
    }

    @MainActor
    func testBadAndNewerSnapshotsDoNotBlockStartupOrGetOverwrittenOnExit() async throws {
        let store = try tempStore()
        let song = try track("Available")
        try seed(store, ids: [song.id], currentID: song.id, position: 6, repeatMode: .one)
        let encoded = try Data(contentsOf: store.url)
        var newer = try XCTUnwrap(JSONSerialization.jsonObject(with: encoded) as? [String: Any])
        newer["version"] = 99
        for data in [Data("{truncated".utf8), try JSONSerialization.data(withJSONObject: newer)] {
            try data.write(to: store.url, options: .atomic)
            let player = Player(snapshotStore: store)
            player.restoreCheckpoint(tracks: [song])
            XCTAssertEqual(player.phase, .idle)
            XCTAssertFalse(player.hasContext)
            player.checkpoint()
            XCTAssertEqual(try Data(contentsOf: store.url), data)
        }
    }

    @MainActor
    func testEndedSnapshotKeepsEndedState() async throws {
        let store = try tempStore()
        let song = try track("Ended")
        try seed(store, ids: [song.id], currentID: song.id, position: song.duration, repeatMode: .off, ended: true)
        let player = Player(snapshotStore: store)
        player.restoreCheckpoint(tracks: [song])
        XCTAssertEqual(player.phase, .ended)
        XCTAssertEqual(player.position, song.duration)
    }

    @MainActor
    func testResumeSeeksBeforePlaybackAndQueueEditsSurviveRelaunch() async throws {
        let store = try tempStore()
        let audio = store.url.deletingLastPathComponent().appendingPathComponent("fixture.wav")
        try writeSilentWAV(to: audio, seconds: 12)
        let songs = try [track("Start", duration: 12), track("Remove"), track("Keep")]
        try seed(store, ids: songs.map(\.id), currentID: songs[0].id, position: 6, repeatMode: .off)
        let player = Player(snapshotStore: store)
        player.configure { _ in PlayableResource(url: audio, retaining: audio) }
        player.restoreCheckpoint(tracks: songs)
        player.removeUpcoming(songs[1].id)
        player.resume()
        try await wait { player.phase != .loading }
        XCTAssertEqual(player.phase, .playing)
        player.pause()
        XCTAssertEqual(player.position, 6, accuracy: 0.4)
        let reopened = Player(snapshotStore: store)
        reopened.restoreCheckpoint(tracks: songs)
        XCTAssertEqual(reopened.phase, .paused)
        XCTAssertEqual(reopened.position, 6, accuracy: 0.4)
        XCTAssertEqual(reopened.upcoming.map(\.id), [songs[2].id])
    }

    @MainActor
    func testLyricSeekResumesPlaybackFromTheSelectedTimestamp() async throws {
        let store = try tempStore()
        let audio = store.url.deletingLastPathComponent().appendingPathComponent("lyric-seek-fixture.wav")
        try writeSilentWAV(to: audio, seconds: 12)
        let song = try track("Lyric Seek", duration: 12)
        let player = Player(snapshotStore: store)
        player.configure { _ in PlayableResource(url: audio, retaining: audio) }
        defer { player.pause() }

        player.play(song, in: [song])
        try await wait { player.phase == .playing && player.seekingAvailable }
        player.pause()
        player.seekAndResume(7)

        try await wait { player.phase == .playing && player.position >= 6.8 }
        XCTAssertEqual(player.position, 7, accuracy: 0.5)
    }

    @MainActor
    func testSeekingKeepsPlaybackIntentForPlayingAndPausedAudio() async throws {
        let store = try tempStore()
        let audio = store.url.deletingLastPathComponent().appendingPathComponent("seek-fixture.wav")
        try writeSilentWAV(to: audio, seconds: 12)
        let song = try track("Seek", duration: 12)
        try seed(store, ids: [song.id], currentID: song.id, position: 1, repeatMode: .off)
        let player = Player(snapshotStore: store)
        player.configure { _ in PlayableResource(url: audio, retaining: audio) }
        player.restoreCheckpoint(tracks: [song])
        player.resume()
        defer { player.pause() }
        try await wait { player.phase != .loading }
        XCTAssertEqual(player.phase, .playing)
        XCTAssertTrue(player.seekingAvailable)

        player.seek(7)
        try await Task.sleep(for: .milliseconds(200))
        XCTAssertEqual(player.phase, .playing)
        player.pause()
        XCTAssertEqual(player.position, 7, accuracy: 0.5)

        player.seek(3)
        try await Task.sleep(for: .milliseconds(200))
        XCTAssertEqual(player.phase, .paused)
        player.pause()
        XCTAssertEqual(player.position, 3, accuracy: 0.1)
    }

    @MainActor
    func testReplacedFileWithShorterDurationRestartsAtZero() async throws {
        let store = try tempStore()
        let audio = store.url.deletingLastPathComponent().appendingPathComponent("short.wav")
        try writeSilentWAV(to: audio, seconds: 2)
        let song = try track("Replaced", duration: 12)
        try seed(store, ids: [song.id], currentID: song.id, position: 6, repeatMode: .off)
        let player = Player(snapshotStore: store)
        player.configure { _ in PlayableResource(url: audio, retaining: audio) }
        player.restoreCheckpoint(tracks: [song])
        player.resume()
        player.pause()
        try await wait { player.phase != .loading }
        XCTAssertEqual(player.phase, .paused)
        XCTAssertEqual(player.duration, 2, accuracy: 0.01)
        XCTAssertEqual(player.position, 0, accuracy: 0.01)
        XCTAssertEqual(try store.load()?.position, 0)
    }

    @MainActor
    func testPlayAllReplacesAlbumQueueAndAdvancesInListOrderAcrossAlbums() async throws {
        let store = try tempStore()
        let first = try track("Zebra", duration: 1, album: "Live")
        let next = try track("Apple", album: "Studio")
        let last = try track("Middle", album: "Live")
        let short = try fixture(store, "library-start", seconds: 1)
        let audio = try fixture(store, "library-queue")
        let player = Player(snapshotStore: store)
        player.configure { track in
            let file = track.id == first.id ? short : audio
            return PlayableResource(url: file, retaining: file)
        }
        player.play(first, in: [first, last])
        XCTAssertEqual(player.upcoming.map(\.id), [last.id])

        player.playAll([first, next, last])
        XCTAssertEqual(player.current?.id, first.id)
        XCTAssertEqual(player.upcoming.map(\.id), [next.id, last.id])
        try await wait { player.current?.id == next.id && player.phase == .playing }
        XCTAssertEqual(player.upcoming.map(\.id), [last.id])
        player.next()
        try await wait { player.current?.id == last.id && player.phase == .playing }
        XCTAssertTrue(player.upcoming.isEmpty)
        player.pause()
    }

    @MainActor
    func testNextSelectsTheFirstRemainingTrackWithoutSkipping() async throws {
        let store = try tempStore()
        let songs = try [track("Deleted"), track("First remaining"), track("Second remaining")]
        try seed(store, ids: songs.map(\.id), currentID: songs[0].id, position: 2, repeatMode: .off)
        let player = Player(snapshotStore: store)
        let audio = try fixture(store, "remain")
        player.configure { _ in PlayableResource(url: audio, retaining: audio) }
        player.restoreCheckpoint(tracks: Array(songs.dropFirst()))
        player.next()
        try await wait { player.phase != .loading }
        XCTAssertEqual(player.current?.id, songs[1].id)
        XCTAssertEqual(player.upcoming.map(\.id), [songs[2].id])
        player.removeTracks(Set(songs.map(\.id)))
        let reopened = Player(snapshotStore: store)
        reopened.restoreCheckpoint(tracks: songs)
        XCTAssertFalse(reopened.hasContext)
    }

    @MainActor
    func testPreviousTrackCommandSkipsRestartRuleAndFollowsActualHistory() async throws {
        let store = try tempStore()
        let songs = try [track("First"), track("Skipped"), track("Current")]
        var queue = PlaybackQueue(ids: songs.map(\.id))
        XCTAssertTrue(queue.jump(to: songs[2].id))
        try store.save(.init(queue: queue, position: 6, repeatMode: .one))
        let audio = try fixture(store, "previous-track")
        let player = Player(snapshotStore: store)
        player.volume = 0
        player.configure { _ in PlayableResource(url: audio, retaining: audio) }
        defer { player.pause() }
        player.restoreCheckpoint(tracks: songs)
        player.resume()
        try await wait { player.phase == .playing && player.seekingAvailable }

        player.previous()
        try await wait { ((try? store.load()?.position) ?? 99) < 1 }
        XCTAssertEqual(player.current?.id, songs[2].id)
        player.seek(6)
        try await wait { ((try? store.load()?.position) ?? 0) >= 5.9 }
        player.selectPreviousTrack()
        try await wait { player.phase == .playing && player.current?.id == songs[0].id }
        XCTAssertEqual(player.upcoming.map(\.id), [songs[2].id])

        player.pause()
        player.seek(5)
        try await wait { (try? store.load()?.position) == 5 }
        player.selectPreviousTrack()
        XCTAssertEqual(player.position, 5, "An empty history must not rewind the current song")
        player.next()
        try await wait { player.phase == .paused && player.current?.id == songs[2].id }
        player.seek(6)
        player.selectPreviousTrack()
        try await wait { player.phase == .paused && player.current?.id == songs[0].id }
    }

    @MainActor
    func testBluetoothLyricsUseTheArtistFieldAndRestoreMetadata() async throws {
        let store = try tempStore()
        let audio = try fixture(store, "bluetooth-lyrics")
        let songs = try [track("Original", album: "Album", artist: "Singer"), track("Plain text")]
        @MainActor final class Route { var latency: Double? = 0.3 }
        let route = Route()
        let artworkCalls = ArtworkResolverProbe()
        let cover = store.url.deletingLastPathComponent().appendingPathComponent("car-cover.png")
        let context = try XCTUnwrap(CGContext(data: nil, width: 64, height: 64, bitsPerComponent: 8,
                                              bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                              bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.setFillColor(red: 0.3, green: 0.5, blue: 0.8, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: 64, height: 64))
        let bitmap = try XCTUnwrap(context.makeImage())
        let png = try XCTUnwrap(CGImageDestinationCreateWithURL(cover as CFURL, "public.png" as CFString, 1, nil))
        CGImageDestinationAddImage(png, bitmap, nil)
        XCTAssertTrue(CGImageDestinationFinalize(png))
        let player = Player(snapshotStore: store, artworkURL: { track in
            artworkCalls.record()
            return track.id == songs[0].id ? cover : nil
        }, bluetoothOutputLatency: { route.latency })
        player.volume = 0
        player.configure { _ in PlayableResource(url: audio, retaining: audio) }
        player.connectSystemControls()
        defer { player.removeTracks(Set(songs.map(\.id))) }
        func title() -> String? {
            MPNowPlayingInfoCenter.default().nowPlayingInfo?[MPMediaItemPropertyTitle] as? String
        }
        func artist() -> String? {
            MPNowPlayingInfoCenter.default().nowPlayingInfo?[MPMediaItemPropertyArtist] as? String
        }
        func artwork() -> MPMediaItemArtwork? {
            MPNowPlayingInfoCenter.default().nowPlayingInfo?[MPMediaItemPropertyArtwork] as? MPMediaItemArtwork
        }
        func identity() -> (String?, UInt64?) {
            let info = MPNowPlayingInfoCenter.default().nowPlayingInfo
            return (info?[MPNowPlayingInfoPropertyExternalContentIdentifier] as? String,
                    (info?[MPMediaItemPropertyPersistentID] as? NSNumber)?.uint64Value)
        }
        let lyrics = LyricsDocument.parse("[00:00]First line\n[00:00]Translation\n[00:01]Next line\n[00:03]\n[00:06]Second line")
        var requests: [UUID] = []
        func configure(_ enabled: Bool) {
            player.configureBluetoothLyrics(enabled: enabled) { track in
                requests.append(track.id)
                return track.id == songs[0].id ? lyrics : .parse("No timestamps")
            }
            if enabled { player.setBluetoothLyricsDisplay(usesTitle: false, delays: [:]) { [$0] } }
        }

        player.playAll(songs)
        XCTAssertNil(title(), "Wait for the first Bluetooth cover read before publishing the new track")
        try await wait { player.phase == .playing && player.seekingAvailable }
        try await wait { artwork()?.bounds.width == 64 }
        XCTAssertEqual(title(), "Original")
        XCTAssertEqual(artist(), "Singer")
        let initialArtwork = try XCTUnwrap(artwork())
        let firstIdentity = identity()
        XCTAssertEqual(firstIdentity.0, songs[0].id.uuidString)
        XCTAssertEqual(firstIdentity.1, Player.persistentMediaID(songs[0].id))
        XCTAssertNotEqual(firstIdentity.1, 0)
        func assertSameTrack() {
            XCTAssertTrue(artwork() === initialArtwork)
            XCTAssertEqual(identity().0, firstIdentity.0)
            XCTAssertEqual(identity().1, firstIdentity.1)
        }
        route.latency = nil
        configure(true)
        XCTAssertEqual(title(), "Original")
        XCTAssertEqual(artist(), "Singer")
        XCTAssertTrue(requests.isEmpty)
        route.latency = 0
        player.refreshBluetoothOutput()
        try await wait { artist() == "First line" }
        assertSameTrack()
        let callsBeforeCue = artworkCalls.count
        try await wait { artist() == "Next line" }
        assertSameTrack()
        XCTAssertEqual(artworkCalls.count, callsBeforeCue, "Lyric-only updates must not resolve or reload artwork")
        XCTAssertEqual(title(), "Original")
        XCTAssertEqual(MPNowPlayingInfoCenter.default().nowPlayingInfo?[MPMediaItemPropertyAlbumTitle] as? String, "Album")
        player.seek(4)
        try await wait { artist() == "Singer" }
        player.seek(7)
        try await wait { artist() == "Second line" }
        player.setBluetoothLyricsDisplay(usesTitle: true, delays: [:]) { [$0] }
        XCTAssertEqual(title(), "Second line")
        XCTAssertEqual(artist(), "Singer")
        assertSameTrack()
        player.setBluetoothLyricsDisplay(usesTitle: false, delays: [songs[0].id: .milliseconds(2500)]) { [$0] }
        XCTAssertEqual(title(), "Original")
        XCTAssertEqual(artist(), "Singer")
        XCTAssertGreaterThanOrEqual(player.position, 6.9)
        player.setBluetoothLyricsDisplay(usesTitle: false, delays: [:]) { [$0] }
        XCTAssertEqual(artist(), "Second line")
        XCTAssertEqual(requests, [songs[0].id])
        XCTAssertEqual(player.current?.metadata.title, "Original")
        XCTAssertEqual(player.current?.metadata.artist, "Singer")
        player.pause()
        XCTAssertEqual(artist(), "Singer")
        assertSameTrack()
        XCTAssertEqual(MPNowPlayingInfoCenter.default().nowPlayingInfo?[MPNowPlayingInfoPropertyPlaybackRate] as? Double, 0)
        player.resume()
        XCTAssertEqual(artist(), "Second line")
        XCTAssertEqual(requests, [songs[0].id])
        assertSameTrack()
        XCTAssertEqual(MPNowPlayingInfoCenter.default().nowPlayingInfo?[MPNowPlayingInfoPropertyPlaybackRate] as? Double, 1)
        route.latency = nil
        player.refreshBluetoothOutput()
        XCTAssertEqual(artist(), "Singer")
        assertSameTrack()
        route.latency = 0.3
        player.refreshBluetoothOutput()
        try await wait { artist() == "Second line" }
        configure(false)
        XCTAssertEqual(artist(), "Singer")
        assertSameTrack()
        configure(true)
        try await wait { artist() == "Second line" }
        player.next()
        try await wait { player.phase == .playing && requests.last == songs[1].id }
        XCTAssertEqual(title(), "Plain text")
        XCTAssertNil(artist())
        XCTAssertNil(artwork(), "Previous artwork cannot leak into the next song")
        XCTAssertEqual(identity().0, songs[1].id.uuidString)
        XCTAssertEqual(identity().1, Player.persistentMediaID(songs[1].id))
        XCTAssertNotEqual(identity().1, firstIdentity.1)
    }

    @MainActor
    func testNowPlayingPersistentIDIsStableForKnownUUID() throws {
        let uuid = try XCTUnwrap(UUID(uuidString: "00112233-4455-6677-8899-AABBCCDDEEFF"))
        let other = try XCTUnwrap(UUID(uuidString: "00112233-4455-6677-8899-AABBCCDDEEFE"))
        XCTAssertEqual(Player.persistentMediaID(uuid), 0x52a39b8a741b3ef5)
        XCTAssertNotEqual(Player.persistentMediaID(uuid), Player.persistentMediaID(other))
    }

    @MainActor
    func testNowPlayingLyricPublishesOnlyActiveTrackWithLargeQueue() async throws {
        let store = try tempStore()
        let active = try track("Active", artist: "Singer")
        let collection = [active] + (0..<4000).map { index in
            Track(rootID: active.rootID, path: active.path, metadata: .init(title: "Other \(index)", artist: nil, albumArtist: nil, album: nil), duration: 20)
        }
        let audio = try fixture(store, "large-queue")
        let artworkCalls = ArtworkResolverProbe()
        let player = Player(snapshotStore: store, artworkURL: { _ in artworkCalls.record(); return nil },
                            bluetoothOutputLatency: { 0 })
        player.volume = 0
        player.configure { _ in PlayableResource(url: audio, retaining: audio) }
        player.connectSystemControls()
        var requested: [UUID] = []
        player.configureBluetoothLyrics(enabled: true) { track in
            requested.append(track.id)
            return LyricsDocument.parse("[00:00]First\n[00:01]Next")
        }
        defer { player.removeTracks(Set(collection.map(\.id))) }
        player.playAll(collection)
        func title() -> String? {
            MPNowPlayingInfoCenter.default().nowPlayingInfo?[MPMediaItemPropertyTitle] as? String
        }
        try await wait { player.phase == .playing && player.seekingAvailable && title() == "First" }
        let count = artworkCalls.count
        try await wait { title() == "Next" }
        XCTAssertEqual(artworkCalls.count, count)
        XCTAssertEqual(MPNowPlayingInfoCenter.default().nowPlayingInfo?[MPMediaItemPropertyArtist] as? String, "Singer")
        player.pause()
        XCTAssertEqual(title(), "Active")
        player.resume()
        XCTAssertEqual(title(), "Next", "Resume should publish the active cue without a transient title")
        XCTAssertEqual(requested, [active.id])
        XCTAssertEqual(player.upcoming.count, 4000)
        XCTAssertEqual(player.current?.id, active.id)
    }

    @MainActor
    func testBluetoothDelayIsPerSongAndNeverAddsManualAndAutomaticOffsets() async throws {
        let first = try track("First")
        let second = try track("Second")
        let document = LyricsDocument.parse("[offset:100]\n[00:00.10]Start\n[00:02.10]Next\n[00:04.10]")
        let lyrics = BluetoothLyrics { _ in document }
        var loads = 0
        func update(_ song: Track, latency: Double) {
            lyrics.update(track: song, outputLatency: latency) { loads += 1 }
        }
        lyrics.setDisplay(usesTitle: false, delays: [first.id: .automatic]) { [$0] }
        update(first, latency: 0.5)
        try await wait { loads == 1 }
        XCTAssertNil(lyrics.line(at: 0.49))
        XCTAssertEqual(lyrics.line(at: 0.5), "Start")
        XCTAssertEqual(lyrics.line(at: 2.49), "Start")
        XCTAssertEqual(lyrics.line(at: 2.5), "Next")
        XCTAssertNil(lyrics.line(at: 4.5))
        update(first, latency: 0.8)
        XCTAssertEqual(lyrics.line(at: 2.6), "Start")
        update(first, latency: .nan)
        XCTAssertEqual(lyrics.line(at: 2), "Next")
        lyrics.setDisplay(usesTitle: false, delays: [first.id: .milliseconds(300)]) { [$0] }
        update(first, latency: 0.8)
        XCTAssertEqual(lyrics.line(at: 2.2), "Start")
        XCTAssertEqual(lyrics.line(at: 2.4), "Next")
        XCTAssertEqual(loads, 1)
        update(second, latency: 0.8)
        try await wait { loads == 2 }
        XCTAssertEqual(lyrics.line(at: 0), "Start")
        XCTAssertEqual(lyrics.line(at: 2), "Next")
        XCTAssertEqual(document.cues.map(\.milliseconds), [0, 2000, 4000])
    }

    @MainActor
    func testBluetoothSegmentsStayInTheirCueAcrossSeeksAndGaps() async throws {
        let song = try track("Segments")
        let lyrics = BluetoothLyrics { _ in
            .parse("[00:01]A B\n[00:01]Translation\n[00:05]\n[00:07]C D\n[00:08]E F")
        }
        var splits = 0
        lyrics.setDisplay(usesTitle: false, delays: [:]) { line in
            splits += 1
            return line.components(separatedBy: " ")
        }
        lyrics.update(track: song) {}
        try await wait { lyrics.hasTimedLyrics }
        XCTAssertNil(lyrics.line(at: 0))
        XCTAssertEqual(lyrics.line(at: 1), "A")
        XCTAssertEqual(lyrics.line(at: 3), "B")
        XCTAssertEqual(lyrics.line(at: 2), "A")
        XCTAssertEqual(splits, 1)
        XCTAssertNil(lyrics.line(at: 5))
        XCTAssertEqual(lyrics.line(at: 7.5), "C D")
        XCTAssertEqual(lyrics.line(at: 8, duration: 12), "E")
        XCTAssertEqual(lyrics.line(at: 10, duration: 12), "F")
        XCTAssertEqual(lyrics.line(at: 12, duration: 60), "F")
        lyrics.setDisplay(usesTitle: false, delays: [:]) { [$0] }
        XCTAssertEqual(lyrics.line(at: 10, duration: 12), "E F")
    }

    @MainActor
    func testBluetoothLyricsIgnoreLateResultsAfterSkippingTracks() async throws {
        let first = try track("First")
        let second = try track("Second")
        var pending: CheckedContinuation<LyricsDocument?, Never>?
        var finished = false
        let lyrics = BluetoothLyrics { track in
            if track.id == first.id {
                let result = await withCheckedContinuation { pending = $0 }
                finished = true
                return result
            }
            return .parse("[00:00]New line")
        }
        var updates = 0
        lyrics.update(track: first) { updates += 1 }
        try await wait { pending != nil }
        lyrics.update(track: second) { updates += 1 }
        try await wait { lyrics.line(at: 0) == "New line" }
        pending?.resume(returning: .parse("[00:00]Old line"))
        try await wait { finished }
        XCTAssertEqual(updates, 1)
        XCTAssertEqual(lyrics.line(at: 0), "New line")
    }

    @MainActor
    func testPreviousResetsRestoredPositionWithoutOpeningAudio() async throws {
        let store = try tempStore()
        let songs = try [track("History"), track("Current")]
        try seed(store, ids: songs.map(\.id), currentID: songs[1].id, position: 6, repeatMode: .off)
        let player = Player(snapshotStore: store)
        let probe = ResolverProbe()
        player.configure { _ in try await probe.open() }
        player.restoreCheckpoint(tracks: songs)
        player.previous()
        XCTAssertEqual(player.current?.id, songs[1].id)
        XCTAssertEqual(player.position, 0)
        XCTAssertEqual(player.phase, .paused)
        XCTAssertEqual(try store.load()?.position, 0)
        let calls = await probe.calls
        XCTAssertEqual(calls, 0)
    }

    @MainActor
    func testExplicitRestartRecoversTheSameTrackFromZeroAfterFailedResume() async throws {
        let store = try tempStore()
        let audio = store.url.deletingLastPathComponent().appendingPathComponent("fixture.wav")
        try writeSilentWAV(to: audio, seconds: 12)
        let song = try track("Retry", duration: 12)
        try seed(store, ids: [song.id], currentID: song.id, position: 6, repeatMode: .off)
        let player = Player(snapshotStore: store)
        player.configure { _ in throw CocoaError(.fileReadNoSuchFile) }
        player.restoreCheckpoint(tracks: [song])
        player.resume()
        try await wait { player.phase == .failed }
        XCTAssertEqual(try store.load()?.position, 6)
        XCTAssertTrue(player.canRestartFromBeginning)

        player.configure { _ in PlayableResource(url: audio, retaining: audio) }
        player.restartFromBeginning()
        player.pause()
        try await wait { player.phase != .loading }
        XCTAssertEqual(player.phase, .paused)
        XCTAssertEqual(player.current?.id, song.id)
        XCTAssertEqual(player.position, 0, accuracy: 0.01)
        XCTAssertEqual(try store.load()?.position, 0)
    }

    @MainActor
    func testV1CheckpointPreservesPositionButDoesNotInventPlayedHistory() throws {
        let store = try tempStore()
        let songs = try [track("Never played"), track("Current"), track("Next")]
        let data = try JSONSerialization.data(withJSONObject: [
            "version": 1, "ids": songs.map { $0.id.uuidString }, "currentID": songs[1].id.uuidString,
            "position": 2.5, "repeatMode": "all", "ended": false,
        ])
        try data.write(to: store.url)
        let player = Player(snapshotStore: store)
        player.restoreCheckpoint(tracks: songs)
        XCTAssertEqual(player.phase, .paused)
        XCTAssertEqual(player.current?.id, songs[1].id)
        XCTAssertEqual(player.position, 2.5)
        XCTAssertEqual(player.mode, .sequential)
        XCTAssertEqual(player.upcoming.map(\.id), [songs[2].id])
        player.previous()
        XCTAssertEqual(player.current?.id, songs[1].id)
        XCTAssertEqual(player.position, 0)
    }

    @MainActor
    func testJumpHistorySurvivesRelaunchAndNextFollowsReplayPath() async throws {
        let store = try tempStore()
        let songs = try [track("A"), track("B"), track("C"), track("D")]
        let player = Player(snapshotStore: store)
        player.play(songs[0], in: songs)
        player.jump(to: songs[2].id)

        let reopened = Player(snapshotStore: store)
        let audio = try fixture(store, "history")
        reopened.configure { _ in PlayableResource(url: audio, retaining: audio) }
        reopened.restoreCheckpoint(tracks: songs)
        XCTAssertEqual(reopened.current?.id, songs[2].id)
        XCTAssertEqual(reopened.phase, .paused)
        reopened.previous()
        try await wait { reopened.phase != .loading }
        XCTAssertEqual(reopened.current?.id, songs[0].id)
        XCTAssertEqual(reopened.upcoming.map(\.id), [songs[2].id, songs[3].id])
        reopened.next()
        try await wait { reopened.phase != .loading }
        XCTAssertEqual(reopened.current?.id, songs[2].id)
        XCTAssertEqual(reopened.phase, .paused)
    }

    @MainActor
    func testShufflePlayAllAvoidsCurrentAndPickingAnotherRowKeepsTheRound() throws {
        let store = try tempStore()
        let songs = try (0..<8).map { try track("Song \($0)") }
        let player = Player(snapshotStore: store)
        player.playAll(songs)
        player.cyclePlaybackMode()
        player.cyclePlaybackMode()
        player.playAll(songs)
        let first = try XCTUnwrap(player.current)
        XCTAssertNotEqual(first.id, songs[0].id)
        let tail = player.upcoming
        XCTAssertEqual(Set(([first] + tail).map(\.id)), Set(songs.map(\.id)))
        let picked = tail[3]
        player.play(picked, in: songs)
        XCTAssertEqual(player.current?.id, picked.id)
        XCTAssertEqual(player.upcoming, tail.filter { $0.id != picked.id })
        XCTAssertEqual(try store.load()?.queue.history, [first.id])
        let restored = Player(snapshotStore: store)
        restored.restoreCheckpoint(tracks: songs)
        XCTAssertEqual(restored.upcoming, player.upcoming)
    }

    @MainActor
    func testLegacyShuffleDefersRecentSongsOnceAndRespectsManualOrderAndRewind() throws {
        let songs = try (0..<7).map { try track("Song \($0)") }
        var original = PlaybackQueue(ids: songs.map(\.id))
        original.setShuffle(true)
        let tail = original.upcoming
        var manual = original
        manual.enqueue(tail[0], at: .next)
        var rewound = original
        rewound.advance(mode: .off, automatic: true)
        _ = rewound.previous()
        for queue in [original, manual, rewound] {
            let store = try tempStore()
            let snapshot = PlaybackSnapshot(queue: queue, position: 9, repeatMode: .off)
            var json = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(snapshot)) as? [String: Any])
            var fields = try XCTUnwrap(json["queue"] as? [String: Any])
            fields.removeValue(forKey: "appliedRecentHistory")
            json["queue"] = fields
            try JSONSerialization.data(withJSONObject: json).write(to: store.url)

            let player = Player(snapshotStore: store)
            player.recentTrackIDs = { [tail[0], tail[2]] }
            player.restoreCheckpoint(tracks: songs)
            let expected = queue == original ? [tail[1], tail[3], tail[4], tail[5], tail[0], tail[2]] : tail
            XCTAssertEqual(player.upcoming.map(\.id), expected)
            XCTAssertEqual(player.current?.id, songs[0].id)
            XCTAssertEqual(player.position, 9)
            let reopened = Player(snapshotStore: store)
            reopened.recentTrackIDs = { [expected[0]] }
            reopened.restoreCheckpoint(tracks: songs)
            XCTAssertEqual(reopened.upcoming, player.upcoming)
        }
    }

    @MainActor
    func testShuffleHandoffAndModeSwitchDoNotReinsertHistory() throws {
        let store = try tempStore()
        let songs = try (0..<6).map { try track("Song \($0)") }
        let album = Array(songs.prefix(3))
        let player = Player(snapshotStore: store)
        player.configure { _ in throw CocoaError(.fileNoSuchFile) }
        player.playAll(album, allowsSongsHandoff: true)
        player.jump(to: songs[1].id)
        player.cyclePlaybackMode()
        player.cyclePlaybackMode()
        XCTAssertEqual(player.upcoming, [songs[2]])
        player.continueInSongs(songs)
        XCTAssertEqual(Set(player.upcoming.map(\.id)), Set(songs.dropFirst(2).map(\.id)))
        XCTAssertEqual(try store.load()?.queue.history, [songs[0].id])
    }

    @MainActor
    func testModeCyclePreservesPausedTrackAndPersistsExactlyOneMode() throws {
        let store = try tempStore()
        let songs = try [track("Previous"), track("Current"), track("Next"), track("Last")]
        let expectedTail = songs.suffix(2).map(\.id)
        try seed(store, ids: songs.map(\.id), currentID: songs[1].id, position: 5, repeatMode: .off)
        let player = Player(snapshotStore: store)
        player.restoreCheckpoint(tracks: songs)
        XCTAssertEqual(player.mode, .sequential)

        let modes: [PlaybackMode] = [.repeatOne, .shuffle, .sequential]
        for mode in modes {
            player.cyclePlaybackMode()
            XCTAssertEqual(player.mode, mode)
            XCTAssertEqual(player.current?.id, songs[1].id)
            XCTAssertEqual(player.position, 5)
            XCTAssertEqual(player.phase, .paused)
            if mode == .shuffle {
                XCTAssertEqual(Set(player.upcoming.map(\.id)), Set(songs.map(\.id)).subtracting([songs[1].id]))
                XCTAssertEqual(player.upcoming.count, 3)
            } else {
                XCTAssertEqual(player.upcoming.map(\.id), expectedTail)
            }

            let saved = try XCTUnwrap(store.load())
            XCTAssertEqual(saved.queue.isShuffled, mode == .shuffle)
            XCTAssertEqual(saved.repeatMode, mode == .repeatOne ? .one : .off)
            let reopened = Player(snapshotStore: store)
            reopened.restoreCheckpoint(tracks: songs)
            XCTAssertEqual(reopened.mode, mode)
            XCTAssertEqual(reopened.upcoming, player.upcoming)
        }
    }

    @MainActor
    func testLegacyCombinedModeRestoresShuffleWithoutRepeatingTheCurrentTrack() throws {
        let store = try tempStore()
        let songs = try [track("Current"), track("Second"), track("Third")]
        var queue = PlaybackQueue(ids: songs.map(\.id), start: songs[0].id)
        queue.setShuffle(true)
        try store.save(.init(queue: queue, position: 4, repeatMode: .one))

        let player = Player(snapshotStore: store)
        player.restoreCheckpoint(tracks: songs)
        XCTAssertEqual(player.mode, .shuffle)
        XCTAssertEqual(player.position, 4)
        XCTAssertEqual(player.phase, .paused)
        XCTAssertEqual(player.upcoming.map(\.id), queue.upcoming)
        player.checkpoint()
        XCTAssertEqual(try store.load()?.repeatMode, .off)
        XCTAssertEqual(try store.load()?.queue, queue)
    }

    @MainActor
    func testShuffledTailAndModeAreRestoredExactlyWithoutOpeningAudio() async throws {
        let store = try tempStore()
        let songs = try (0..<7).map { try track("Track \($0)") }
        try seed(store, ids: songs.map(\.id), currentID: songs[0].id, position: 0, repeatMode: .one)
        let player = Player(snapshotStore: store)
        let audio = try fixture(store, "shuffle")
        player.configure { _ in PlayableResource(url: audio, retaining: audio) }
        player.restoreCheckpoint(tracks: songs)
        player.cyclePlaybackMode()
        let first = try XCTUnwrap(player.upcoming.first)
        player.next()
        try await wait { player.phase != .loading }
        player.removeUpcoming(try XCTUnwrap(player.upcoming.last).id)
        let order = player.upcoming.map(\.id)
        let missing = try XCTUnwrap(order.first)
        let probe = CandidateProbe(resources: [songs[0].id: audio])
        let reopened = Player(snapshotStore: store)
        reopened.configure { try await probe.open($0.id) }
        reopened.restoreCheckpoint(tracks: songs.reversed().filter { $0.id != missing })
        XCTAssertEqual(reopened.mode, .shuffle)
        XCTAssertEqual(try store.load()?.repeatMode, .off)
        XCTAssertEqual(reopened.current?.id, first.id)
        XCTAssertEqual(reopened.upcoming.map(\.id), Array(order.dropFirst()))
        let untouched = await probe.attempts
        XCTAssertTrue(untouched.isEmpty)
        reopened.previous()
        try await wait { reopened.phase != .loading }
        XCTAssertEqual(reopened.current?.id, songs[0].id)
        XCTAssertEqual(reopened.upcoming.first?.id, first.id)
        XCTAssertEqual(reopened.phase, .paused)
        let calls = await probe.attempts
        XCTAssertEqual(calls, [songs[0].id])
    }

    func testProgressOnlyWritesAndInvalidationAcrossQueueRevisions() throws {
        let store = try tempStore()
        let queue = PlaybackQueue(ids: (0..<5000).map { _ in UUID() })
        let first = try store.save(.init(queue: queue, position: 2, repeatMode: .off))
        let original = try Data(contentsOf: store.url)
        let second = try store.save(.init(queue: queue, position: 19, repeatMode: .off), replacing: first)
        XCTAssertEqual(try Data(contentsOf: store.url), original)
        let progress = try Data(contentsOf: store.progressURL)
        XCTAssertLessThan(progress.count, 128)
        XCTAssertEqual(try store.load(), second)
        let third = try store.save(.init(queue: queue, position: 0, repeatMode: .one), replacing: second)
        try progress.write(to: store.progressURL)
        XCTAssertEqual(try store.load(), third)
        try Data("broken".utf8).write(to: store.progressURL)
        XCTAssertEqual(try store.load(), third)
        try FileManager.default.removeItem(at: store.progressURL)
        try FileManager.default.createDirectory(at: store.progressURL, withIntermediateDirectories: false)
        let fallback = try store.save(.init(queue: queue, position: 6, repeatMode: .one), replacing: third)
        XCTAssertEqual(try store.load(), fallback)
        XCTAssertEqual(try JSONDecoder().decode(PlaybackSnapshot.self, from: Data(contentsOf: store.url)).position, 6)
    }

    func testV2RejectsQueueWithInvalidFutureOrHistory() throws {
        let store = try tempStore()
        let a = UUID(), b = UUID(), outside = UUID()
        try seed(store, ids: [a, b], currentID: a, position: 2, repeatMode: .all)
        let encoded = try Data(contentsOf: store.url)
        let source = try XCTUnwrap(JSONSerialization.jsonObject(with: encoded) as? [String: Any])
        XCTAssertEqual(source["version"] as? Int, 2)
        let dictionary = try XCTUnwrap(source["queue"] as? [String: Any])
        for (key, invalid) in [("pending", [b.uuidString, b.uuidString]), ("pending", [a.uuidString]),
                               ("replay", [a.uuidString]),
                               ("history", [outside.uuidString]), ("history", [a.uuidString])] {
            var snapshot = source
            var queue = dictionary
            queue[key] = invalid
            snapshot["queue"] = queue
            try JSONSerialization.data(withJSONObject: snapshot).write(to: store.url)
            XCTAssertThrowsError(try store.load())
        }
    }

    func testSnapshotRejectsInvalidPositionOrInconsistentLegacyIDs() throws {
        let store = try tempStore()
        let id = UUID()
        let queue = PlaybackQueue(ids: [id], start: id)
        let good = PlaybackSnapshot(queue: queue, position: 6, repeatMode: .off)
        try store.save(good)
        for invalid in [
            PlaybackSnapshot(queue: queue, position: -.infinity, repeatMode: .off),
            .init(queue: queue, position: -1, repeatMode: .off),
            .init(queue: .init(), position: 6, repeatMode: .off),
            .init(queue: .init(), position: 0, repeatMode: .off, ended: true),
        ] {
            XCTAssertThrowsError(try store.save(invalid))
            XCTAssertEqual(try store.load(), good)
        }
        for (ids, current) in [([id, id], id), ([id], UUID())] {
            let data = try JSONSerialization.data(withJSONObject: [
                "version": 1, "ids": ids.map(\.uuidString), "currentID": current.uuidString,
                "position": 0, "repeatMode": "off", "ended": false,
            ])
            try data.write(to: store.url)
            XCTAssertThrowsError(try store.load())
        }
    }

    @MainActor
    func testNaturalAdvanceSkipsCorruptAudioWithoutRecordingItAsHistory() async throws {
        let store = try tempStore()
        let songs = try [track("Short", duration: 1), track("Corrupt"), track("Good")]
        let short = try fixture(store, "short", seconds: 1)
        let good = try fixture(store, "good")
        let corrupt = short.deletingLastPathComponent().appendingPathComponent("corrupt.wav")
        try Data("not audio".utf8).write(to: corrupt)
        let probe = CandidateProbe(resources: [songs[0].id: short, songs[1].id: corrupt, songs[2].id: good])
        let player = Player(snapshotStore: store)
        player.configure { try await probe.open($0.id) }
        player.play(songs[0], in: songs)
        try await wait { player.phase == .failed || (player.current?.id == songs[2].id && player.phase == .playing) }

        XCTAssertEqual(player.current?.id, songs[2].id)
        XCTAssertEqual(player.phase, .playing)
        XCTAssertEqual(player.skippedTrackCount, 1)
        XCTAssertFalse(player.exhaustedCandidates)
        XCTAssertEqual(try store.load()?.queue.history, [songs[0].id])
        XCTAssertEqual(try store.load()?.queue.ids, songs.map(\.id))
        let attempts = await probe.attempts
        XCTAssertEqual(attempts, songs.map(\.id))
        player.pause()
    }

    @MainActor
    func testSequentialExhaustionDoesNotWrapAndRetryCanRecover() async throws {
        let store = try tempStore()
        let songs = try [track("First"), track("Current"), track("Missing"), track("Last")]
        let good = try fixture(store, "restored")
        try seed(store, ids: songs.map(\.id), currentID: songs[1].id, position: 2, repeatMode: .all)
        let probe = CandidateProbe()
        let player = Player(snapshotStore: store)
        player.configure { try await probe.open($0.id) }
        player.restoreCheckpoint(tracks: songs)
        player.next()
        try await wait { player.phase == .failed }
        XCTAssertTrue(player.exhaustedCandidates)
        XCTAssertFalse(player.canRestartFromBeginning)
        let attempts = await probe.attempts
        XCTAssertEqual(attempts, [songs[2].id, songs[3].id])
        XCTAssertEqual(try store.load()?.queue.ids, songs.map(\.id))
        XCTAssertTrue(try XCTUnwrap(store.load()).queue.history.isEmpty)
        XCTAssertEqual(player.current?.id, songs[1].id)
        XCTAssertEqual(player.position, 2)

        await probe.restore(songs[3].id, with: good)
        player.resume()
        try await wait { player.phase != .loading }
        XCTAssertEqual(player.current?.id, songs[3].id)
        XCTAssertEqual(player.phase, .playing)
        XCTAssertEqual(player.skippedTrackCount, 1)
        XCTAssertFalse(player.exhaustedCandidates)
        player.pause()
    }

    @MainActor
    func testPreviousSkipsUnavailableHistoryAndRemainsPaused() async throws {
        let store = try tempStore()
        let songs = try [track("Playable prior"), track("Missing prior"), track("Current"), track("Pending")]
        var queue = PlaybackQueue(ids: songs.map(\.id))
        XCTAssertTrue(queue.jump(to: songs[1].id))
        XCTAssertTrue(queue.jump(to: songs[2].id))
        try store.save(.init(queue: queue, position: 0, repeatMode: .off))
        let good = try fixture(store, "prior")
        let probe = CandidateProbe(resources: [songs[0].id: good])
        let player = Player(snapshotStore: store)
        player.configure { try await probe.open($0.id) }
        player.restoreCheckpoint(tracks: songs)
        player.previous()
        try await wait { player.phase != .loading }
        let attempts = await probe.attempts
        XCTAssertEqual(attempts, [songs[1].id, songs[0].id])
        XCTAssertEqual(player.current?.id, songs[0].id)
        XCTAssertEqual(player.phase, .paused)
        XCTAssertEqual(player.position, 0)
        XCTAssertEqual(player.upcoming.map(\.id), [songs[2].id, songs[3].id])
        XCTAssertEqual(try store.load()?.queue.ids, songs.map(\.id))
    }

    @MainActor
    func testResumeAfterRemovingCurrentSelectsFirstPlayableRemainingTrack() async throws {
        let store = try tempStore()
        let songs = try [track("Removed current"), track("Missing next"), track("Playable next")]
        try seed(store, ids: songs.map(\.id), currentID: songs[0].id, position: 1, repeatMode: .one)
        let audio = try fixture(store, "leftover")
        let probe = CandidateProbe(resources: [songs[2].id: audio])
        let player = Player(snapshotStore: store)
        player.configure { try await probe.open($0.id) }
        player.restoreCheckpoint(tracks: songs)
        player.setSleepTimer(.deadline(.now.addingTimeInterval(60)))
        player.removeTracks([songs[0].id])
        XCTAssertNil(player.sleepTimer)
        player.resume()
        try await wait { player.phase != .loading }
        XCTAssertEqual(player.current?.id, songs[2].id)
        XCTAssertEqual(player.phase, .playing)
        XCTAssertEqual(try store.load()?.queue.history, [])
        player.pause()
    }

    @MainActor
    func testPausedNavigationInvalidatesSuspendedCandidateOnPauseRemovalOrNewTrack() async throws {
        let store = try tempStore()
        let songs = try [track("Anchor"), track("Slow candidate"), track("New track")]
        let audio = try fixture(store, "good")
        for action in ["pause", "remove", "select"] {
            try seed(store, ids: songs.map(\.id), currentID: songs[0].id, position: 2, repeatMode: .off)
            var resources = [songs[2].id: audio]
            if action != "select" { resources[songs[1].id] = audio }
            let probe = CandidateProbe(resources: resources, suspended: songs[1].id)
            let player = Player(snapshotStore: store)
            player.configure { try await probe.open($0.id) }
            player.restoreCheckpoint(tracks: songs)
            player.next()
            // A paused navigation must still resolve the media without playing it.
            let deadline = ContinuousClock.now + .seconds(2)
            while await !probe.isWaiting, ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(10)) }
            let isWaiting = await probe.isWaiting
            guard isWaiting else { return XCTFail("Did not start resolving the paused candidate") }
            XCTAssertEqual(player.current?.id, songs[0].id)
            XCTAssertEqual(try store.load()?.queue.current, songs[0].id)
            switch action {
            case "pause": player.pause()
            case "remove": player.removeUpcoming(songs[1].id)
            default: player.play(songs[2], in: songs)
            }
            await probe.releaseSuspended()
            try await wait { player.phase != .loading }
            try await Task.sleep(for: .milliseconds(80))
            XCTAssertEqual(player.current?.id, action == "select" ? songs[2].id : songs[0].id)
            XCTAssertEqual(player.phase, action == "select" ? .playing : .paused)
            XCTAssertEqual(try store.load()?.queue.current, player.current?.id)
            if action == "remove" { XCTAssertEqual(player.upcoming.map(\.id), [songs[2].id]) }
            if action != "select" { XCTAssertEqual(player.position, 2) }
            let attempts = await probe.attempts
            XCTAssertEqual(attempts, action == "select" ? [songs[1].id, songs[2].id] : [songs[1].id])
            player.pause()
        }
    }

    @MainActor
    func testNaturalRepeatOneStopsWhenReopenFailsButManualNextStillWorks() async throws {
        let store = try tempStore()
        let songs = try [track("Repeat", duration: 1), track("Next")]
        let short = try fixture(store, "one", seconds: 1)
        let next = try fixture(store, "next")
        let probe = CandidateProbe(resources: [songs[0].id: short, songs[1].id: next])
        let player = Player(snapshotStore: store)
        player.configure { try await probe.open($0.id) }
        player.cyclePlaybackMode()
        player.play(songs[0], in: songs)
        try await wait { player.phase == .playing }
        await probe.makeUnavailable(songs[0].id)
        try await wait { player.phase == .failed }
        let attempts = await probe.attempts
        XCTAssertEqual(attempts, [songs[0].id, songs[0].id])
        XCTAssertTrue(player.exhaustedCandidates)
        XCTAssertEqual(player.current?.id, songs[0].id)
        XCTAssertEqual(player.upcoming.map(\.id), [songs[1].id])
        player.next()
        try await wait { player.phase != .loading }
        XCTAssertEqual(player.current?.id, songs[1].id)
        XCTAssertEqual(player.phase, .playing)
        XCTAssertFalse(player.exhaustedCandidates)
        player.pause()
    }

    private func fixture(_ store: PlaybackSnapshotStore, _ name: String, seconds: UInt32 = 12) throws -> URL {
        let audio = store.url.deletingLastPathComponent().appendingPathComponent(name + ".wav")
        try writeSilentWAV(to: audio, seconds: seconds)
        return audio
    }

    private func seed(_ store: PlaybackSnapshotStore, ids: [UUID], currentID: UUID?, position: Double,
                      repeatMode: RepeatMode, ended: Bool = false) throws {
        let queue = try XCTUnwrap(PlaybackQueue(legacyIDs: ids, current: currentID))
        try store.save(.init(queue: queue, position: position, repeatMode: repeatMode, ended: ended))
    }

    @MainActor
    private func wait(_ finished: @MainActor () -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(5)
        while !finished(), ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(20)) }
        XCTAssertTrue(finished(), "Playback did not settle before the deadline")
    }

    private func track(_ title: String, duration: Double = 20, album: String? = nil, artist: String? = nil) throws -> Track {
        .init(rootID: UUID(), path: try XCTUnwrap(RelativeAudioPath("\(title).wav")),
              metadata: .init(title: title, artist: artist, albumArtist: nil, album: album), duration: duration)
    }

    private func tempStore() throws -> PlaybackSnapshotStore {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        addTeardownBlock { try FileManager.default.removeItem(at: directory) }
        return PlaybackSnapshotStore(url: directory.appendingPathComponent("PlaybackSnapshot.json"))
    }

    private func writeSilentWAV(to url: URL, seconds: UInt32) throws {
        let rate: UInt32 = 8_000
        let byteCount = rate * 2 * seconds
        var data = Data("RIFF".utf8)
        func append<T: FixedWidthInteger>(_ value: T) {
            var little = value.littleEndian
            withUnsafeBytes(of: &little) { data.append(contentsOf: $0) }
        }
        append(byteCount + 36)
        data.append(Data("WAVEfmt ".utf8))
        append(UInt32(16)); append(UInt16(1)); append(UInt16(1))
        append(rate); append(rate * 2); append(UInt16(2)); append(UInt16(16))
        data.append(Data("data".utf8))
        append(byteCount)
        data.append(Data(count: Int(byteCount)))
        try data.write(to: url)
    }
}

private actor ResolverProbe {
    private(set) var calls = 0
    func open() throws -> PlayableResource {
        calls += 1
        throw CocoaError(.fileReadNoSuchFile)
    }
}

private actor CandidateProbe {
    private var resources: [UUID: URL]
    private let suspended: UUID?
    private var gate: CheckedContinuation<Void, Never>?
    private(set) var attempts: [UUID] = []
    var isWaiting: Bool { gate != nil }

    init(resources: [UUID: URL] = [:], suspended: UUID? = nil) {
        self.resources = resources
        self.suspended = suspended
    }

    func open(_ id: UUID) async throws -> PlayableResource {
        attempts.append(id)
        if id == suspended { await withCheckedContinuation { gate = $0 } }
        guard let url = resources[id] else { throw CocoaError(.fileReadNoSuchFile) }
        return PlayableResource(url: url, retaining: url)
    }

    func restore(_ id: UUID, with url: URL) { resources[id] = url }
    func makeUnavailable(_ id: UUID) { resources[id] = nil }
    func releaseSuspended() { gate?.resume(); gate = nil }
}

extension PlaybackResumeTests {
    @MainActor
    func testRefreshTrackDisplayNamesWithoutReorderingOrOpeningPlayback() async throws {
        let store = try tempStore()
        let songs = try [track("Start"), track("Upcoming"), track("Last")]
        try seed(store, ids: songs.map(\.id), currentID: songs[0].id, position: 4, repeatMode: .one)
        let probe = ResolverProbe()
        let player = Player(snapshotStore: store)
        player.configure { _ in try await probe.open() }
        player.restoreCheckpoint(tracks: songs)
        let edits = songs.map { song in
            Track(id: song.id, rootID: song.rootID, path: song.path,
                  metadata: .init(title: "Edited \(song.metadata.title)", artist: "Artist", albumArtist: nil, album: nil),
                  duration: song.duration)
        }
        player.refreshCatalogMetadata(edits.reversed())
        XCTAssertEqual(player.current?.metadata.title, "Edited Start")
        XCTAssertEqual(player.upcoming.map(\.id), Array(songs.dropFirst().map(\.id)))
        XCTAssertEqual(player.upcoming.first?.metadata.title, "Edited Upcoming")
        XCTAssertEqual(player.position, 4)
        XCTAssertEqual(player.phase, .paused)
        XCTAssertEqual(player.mode, .repeatOne)
        let calls = await probe.calls
        XCTAssertEqual(calls, 0)
    }
}

extension PlaybackResumeTests {
    @MainActor
    func testRemovingLaterTrackDoesNotCancelPendingSwitchOrRestoreRemovedItems() async throws {
        let store = try tempStore()
        let audio = store.url.deletingLastPathComponent().appending(component: "audio.wav")
        try writeSilentWAV(to: audio, seconds: 12)
        let songs = try [track("A"), track("B"), track("C"), track("D")]
        let player = Player(snapshotStore: store)
        player.configure { song in
            if song.id == songs[1].id { try await Task.sleep(for: .milliseconds(180)) }
            return PlayableResource(url: audio, retaining: audio)
        }
        player.playAll(songs)
        try await wait { player.phase == .playing }
        player.next()
        XCTAssertEqual(player.phase, .loading)
        player.removeTracks([songs[2].id])
        XCTAssertEqual(player.phase, .loading)
        try await wait { player.phase != .loading }
        XCTAssertEqual(player.phase, .playing)
        XCTAssertEqual(player.current?.id, songs[1].id)
        XCTAssertEqual(player.upcoming.map(\.id), [songs[3].id])
        XCTAssertFalse(try XCTUnwrap(store.load()).queue.ids.contains(songs[2].id))
    }

}

extension PlaybackResumeTests {
    func testInterruptionCannotResumeOnChangedOutputOrAfterCancellation() {
        var state = InterruptionResume()
        let token = UUID()
        for allowed in [true, false] {
            state.begin(playing: true, generation: token, route: ["headset"])
            XCTAssertEqual(state.finish(allowed: allowed, generation: token, route: ["headset"]), allowed)
            XCTAssertFalse(state.finish(allowed: true, generation: token, route: ["headset"]))
        }
        state.begin(playing: true, generation: token, route: ["headset"])
        XCTAssertFalse(state.finish(allowed: true, generation: token, route: ["speaker"]))
        state.begin(playing: true, generation: token, route: ["headset"])
        state.cancel()
        XCTAssertFalse(state.finish(allowed: true, generation: token, route: ["headset"]))
        state.begin(playing: true, generation: token, route: ["headset"])
        XCTAssertFalse(state.finish(allowed: true, generation: UUID(), route: ["headset"]))
    }
}

extension PlaybackResumeTests {
    @MainActor
    func testPlayCountIsNotInflatedByPausingAndResuming() async throws {
        let store = try tempStore()
        let audio = try fixture(store, "counts")
        let songs = try [track("A"), track("B")]
        let player = Player(snapshotStore: store)
        player.volume = 0
        var counts: [UUID] = []
        player.onPlaybackStarted = { counts.append($0) }
        player.configure { _ in PlayableResource(url: audio, retaining: audio) }
        defer { player.pause() }
        player.playAll(songs)
        try await wait { player.phase == .playing }
        player.pause()
        player.resume()
        XCTAssertEqual(counts, [songs[0].id])
        player.next()
        try await wait { player.phase == .playing && player.current == songs[1] }
        XCTAssertEqual(counts, songs.map(\.id))
    }
}


/// The artwork resolver is Sendable; count exactly which state changes consult it.
private final class ArtworkResolverProbe: @unchecked Sendable {
    private let lock = NSLock()
    private var calls = 0
    func record() { lock.withLock { calls += 1 } }
    var count: Int { lock.withLock { calls } }
}
