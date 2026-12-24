import AVFoundation
import Domain

public enum BluetoothLyricsDelay: Codable, Hashable, Sendable {
    case original
    case automatic
    case milliseconds(Int)
}

/// Resolves only the active song, independently of whether the player view is open.
@MainActor
final class BluetoothLyrics {
    private let resolve: @MainActor (Track) async -> LyricsDocument?
    private var trackID: UUID?
    private var loading: Task<Void, Never>?
    private var document: LyricsDocument?
    private var delays: [UUID: BluetoothLyricsDelay] = [:]
    private var delay: TimeInterval = 0
    private var split: @MainActor (String) -> [String] = { [$0] }
    private var cachedCue: (index: Int, parts: [String])?
    private(set) var usesTitle = false
    var hasTimedLyrics: Bool { document != nil }

    init(resolve: @escaping @MainActor (Track) async -> LyricsDocument?) {
        self.resolve = resolve
    }

    deinit { loading?.cancel() }

    /// nil means this is not an A2DP route. A route can report zero latency.
    static var currentOutputLatency: TimeInterval? {
        #if os(iOS)
        let session = AVAudioSession.sharedInstance()
        guard session.currentRoute.outputs.contains(where: { $0.portType == .bluetoothA2DP }) else { return nil }
        return session.outputLatency
        #else
        return nil
        #endif
    }

    func setDisplay(usesTitle: Bool, delays: [UUID: BluetoothLyricsDelay], split: @escaping @MainActor (String) -> [String]) {
        self.usesTitle = usesTitle
        self.delays = delays
        self.split = split
        cachedCue = nil
    }

    func update(track: Track?, outputLatency: TimeInterval = 0, onChange: @escaping @MainActor () -> Void) {
        // Re-evaluate on route and preference changes even when the song hasn't changed.
        switch track.flatMap({ delays[$0.id] }) ?? .original {
        case .original: delay = 0
        case .automatic: delay = outputLatency.isFinite ? max(0, outputLatency) : 0
        case .milliseconds(let value): delay = Double(max(0, value)) / 1000
        }
        guard trackID != track?.id else { return }
        loading?.cancel()
        loading = nil
        document = nil
        cachedCue = nil
        trackID = track?.id
        guard let track else { return }
        loading = Task { [weak self, resolve] in
            guard !Task.isCancelled else { return }
            let lyrics = await resolve(track)
            guard let self, !Task.isCancelled else { return }
            loading = nil
            guard let lyrics, !lyrics.cues.isEmpty else { return }
            document = lyrics
            onChange()
        }
    }

    func line(at position: Double, duration: Double = 0) -> String? {
        let time = position - delay
        guard let document, let index = document.index(at: time),
              let text = document.cues[index].lines.first else { return nil }
        if cachedCue?.index != index { cachedCue = (index, split(text)) }
        guard let parts = cachedCue?.parts, parts.count > 1 else { return text }

        // There are no word timestamps. Share the cue between balanced segments, including
        // the last cue, without stretching a phrase over a long instrumental outro.
        let start = document.cues[index].seconds
        let end = index + 1 < document.cues.count ? document.cues[index + 1].seconds : duration
        let span = end.isFinite && end > start ? (end - start) / Double(parts.count) : 3
        guard span >= 0.6 else { return text }
        let interval = min(span, 3)
        let part = min(Double(parts.count - 1), (time - start) / interval)
        return parts[Int(part)]
    }
}
