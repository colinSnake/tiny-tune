import Domain
import SwiftUI

struct NowPlayingLyricWindow: Equatable {
    static let visibleLineCount = 5
    static let phoneRowHeight: CGFloat = 36
    let cue: Int?
    let current: Int?
    let upcoming: Int?
    let visible: [Int]

    /// Keep the first/last sung line legible even when the window cannot scroll further.
    func softness(at index: Int) -> Double {
        guard visible.count >= 4, let row = visible.firstIndex(of: index),
              let focus = current ?? upcoming ?? visible.last, focus != index else { return 0 }
        let edge = min(row, visible.count - 1 - row)
        if edge == 0 {
            return abs(row - (visible.firstIndex(of: focus) ?? row)) == 1 ? 0.45 : 1
        }
        return edge == 1 ? 0.18 : 0
    }

    init(document: LyricsDocument, position: Double) {
        cue = document.cueIndex(at: position)
        current = cue.flatMap { document.cues[$0].lines.isEmpty ? nil : $0 }
        upcoming = document.cues.indices.dropFirst((cue ?? -1) + 1)
            .first { !document.cues[$0].lines.isEmpty }

        let populated = document.cues.indices.filter { !document.cues[$0].lines.isEmpty }
        // Empty cues after the final sung line mark an outro, not a reason to hide lyrics.
        let hasTrailingGap = current == nil && upcoming == nil && cue != nil
        let trailing = hasTrailingGap ? populated.last : nil
        guard let anchor = current ?? upcoming ?? trailing,
              let offset = populated.firstIndex(of: anchor) else {
            visible = []
            return
        }
        // During an instrumental gap, show only future lyrics rather than stale sung lines.
        let start = hasTrailingGap ? max(0, populated.count - Self.visibleLineCount)
            : current == nil ? offset
            : min(max(0, offset - Self.visibleLineCount / 2), max(0, populated.count - Self.visibleLineCount))
        visible = Array(populated.dropFirst(start).prefix(Self.visibleLineCount))
    }
}

/// Five-line, automatically following preview; transcript management stays in the separate lyrics panel.
public struct NowPlayingLyricStrip: View {
    private let document: LyricsDocument
    private let window: NowPlayingLyricWindow
    private let animates: Bool
    private let duration: Double
    private let canSeek: Bool
    private let onSelect: ((Double) -> Void)?
    #if os(macOS)
    @ScaledMetric(relativeTo: .subheadline) private var inactiveSize = 19.0
    @ScaledMetric(relativeTo: .body) private var currentSize = 23.0
    @ScaledMetric(relativeTo: .body) private var rowHeight = 40.0
    #else
    @ScaledMetric(relativeTo: .subheadline) private var inactiveSize = 18.0
    @ScaledMetric(relativeTo: .body) private var currentSize = 21.0
    @ScaledMetric(relativeTo: .body) private var rowHeight = NowPlayingLyricWindow.phoneRowHeight
    #endif
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.dynamicTypeSize) private var textSize

    public init(document: LyricsDocument, position: Double, duration: Double = .infinity,
                canSeek: Bool = false, animates: Bool = true, onSelect: ((Double) -> Void)? = nil) {
        self.document = document
        self.animates = animates
        self.duration = duration
        self.canSeek = canSeek
        self.onSelect = onSelect
        self.window = NowPlayingLyricWindow(document: document, position: position)
    }

    public var body: some View {
        VStack(alignment: .center, spacing: 0) {
            ForEach(window.visible, id: \.self) { index in
                line(index)
                    .transition(reduceMotion || !animates ? .identity : .asymmetric(
                        insertion: .offset(y: rowHeight).combined(with: .opacity),
                        removal: .offset(y: -rowHeight).combined(with: .opacity)))
            }
        }
        .frame(height: CGFloat(NowPlayingLyricWindow.visibleLineCount) * rowHeight)
        .clipped()
        .animation(reduceMotion || !animates ? nil : .easeOut(duration: 0.23), value: window)
        .accessibilityElement(children: .contain)
    }

    @ViewBuilder
    private func line(_ index: Int) -> some View {
        let seconds = document.cues[index].seconds
        if canSeek, seconds <= duration, let onSelect {
            Button { onSelect(seconds) } label: { lineText(index) }
                .buttonStyle(.plain)
                .accessibilityIdentifier("lyric-preview-line-\(index)")
        } else {
            lineText(index)
        }
    }

    private func lineText(_ index: Int) -> some View {
        let emphasized = index == window.current
        let soften = !reduceTransparency && contrast != .increased && !textSize.isAccessibilitySize
        let amount = soften ? window.softness(at: index) : 0
        return Text(document.cues[index].lines.joined(separator: " · "))
            .font(.system(size: emphasized ? currentSize : inactiveSize,
                          weight: emphasized ? .semibold : .regular))
            .minimumScaleFactor(textSize.isAccessibilitySize ? 1 : 0.76)
            .foregroundStyle(emphasized ? TuneTheme.accent : TuneTheme.secondary)
            .multilineTextAlignment(.center)
            .lineLimit(1)
            .blur(radius: amount * 0.85)
            .opacity(1 - amount * 0.59)
            .accessibilityAddTraits(emphasized ? .isSelected : [])
            .frame(maxWidth: .infinity, minHeight: rowHeight, maxHeight: rowHeight, alignment: .center)
    }
}
