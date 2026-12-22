import AVFoundation
import Domain

/// Resolves only the active song, independently of whether the player view is open.
@MainActor
final class BluetoothLyrics {
    private let resolve: @MainActor (Track) async -> LyricsDocument?
    private var trackID: UUID?
    private var loading: Task<Void, Never>?
    private var document: LyricsDocument?

    init(resolve: @escaping @MainActor (Track) async -> LyricsDocument?) {
        self.resolve = resolve
    }

    deinit { loading?.cancel() }

    static var usesBluetoothAudio: Bool {
        #if os(iOS)
        AVAudioSession.sharedInstance().currentRoute.outputs.contains { $0.portType == .bluetoothA2DP }
        #else
        false
        #endif
    }

    func update(track: Track?, onChange: @escaping @MainActor () -> Void) {
        guard trackID != track?.id else { return }
        loading?.cancel()
        loading = nil
        document = nil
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

    func line(at position: Double) -> String? {
        guard let document, let index = document.index(at: position) else { return nil }
        return document.cues[index].lines.first
    }
}
