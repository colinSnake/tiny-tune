#if os(macOS)
import Domain

/// Keep translations together. A blank cue ends the previous line, even when preview is enabled.
public struct FloatingLyricFrame: Equatable {
    public let showsTitle: Bool
    public let current: String?
    public let next: String?

    public init(document: LyricsDocument, position: Double, showsNext: Bool) {
        let cue = document.cueIndex(at: position)
        let lines = cue.map { document.cues[$0].lines } ?? []
        current = lines.isEmpty ? nil : lines.joined(separator: "\n")
        let offset = document.nextPopulatedOffset(after: cue)
        let populated = document.populatedCueIndices
        let validPosition = position.isFinite && position >= 0
        // Leading blank cues are part of the intro. Never bring the title back after singing starts.
        showsTitle = validPosition && !populated.isEmpty && offset == 0
        guard showsNext, lines.count <= 1, validPosition else {
            next = nil
            return
        }
        next = offset < populated.count ? document.cues[populated[offset]].lines.first : nil
    }
}
#endif
