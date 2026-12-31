import AVFoundation
import CoreGraphics
import Domain
import Foundation
import MediaPlayer
import Observation

public struct PlayableResource: Sendable {
    public let url: URL
    private let scope: any Sendable

    public init(url: URL, retaining scope: any Sendable) {
        self.url = url
        self.scope = scope
    }
}

public enum PlaybackPhase: Sendable { case idle, loading, playing, paused, ended, failed }

public enum PlaybackMode: Sendable { case sequential, repeatOne, shuffle }

public enum SleepTimer: Equatable, Sendable {
    case deadline(Date)
    case trackEnd
}

@Observable @MainActor
public final class Player {
    public typealias Resolver = @Sendable (Track) async throws -> PlayableResource
    public typealias ArtworkURLResolver = @Sendable (Track) -> URL?
    public private(set) var phase: PlaybackPhase = .idle
    public private(set) var position: Double = 0
    public private(set) var duration: Double = 0
    public private(set) var current: Track? {
        didSet { if oldValue?.id != current?.id { onTrackChange?() } }
    }
    @ObservationIgnored public var onTrackChange: (() -> Void)?
    public private(set) var upcoming: [Track] = []
    public private(set) var mode: PlaybackMode = .sequential
    private var repeatMode: RepeatMode { mode == .repeatOne ? .one : .off }
    public private(set) var seekingAvailable = false
    public private(set) var skippedTrackCount = 0
    public private(set) var sleepTimer: SleepTimer?
    @ObservationIgnored private var sleepTask: Task<Void, Never>?
    @ObservationIgnored public var onPlaybackStarted: ((UUID) -> Void)?
    @ObservationIgnored public var shuffleHints: () -> ShuffleHints = { .init() }
    @ObservationIgnored private var countedStart = false
    @ObservationIgnored private var interruption = InterruptionResume()
    @ObservationIgnored public var recentTrackIDs: () -> [UUID] = { [] }
    public var exhaustedCandidates: Bool { retryDirection != nil }
    public var volume: Double = 1 { didSet { engine.volume = Float(max(0, min(1, volume))) } }

    @ObservationIgnored private let engine = AVPlayer()
    private var queue = PlaybackQueue()
    private struct SongsHandoff {
        struct Request {
            var tracks: [Track]
            let unavailableSourceIDs: Set<UUID>
        }

        var checkpoint = PlaybackSnapshot.SongsHandoff()
        var request: Request?
    }

    @ObservationIgnored private var songsHandoff: SongsHandoff?
    @ObservationIgnored private var tracks: [UUID: Track] = [:]
    @ObservationIgnored private var resolver: Resolver?
    @ObservationIgnored private let artworkURL: ArtworkURLResolver
    @ObservationIgnored private let systemArtwork: SystemPlaybackArtwork
    @ObservationIgnored private let bluetoothOutputLatency: @MainActor () -> TimeInterval?
    @ObservationIgnored private var bluetoothLyrics: BluetoothLyrics?
    @ObservationIgnored private var publishedLyric: String?
    @ObservationIgnored private var nowPlayingTrackID: UUID?
    @ObservationIgnored private var nowPlayingMetadata: [String: Any] = [:]
    @ObservationIgnored private var opened: PlayableResource?
    @ObservationIgnored private var status: NSKeyValueObservation?
    @ObservationIgnored private var end: NSObjectProtocol?
    @ObservationIgnored private var failure: NSObjectProtocol?
    @ObservationIgnored private var clock: Any?
    @ObservationIgnored private var usesLyricClock = false
    @ObservationIgnored private var opening: Task<Void, Never>?
    @ObservationIgnored private var generation = UUID()
    @ObservationIgnored private var wantsSound = false
    private struct PendingNavigation {
        var cursor: PlaybackQueue.Navigation
        let direction: PlaybackQueue.Direction
        var skipped = 0
    }

    @ObservationIgnored private var navigation: PendingNavigation?
    private var retryDirection: PlaybackQueue.Direction?
    @ObservationIgnored private var seekRequest: UUID?
    @ObservationIgnored private let snapshotStore: PlaybackSnapshotStore
    @ObservationIgnored private var hasCheckpointContext = false
    @ObservationIgnored private var lastSaved: PlaybackSnapshot?
    @ObservationIgnored private var lastCheckpoint: ContinuousClock.Instant?
    @ObservationIgnored private var remoteTargets: [(MPRemoteCommand, Any)] = []
    @ObservationIgnored private var sessionObservers: [NSObjectProtocol] = []

    public convenience init(artworkURL: @escaping ArtworkURLResolver = { _ in nil },
                            fallbackArtwork: @escaping @MainActor () -> CGImage? = { nil }) {
        self.init(snapshotStore: .local, artworkURL: artworkURL, fallbackArtwork: fallbackArtwork)
    }

    init(snapshotStore: PlaybackSnapshotStore, artworkURL: @escaping ArtworkURLResolver = { _ in nil },
         bluetoothOutputLatency: @escaping @MainActor () -> TimeInterval? = { BluetoothLyrics.currentOutputLatency },
         fallbackArtwork: @escaping @MainActor () -> CGImage? = { nil }) {
        self.snapshotStore = snapshotStore
        self.artworkURL = artworkURL
        self.bluetoothOutputLatency = bluetoothOutputLatency
        systemArtwork = SystemPlaybackArtwork(fallback: fallbackArtwork)
    }

    /// Reconcile the saved queue against the first successfully loaded library without opening audio.
    public func restoreCheckpoint(tracks libraryTracks: [Track]) {
        guard !hasCheckpointContext, let saved = try? snapshotStore.load() else { return }
        let available = Dictionary(libraryTracks.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        var restored = saved.queue
        restored.removeTracks(Set(restored.ids.filter { available[$0] == nil }))
        restored.updateLegacyShuffle(recent: recentTrackIDs())
        queue = restored
        current = restored.current.flatMap { available[$0] }
        tracks = Dictionary(uniqueKeysWithValues: restored.ids.compactMap { id in available[id].map { (id, $0) } })
        updateUpcoming()
        // Prefer the actual shuffled order in legacy combinations. Former list repeat
        // otherwise becomes sequential, without changing the current track or position.
        mode = restored.isShuffled ? .shuffle : (saved.repeatMode == .one ? .repeatOne : .sequential)
        if let current {
            songsHandoff = saved.songsHandoff.map { SongsHandoff(checkpoint: $0) }
            position = saved.position
            phase = saved.ended ? .ended : .paused
            reconcileUnopenedTiming(with: current)
        }
        hasCheckpointContext = true
        lastSaved = saved
        publishSystemState()
        // Persist removed entries and invalid playback positions immediately.
        if restored != saved.queue || position != saved.position { persistCheckpoint() }
    }

    public func checkpoint() {
        samplePosition()
        persistCheckpoint()
    }

    private func persistCheckpoint() {
        guard hasCheckpointContext else { return }
        lastCheckpoint = .now
        let saved = PlaybackSnapshot(queue: queue, position: position, repeatMode: repeatMode, ended: phase == .ended,
                                     songsHandoff: songsHandoff?.checkpoint)
        guard saved != lastSaved else { return }
        // Persistence is best-effort: a write failure must not interrupt playback.
        if let written = try? snapshotStore.save(saved, replacing: lastSaved) { lastSaved = written }
    }

    public func configure(resolver: @escaping Resolver) { self.resolver = resolver }

    public func configureBluetoothLyrics(enabled: Bool, resolve: @escaping @MainActor (Track) async -> LyricsDocument?) {
        guard enabled || bluetoothLyrics != nil else { return }
        bluetoothLyrics = enabled ? BluetoothLyrics(resolve: resolve) : nil
        publishSystemState()
    }

    public func setBluetoothLyricsDisplay(usesTitle: Bool, delays: [UUID: BluetoothLyricsDelay],
                                          split: @escaping @MainActor (String) -> [String]) {
        bluetoothLyrics?.setDisplay(usesTitle: usesTitle, delays: delays, split: split)
        refreshBluetoothOutput()
    }

    /// Session only. A timed stop can span multiple songs. A track stop belongs to this song.
    public func setSleepTimer(_ timer: SleepTimer?) {
        sleepTask?.cancel()
        sleepTask = nil
        sleepTimer = timer
        guard case .deadline(let date) = timer else { return }
        sleepTask = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(max(0, date.timeIntervalSinceNow))) }
            catch { return }
            guard let self, !Task.isCancelled, self.sleepTimer == timer else { return }
            self.sleepTimer = nil
            self.sleepTask = nil
            self.pause()
        }
    }

    private func observePosition(forLyrics: Bool) {
        guard clock == nil || usesLyricClock != forLyrics else { return }
        if let clock { engine.removeTimeObserver(clock) }
        usesLyricClock = forLyrics
        let interval = CMTime(seconds: forLyrics ? 0.1 : 0.25, preferredTimescale: 600)
        clock = engine.addPeriodicTimeObserver(forInterval: interval, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.tick() }
        }
    }

    public func connectSystemControls() {
        guard clock == nil else { return }
        observePosition(forLyrics: false)
        let center = MPRemoteCommandCenter.shared()
        remoteTargets = [
            (center.playCommand, center.playCommand.addTarget { [weak self] _ in
                Task { @MainActor in self?.resume() }; return .success
            }),
            (center.pauseCommand, center.pauseCommand.addTarget { [weak self] _ in
                Task { @MainActor in self?.pause() }; return .success
            }),
            (center.togglePlayPauseCommand, center.togglePlayPauseCommand.addTarget { [weak self] _ in
                Task { @MainActor in self?.toggle() }; return .success
            }),
            (center.nextTrackCommand, center.nextTrackCommand.addTarget { [weak self] _ in
                Task { @MainActor in self?.next() }; return .success
            }),
            (center.previousTrackCommand, center.previousTrackCommand.addTarget { [weak self] _ in
                Task { @MainActor in
                    #if os(iOS)
                    self?.selectPreviousTrack()
                    #else
                    self?.previous()
                    #endif
                }
                return .success
            }),
            (center.changePlaybackPositionCommand, center.changePlaybackPositionCommand.addTarget { [weak self] event in
                guard let move = event as? MPChangePlaybackPositionCommandEvent else { return .commandFailed }
                let seconds = move.positionTime
                Task { @MainActor in self?.seek(seconds) }; return .success
            }),
        ]
        #if os(iOS)
        let notifications = NotificationCenter.default
        sessionObservers = [
            notifications.addObserver(forName: AVAudioSession.interruptionNotification, object: nil, queue: .main) { [weak self] note in
                let kind = note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt
                let flags = note.userInfo?[AVAudioSessionInterruptionOptionKey] as? UInt ?? 0
                let reason = note.userInfo?[AVAudioSessionInterruptionReasonKey] as? UInt
                MainActor.assumeIsolated {
                    self?.handleInterruption(kind: kind, options: flags, reason: reason)
                }
            },
            notifications.addObserver(forName: AVAudioSession.routeChangeNotification, object: nil, queue: .main) { [weak self] note in
                let reason = note.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt
                MainActor.assumeIsolated {
                    if reason == AVAudioSession.RouteChangeReason.oldDeviceUnavailable.rawValue {
                        self?.pause()
                    } else {
                        self?.refreshBluetoothOutput()
                    }
                }
            },
        ]
        #endif
        publishSystemState()
    }

    #if os(iOS)
    private func handleInterruption(kind: UInt?, options: UInt, reason: UInt?) {
        let route = AVAudioSession.sharedInstance().currentRoute.outputs.map(\.uid).sorted()
        if kind == AVAudioSession.InterruptionType.began.rawValue {
            let playing = phase == .playing && wantsSound &&
                (reason == nil || reason == AVAudioSession.InterruptionReason.default.rawValue)
            pause()
            interruption.begin(playing: playing, generation: generation, route: route)
        } else if kind == AVAudioSession.InterruptionType.ended.rawValue {
            let permitted = AVAudioSession.InterruptionOptions(rawValue: options).contains(.shouldResume)
            if interruption.finish(allowed: permitted, generation: generation, route: route), phase == .paused {
                resume()
            }
        }
    }
    #endif

    public var canGoNext: Bool { queue.canAdvance(mode: repeatMode) }
    public var hasContext: Bool { current != nil || !upcoming.isEmpty }
    public var canRestartFromBeginning: Bool { phase == .failed && !exhaustedCandidates && current != nil && position > 0 }

    public func restartFromBeginning() {
        guard canRestartFromBeginning, let current else { return }
        load(current)
    }

    public func playAll(_ collection: [Track], allowsSongsHandoff: Bool = false) {
        replaceQueue(with: collection, startingAt: nil, allowsSongsHandoff: allowsSongsHandoff)
    }

    /// Activating the paused song from any list resumes its existing queue.
    public func play(_ track: Track, in collection: [Track], allowsSongsHandoff: Bool = false) {
        if phase == .paused, current?.id == track.id {
            if allowsSongsHandoff, songsHandoff == nil, !queue.hasManualOrder {
                songsHandoff = SongsHandoff()
                checkpoint()
            }
            resume()
            return
        }
        replaceQueue(with: collection, startingAt: track, allowsSongsHandoff: allowsSongsHandoff)
    }

    /// Opening Songs adopts the library order once per group queue, without reopening the audio.
    public func continueInSongs(_ collection: [Track], excludingUnavailableSources sourceIDs: Set<UUID> = []) {
        guard songsHandoff != nil, songsHandoff?.request == nil,
              phase == .loading || phase == .playing || phase == .paused else { return }
        songsHandoff?.request = .init(tracks: collection, unavailableSourceIDs: sourceIDs)
        guard applyRequestedSongsHandoff() else { return }
        updateUpcoming()
        checkpoint()
        publishSystemState()
    }

    /// Do not rebase an in-flight cursor. Once it settles, keep its committed current track as the anchor.
    private func applyRequestedSongsHandoff() -> Bool {
        guard navigation == nil, let handoff = songsHandoff, let request = handoff.request else { return false }
        songsHandoff?.request = nil
        let anchor = queue.current
        // Filter only after the anchor is known: an item that already opened may outlast its source access.
        let collection = request.tracks.filter {
            $0.id == anchor || (!request.unavailableSourceIDs.contains($0.rootID) && !handoff.checkpoint.excludedTrackIDs.contains($0.id))
        }
        guard let replacement = queue.replacingSourceOrder(with: collection.map(\.id), recent: recentTrackIDs(), hints: queue.isShuffled ? shuffleHints() : .init()) else { return false }
        songsHandoff = nil
        queue = replacement
        tracks = Dictionary(collection.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        return true
    }

    private func replaceQueue(with collection: [Track], startingAt selection: Track?, allowsSongsHandoff: Bool) {
        guard let start = selection ?? collection.first else { return }
        let selections = collection.contains(where: { $0.id == start.id }) ? collection : [start]
        let ids = selections.map(\.id)
        if mode == .shuffle, selection == nil {
            var recent = recentTrackIDs()
            if let current = queue.current {
                recent.removeAll { $0 == current }
                recent.insert(current, at: 0)
            }
            queue = PlaybackQueue(shuffling: ids, recent: recent, hints: shuffleHints())
        } else if !queue.pickInShuffle(start.id, from: ids) {
            queue = PlaybackQueue(ids: ids, start: start.id)
            queue.setShuffle(mode == .shuffle, recent: recentTrackIDs(), hints: mode == .shuffle ? shuffleHints() : .init())
        }
        tracks = Dictionary(selections.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        songsHandoff = allowsSongsHandoff ? SongsHandoff() : nil
        load(selection ?? queue.current.flatMap { tracks[$0] } ?? start)
    }

    public func next() {
        // A second tap advances the unresolved cursor. Keep the last valid target at the end.
        if var pending = navigation, pending.direction == .next ||
            (pending.direction == .automatic && pending.cursor.selectedID != current?.id) {
            guard let id = pending.cursor.next(), let track = tracks[id] else { return }
            navigation = pending
            openItem(track, from: 0)
            return
        }
        navigate(.next, sound: current == nil || wantsSound || phase == .failed)
    }

    @discardableResult
    private func navigate(_ direction: PlaybackQueue.Direction, sound: Bool) -> Bool {
        var cursor = PlaybackQueue.Navigation(queue, direction: direction, mode: repeatMode)
        guard let id = cursor.next(), let track = tracks[id] else { return false }
        samplePosition()
        resetNavigation()
        navigation = PendingNavigation(cursor: cursor, direction: direction)
        wantsSound = sound
        phase = .loading
        openItem(track, from: 0)
        publishSystemState()
        return true
    }

    private func reachedEnd(_ epoch: UUID) {
        guard generation == epoch, phase == .playing else { return }
        if sleepTimer == .trackEnd {
            setSleepTimer(nil)
        } else if navigate(.automatic, sound: true) { return }
        wantsSound = false
        engine.pause()
        phase = .ended
        position = duration
        publishSystemState()
        persistCheckpoint()
    }

    public func previous() {
        guard current != nil else { return }
        if position > 3 || !queue.hasPrevious {
            if seekingAvailable { seek(0) }
            else if engine.currentItem == nil, phase != .loading {
                position = 0
                publishSystemState()
                persistCheckpoint()
            }
            return
        }
        selectPreviousTrack()
    }

    // The iOS system command requests a track change even late in a song.
    func selectPreviousTrack() {
        navigate(.previous, sound: wantsSound)
    }

    public func jump(to id: UUID) {
        guard let track = tracks[id], queue.jump(to: id) else { return }
        load(track)
    }

    /// Refresh catalog metadata without reordering the queue or reopening audio.
    public func refreshCatalogMetadata(_ libraryTracks: [Track]) {
        guard !tracks.isEmpty else { return }
        if let requestedSongs = songsHandoff?.request?.tracks {
            let available = Dictionary(libraryTracks.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
            songsHandoff?.request?.tracks = requestedSongs.map { available[$0.id] ?? $0 }
        }
        let previousPosition = position
        var changed = false
        for track in libraryTracks where tracks[track.id].map({ $0 != track }) == true {
            tracks[track.id] = track
            if let current, current.id == track.id {
                self.current = track
                if current.duration != track.duration { reconcileUnopenedTiming(with: track) }
            }
            changed = true
        }
        if changed { updateUpcoming() }
        if position != previousPosition { persistCheckpoint() }
        // Rescanning can rebuild a missing thumbnail at the same URL (same content hash).
        let retryArtwork = systemArtwork.retryIfMissing()
        if changed || retryArtwork { publishSystemState() }
    }

    private func reconcileUnopenedTiming(with track: Track) {
        // An open item owns its timing; loading may be preparing another queue entry.
        guard engine.currentItem == nil, phase != .loading else { return }
        duration = track.duration
        guard duration > 0 else { return }
        if phase == .ended { position = duration }
        else if position >= duration { position = 0 }
    }

    /// A navigation cursor owns a snapshot until the destination resolves. Editing it
    /// mid-switch would lose the user's change when that snapshot commits.
    public func canEnqueue(_ id: UUID) -> Bool {
        phase != .loading && current?.id != id
    }

    @discardableResult
    public func enqueue(_ track: Track, at placement: PlaybackQueue.Placement) -> Bool {
        guard canEnqueue(track.id), queue.enqueue(track.id, at: placement) else { return false }
        tracks[track.id] = track
        // Browsing Songs must not discard a deliberately arranged queue.
        songsHandoff = nil
        hasCheckpointContext = true
        updateUpcoming()
        checkpoint()
        publishSystemState()
        return true
    }

    public func moveUpcoming(_ id: UUID, to placement: PlaybackQueue.Placement) {
        guard let track = tracks[id], queue.upcoming.contains(id) else { return }
        enqueue(track, at: placement)
    }

    public func removeUpcoming(_ id: UUID) {
        guard queue.upcoming.contains(id) else { return }
        songsHandoff?.checkpoint.excludedTrackIDs.insert(id)
        removeTracks([id])
    }

    public func removeTracks(_ ids: Set<UUID>) {
        songsHandoff?.request?.tracks.removeAll { ids.contains($0.id) }
        guard queue.ids.contains(where: { ids.contains($0) }) else { return }
        let targetRemoved = navigation?.cursor.selectedID.map(ids.contains) ?? false
        navigation?.cursor.removeTracks(ids)
        queue.removeTracks(ids)
        for id in ids { tracks.removeValue(forKey: id) }
        if let current, ids.contains(current.id) {
            songsHandoff = nil
            clearItem()
            resetNavigation()
            self.current = nil
            setSleepTimer(nil)
            phase = .idle
            wantsSound = false
            position = 0
            duration = 0
        } else if targetRemoved {
            cancelNavigation()
        }
        updateUpcoming()
        publishSystemState()
        checkpoint()
    }

    public func cyclePlaybackMode() {
        let nextMode: PlaybackMode = switch mode {
        case .sequential: .repeatOne
        case .repeatOne: .shuffle
        case .shuffle: .sequential
        }
        let shuffles = nextMode == .shuffle
        if queue.isShuffled != shuffles {
            // The cursor still owns its original order until the selected item opens.
            queue.setShuffle(shuffles, recent: recentTrackIDs(), hints: shuffles ? shuffleHints() : .init())
            updateUpcoming()
        }
        mode = nextMode
        hasCheckpointContext = true
        publishSystemState()
        checkpoint()
    }

    public func toggle() { wantsSound ? pause() : resume() }

    public func pause() {
        interruption.cancel()
        cancelNavigation()
        wantsSound = false
        engine.pause()
        if phase == .playing { phase = .paused }
        checkpoint()
        publishSystemState()
    }

    public func resume() {
        interruption.cancel()
        if phase == .loading { wantsSound = true; return }
        if let retryDirection {
            if navigate(retryDirection, sound: true) { return }
            // The queue may have been edited so the failed path no longer exists.
            resetNavigation()
        }
        guard let current else { navigate(.next, sound: true); return }
        wantsSound = true
        if phase == .ended { load(current); return }
        if engine.currentItem == nil { load(current, from: position); return }
        if engine.currentItem?.status == .readyToPlay { startAudio() }
    }

    public func seek(_ target: Double) {
        interruption.cancel()
        guard seekingAvailable, target.isFinite else { return }
        let time = min(duration, max(target, 0))
        position = time
        if phase == .ended { phase = .paused }
        requestSeek(to: time, restoring: false)
    }

    public func seekAndResume(_ target: Double) {
        interruption.cancel()
        guard seekingAvailable, target.isFinite else { return }
        let time = min(duration, max(target, 0))
        position = time
        if phase == .ended { phase = .paused }
        wantsSound = true
        requestSeek(to: time, restoring: false, resumesPlayback: true)
    }

    private func requestSeek(to time: Double, restoring: Bool, resumesPlayback: Bool = false) {
        let request = UUID()
        seekRequest = request
        engine.seek(to: .init(seconds: time, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero) { [weak self, generation] finished in
            Task { @MainActor [weak self] in
                guard let self, self.generation == generation, seekRequest == request else { return }
                seekRequest = nil
                if restoring {
                    guard finished else { fail(); return }
                    finishLoading()
                } else {
                    guard finished else {
                        if resumesPlayback && phase != .playing { wantsSound = false }
                        samplePosition()
                        publishSystemState()
                        persistCheckpoint()
                        return
                    }
                    samplePosition()
                    if resumesPlayback && wantsSound && phase != .playing { startAudio() }
                    publishSystemState()
                    persistCheckpoint()
                }
            }
        }
    }

    private func load(_ track: Track, from start: Double = 0) {
        resetNavigation()
        if sleepTimer == .trackEnd, current?.id != track.id { setSleepTimer(nil) }
        countedStart = false
        current = track
        position = start
        duration = track.duration
        phase = .loading
        wantsSound = true
        hasCheckpointContext = true
        _ = applyRequestedSongsHandoff()
        openItem(track, from: start)
        updateUpcoming()
        publishSystemState()
        persistCheckpoint()
    }

    private func openItem(_ track: Track, from start: Double) {
        clearItem()
        let epoch = generation
        guard let resolver else { fail(); return }
        opening = Task { [weak self] in
            do {
                let resource = try await resolver(track)
                try Task.checkCancellation()
                // Use the same precise timing as the scanner for unindexed VBR MP3s.
                let options = resource.url.pathExtension.lowercased() == "mp3" ? [AVURLAssetPreferPreciseDurationAndTimingKey: true] : nil
                let asset = AVURLAsset(url: resource.url, options: options)
                // Verify the real duration when resuming; the indexed file may have changed.
                let actualDuration = start > 0 ? try await asset.load(.duration).seconds : nil
                try Task.checkCancellation()
                guard let self, generation == epoch else { return }
                if let actualDuration, actualDuration.isFinite, actualDuration > 0 {
                    duration = actualDuration
                }
                opened = resource
                let item = AVPlayerItem(asset: asset)
                status = item.observe(\.status, options: [.initial, .new]) { [weak self] _, _ in
                    Task { @MainActor in self?.itemStatusChanged(epoch) }
                }
                let center = NotificationCenter.default
                end = center.addObserver(forName: AVPlayerItem.didPlayToEndTimeNotification, object: item, queue: .main) { [weak self] _ in
                    Task { @MainActor in
                        self?.reachedEnd(epoch)
                    }
                }
                failure = center.addObserver(forName: AVPlayerItem.failedToPlayToEndTimeNotification, object: item, queue: .main) { [weak self] _ in
                    Task { @MainActor in
                        guard self?.generation == epoch else { return }
                        self?.mediaFailed()
                    }
                }
                engine.replaceCurrentItem(with: item)
            } catch {
                guard let self, generation == epoch, !Task.isCancelled else { return }
                mediaFailed()
            }
        }
    }

    private func itemStatusChanged(_ epoch: UUID) {
        guard generation == epoch, let item = engine.currentItem else { return }
        switch item.status {
        case .readyToPlay:
            guard phase == .loading, seekRequest == nil else { return }
            if let navigation {
                guard let selected = navigation.cursor.selectedQueue(), let id = selected.current, let track = tracks[id] else {
                    fail()
                    return
                }
                queue = selected
                if queue.isShuffled != (mode == .shuffle) {
                    queue.setShuffle(mode == .shuffle, recent: recentTrackIDs(), hints: mode == .shuffle ? shuffleHints() : .init())
                }
                if sleepTimer == .trackEnd, current?.id != id { setSleepTimer(nil) }
                countedStart = false
                current = track
                position = 0
                duration = track.duration
                skippedTrackCount = navigation.skipped
                self.navigation = nil
                hasCheckpointContext = true
                _ = applyRequestedSongsHandoff()
                updateUpcoming()
            }
            let seconds = item.duration.seconds
            if seconds.isFinite && seconds > 0 { duration = seconds }
            if duration > 0 && position >= duration { position = 0 }
            if position > 0 { requestSeek(to: position, restoring: true) }
            else { finishLoading() }
        case .failed: mediaFailed()
        default: break
        }
    }

    private func finishLoading() {
        seekingAvailable = duration > 0 && !(engine.currentItem?.seekableTimeRanges.isEmpty ?? true)
        if wantsSound { startAudio() }
        else { phase = .paused; publishSystemState() }
        persistCheckpoint()
    }

    private func startAudio() {
        #if os(iOS)
        do {
            try AVAudioSession.sharedInstance().setCategory(.playback)
            try AVAudioSession.sharedInstance().setActive(true)
        } catch { fail(); return }
        #endif
        engine.play()
        phase = .playing
        publishSystemState()
        if let current, !countedStart {
            countedStart = true
            onPlaybackStarted?(current.id)
        }
    }

    private func mediaFailed() {
        guard let direction = navigation?.direction else { fail(); return }
        navigation?.skipped += 1
        while let id = navigation?.cursor.next() {
            guard let track = tracks[id] else { continue }
            openItem(track, from: 0)
            return
        }
        fail(retrying: direction)
    }

    private func resetNavigation() {
        navigation = nil
        skippedTrackCount = 0
        retryDirection = nil
    }

    private func cancelNavigation() {
        guard navigation != nil else { return }
        clearItem()
        resetNavigation()
        phase = current == nil ? .idle : .paused
        wantsSound = false
        if applyRequestedSongsHandoff() { updateUpcoming() }
    }

    private func fail(retrying direction: PlaybackQueue.Direction? = nil) {
        samplePosition()
        clearItem()
        resetNavigation()
        retryDirection = direction
        wantsSound = false
        phase = .failed
        // A navigation that exhausted its old scope can now be retried in Songs, but never autoplay here.
        if applyRequestedSongsHandoff() { updateUpcoming() }
        publishSystemState()
        persistCheckpoint()
    }

    private func clearItem() {
        interruption.cancel()
        generation = UUID()
        seekRequest = nil
        opening?.cancel()
        opening = nil
        status?.invalidate()
        status = nil
        if let end { NotificationCenter.default.removeObserver(end) }
        if let failure { NotificationCenter.default.removeObserver(failure) }
        end = nil
        failure = nil
        engine.pause()
        engine.replaceCurrentItem(with: nil)
        opened = nil
        seekingAvailable = false
    }

    private func tick() {
        samplePosition()
        if phase == .playing, bluetoothLyrics?.line(at: position, duration: duration) != publishedLyric {
            publishNowPlayingInfo(refreshArtwork: false)
        }
        if phase == .playing, lastCheckpoint.map({ $0.duration(to: .now) >= .seconds(5) }) ?? true {
            persistCheckpoint()
        }
    }

    private func samplePosition() {
        // The engine may still report time zero before a restored position has been applied.
        guard let item = engine.currentItem, item.status == .readyToPlay,
              phase != .loading, phase != .ended, seekRequest == nil else { return }
        let seconds = item.currentTime().seconds
        if seconds.isFinite { position = max(0, seconds) }
        let seekable = duration > 0 && !item.seekableTimeRanges.isEmpty
        if seekingAvailable != seekable { seekingAvailable = seekable; publishSystemState() }
    }

    private func updateUpcoming() {
        upcoming = queue.upcoming.compactMap { tracks[$0] }
    }

    private func publishSystemState() {
        guard clock != nil else { return }
        let center = MPRemoteCommandCenter.shared()
        center.playCommand.isEnabled = hasContext
        center.togglePlayPauseCommand.isEnabled = hasContext
        center.pauseCommand.isEnabled = phase == .playing || phase == .loading
        #if os(iOS)
        center.previousTrackCommand.isEnabled = queue.hasPrevious
        #else
        center.previousTrackCommand.isEnabled = current != nil
        #endif
        center.nextTrackCommand.isEnabled = canGoNext
        center.changePlaybackPositionCommand.isEnabled = seekingAvailable
        publishNowPlayingInfo()
    }

    func refreshBluetoothOutput() {
        guard clock != nil, bluetoothLyrics != nil else { return }
        publishNowPlayingInfo()
    }

    private func publishNowPlayingInfo(refreshArtwork: Bool = true) {
        let latency = bluetoothOutputLatency()
        // Prepare lyrics alongside the audio. A pending navigation still points at the old song.
        // Keep an already resolved document during a pause, so resume can publish the cue at once.
        if phase != .paused || latency == nil {
            let prepare = phase == .playing || (phase == .loading && navigation == nil)
            bluetoothLyrics?.update(track: prepare && latency != nil ? current : nil, outputLatency: latency ?? 0) { [weak self] in
                self?.publishNowPlayingInfo(refreshArtwork: false)
            }
        }
        observePosition(forLyrics: phase == .playing && bluetoothLyrics?.hasTimedLyrics == true)
        publishedLyric = phase == .playing ? bluetoothLyrics?.line(at: position, duration: duration) : nil
        let now = MPNowPlayingInfoCenter.default()
        guard let current, phase != .failed else {
            systemArtwork.update(url: nil) {}
            nowPlayingTrackID = nil
            nowPlayingMetadata = [:]
            now.nowPlayingInfo = nil
            #if os(macOS)
            now.playbackState = .stopped
            #endif
            return
        }

        let changedTrack = nowPlayingTrackID != current.id
        if refreshArtwork || changedTrack {
            systemArtwork.update(url: artworkURL(current)) { [weak self] in
                self?.publishNowPlayingInfo(refreshArtwork: false)
            }
        }
        // On Bluetooth, give the receiver a single initial cover for the new track.
        // Only the first local read gates publication. Audio and any retries run independently.
        if changedTrack, latency != nil, systemArtwork.awaitingFirstRead { return }

        let previous = nowPlayingMetadata
        if changedTrack {
            nowPlayingTrackID = current.id
            // Bluetooth lyrics update display text but never change the media item's identity.
            nowPlayingMetadata = [
                MPNowPlayingInfoPropertyExternalContentIdentifier: current.id.uuidString,
                MPMediaItemPropertyPersistentID: NSNumber(value: Self.persistentMediaID(current.id)),
                MPNowPlayingInfoPropertyMediaType: NSNumber(value: MPNowPlayingInfoMediaType.audio.rawValue),
            ]
        }

        let lyricsUseTitle = bluetoothLyrics?.usesTitle == true
        let title = (lyricsUseTitle ? publishedLyric : nil) ?? current.metadata.title
        let artist = (!lyricsUseTitle ? publishedLyric : nil) ?? current.metadata.artist
        if nowPlayingMetadata[MPMediaItemPropertyTitle] as? String != title {
            nowPlayingMetadata[MPMediaItemPropertyTitle] = title
        }
        if nowPlayingMetadata[MPMediaItemPropertyArtist] as? String != artist {
            nowPlayingMetadata[MPMediaItemPropertyArtist] = artist
        }
        if nowPlayingMetadata[MPMediaItemPropertyAlbumTitle] as? String != current.metadata.album {
            nowPlayingMetadata[MPMediaItemPropertyAlbumTitle] = current.metadata.album
        }
        // The system estimates elapsed time from the playback rate. Publish the sampled time
        // alongside each explicit state/lyric change, using the same active cover throughout.
        nowPlayingMetadata[MPNowPlayingInfoPropertyElapsedPlaybackTime] = position
        nowPlayingMetadata[MPNowPlayingInfoPropertyPlaybackRate] = phase == .playing ? 1.0 : 0.0
        nowPlayingMetadata[MPMediaItemPropertyPlaybackDuration] = duration

        let artwork = systemArtwork.value
        if nowPlayingMetadata[MPMediaItemPropertyArtwork] as? MPMediaItemArtwork !== artwork {
            nowPlayingMetadata[MPMediaItemPropertyArtwork] = artwork
        }
        // Route, lyric and seek callbacks can deliver the same update in succession.
        guard !(previous as NSDictionary).isEqual(to: nowPlayingMetadata) else { return }
        now.nowPlayingInfo = nowPlayingMetadata
        #if os(macOS)
        now.playbackState = phase == .playing ? .playing : .paused
        #endif
    }

    // MediaPlayer expects an unsigned 64-bit persistent ID. FNV-1a over the full
    // UUID avoids randomized Swift hashing and remains stable across launches.
    static func persistentMediaID(_ id: UUID) -> UInt64 {
        let value = withUnsafeBytes(of: id.uuid) { bytes in
            bytes.reduce(UInt64(14_695_981_039_346_656_037)) { hash, byte in
                (hash ^ UInt64(byte)) &* 1_099_511_628_211
            }
        }
        return value == 0 ? 1 : value
    }
}
