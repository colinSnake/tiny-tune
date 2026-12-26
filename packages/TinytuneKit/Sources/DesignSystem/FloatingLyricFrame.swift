#if os(macOS)
import Domain

/// Keep translations together. A blank cue ends the previous line, even when preview is enabled.
public struct FloatingLyricFrame: Equatable {
    public let current: String?
    public let next: String?

    public init(document: LyricsDocument, position: Double, showsNext: Bool) {
        let cue = document.cueIndex(at: position)
        let lines = cue.map { document.cues[$0].lines } ?? []
        current = lines.isEmpty ? nil : lines.joined(separator: "\n")
        guard showsNext, lines.count <= 1, position.isFinite, position >= 0 else {
            next = nil
            return
        }
        let start = (cue ?? -1) + 1
        next = document.cues[start...].first { !$0.lines.isEmpty }?.lines.first
    }
}
#endif
