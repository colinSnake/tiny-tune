import Domain
import SwiftUI
#if os(macOS)
import AppKit
#else
import UIKit
#endif

struct NowPlayingLyricWindow: Equatable {
    static let visibleLineCount = 7
    static let phoneRowHeight: CGFloat = 36
    let cue: Int?
    let current: Int?
    let upcoming: Int?
    let visible: [Int]

    private var focus: Int? { current ?? upcoming ?? visible.last }

    /// A seek can replace several rows at once. Moving them all by one slot
    /// would send the outgoing lyrics through the new ones.
    func follows(_ previous: Int?) -> Bool {
        guard let previous, let current else { return false }
        return current == previous + 1
    }

    /// Count physical lines while keeping whole cues (including translations)
    /// together. A long verse can use three rows of two lines each.
    func indices(fitting budget: Int, lineCount: (Int) -> Int) -> [Int] {
        let anchor = focus.flatMap { visible.firstIndex(of: $0) } ?? 0
        for capacity in [Self.visibleLineCount, 5, 3] where capacity <= budget {
            let count = min(capacity, visible.count)
            let start = min(max(anchor - count / 2, 0), visible.count - count)
            let slice = visible[start..<(start + count)]
            if capacity == 3 || slice.reduce(0, { $0 + lineCount($1) }) <= budget {
                return Array(slice)
            }
        }
        return []
    }

    /// Fade the edges of the actual window, never the active or upcoming cue.
    func softness(at index: Int, in indices: [Int]) -> Double {
        guard indices.count >= 3, let row = indices.firstIndex(of: index),
              let focus, focus != index else { return 0 }
        let edge = min(row, indices.count - 1 - row)
        if edge == 0 {
            let adjacent = abs(row - (indices.firstIndex(of: focus) ?? row)) == 1
            return adjacent ? 0.45 : 1
        }
        if indices.count >= 7 { return edge == 1 ? 0.48 : (edge == 2 ? 0.12 : 0) }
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

/// Automatically following preview. Line breaks never create new timeline entries.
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
    @State private var breaker: LyricLineBreaker?
    @State private var previousCue: Int?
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
        let text = Dictionary(uniqueKeysWithValues: window.visible.map { index in
            let lines = document.cues[index].lines.map { breaker?.format($0) ?? $0 }
            return (index, lines.joined(separator: "\n"))
        })
        ViewThatFits(in: .vertical) {
            rows(text, budget: NowPlayingLyricWindow.visibleLineCount)
            rows(text, budget: 5)
            rows(text, budget: 3)
        }
        .clipped()
        .animation(animates && !reduceMotion && window.follows(previousCue) ? .easeOut(duration: 0.23) : nil, value: window)
        .onChange(of: window.current, initial: true) { previousCue = window.current }
        .onGeometryChange(for: LyricMeasure.self) { [document, currentSize] proxy in
            LyricMeasure(document: document, width: proxy.size.width, size: currentSize)
        } action: { measure in
            guard measure.width > 0 else { return }
            breaker = LyricLineBreaker(width: measure.width, size: measure.size)
        }
    }

    private struct LyricMeasure: Equatable, Sendable {
        let document: LyricsDocument
        let width: CGFloat
        let size: CGFloat
    }

    private func rows(_ text: [Int: String], budget: Int) -> some View {
        let indices = window.indices(fitting: budget) { index in
            text[index]?.split(separator: "\n").count ?? 1
        }
        return VStack(spacing: 0) {
            ForEach(indices, id: \.self) { index in
                line(index, text: text[index] ?? "", softness: window.softness(at: index, in: indices))
                    .transition(transition(for: index))
            }
        }
        // Keep the record and heading stationary as the song moves between
        // short verses and multi-line cues. Allow exceptional lines to grow.
        .frame(minHeight: rowHeight * CGFloat(budget))
        .fixedSize(horizontal: false, vertical: true)
        .accessibilityElement(children: .contain)
    }

    private func transition(for index: Int) -> AnyTransition {
        guard animates, !reduceMotion else { return .identity }
        // After an interlude, earlier lines reappear above the current cue.
        // Bringing them up from below would pass through the highlighted text.
        let isEarlier = index < (window.current ?? window.upcoming ?? index)
        let offset = isEarlier ? -2 * rowHeight : rowHeight
        return .asymmetric(insertion: .offset(y: offset).combined(with: .opacity),
                           removal: .offset(y: -rowHeight).combined(with: .opacity))
    }

    @ViewBuilder
    private func line(_ index: Int, text: String, softness: Double) -> some View {
        let seconds = document.cues[index].seconds
        if canSeek, seconds <= duration, let onSelect {
            Button { onSelect(seconds) } label: { lineText(index, text: text, softness: softness) }
                .buttonStyle(.plain)
                .accessibilityIdentifier("lyric-preview-line-\(index)")
        } else {
            lineText(index, text: text, softness: softness)
        }
    }

    private func lineText(_ index: Int, text: String, softness: Double) -> some View {
        let emphasized = index == window.current
        let soften = !reduceTransparency && contrast != .increased && !textSize.isAccessibilitySize
        let amount = soften ? softness : 0
        return lyricText(text, emphasized: emphasized)
            .blur(radius: amount * 0.85)
            .opacity(1 - amount * 0.59)
            .accessibilityAddTraits(emphasized ? .isSelected : [])
    }

    private func lyricText(_ text: String, emphasized: Bool) -> some View {
        Text(text)
            .font(.system(size: emphasized ? currentSize : inactiveSize,
                          weight: emphasized ? .semibold : .regular))
            .foregroundStyle(emphasized ? TuneTheme.accent : TuneTheme.secondary)
            .multilineTextAlignment(.center)
            .lineLimit(nil)
            .lineSpacing(3)
            // Animate the row's position without cross-fading two copies of its text.
            .contentTransition(.identity)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.vertical, text.contains("\n") ? 8 : 5)
            .frame(maxWidth: .infinity, minHeight: rowHeight)
    }
}
