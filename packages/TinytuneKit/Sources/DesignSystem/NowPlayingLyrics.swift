import Domain
import SwiftUI
#if os(macOS)
import AppKit
#else
import UIKit
#endif

struct NowPlayingLyricWindow: Equatable {
    static let visibleLineCount = 5
    static let phoneRowHeight: CGFloat = 36
    let cue: Int?
    let current: Int?
    let upcoming: Int?
    let visible: [Int]

    /// Keep the highlighted cue in view when the Mac window cannot fit all five.
    var compactVisible: [Int] {
        guard visible.count > 3 else { return visible }
        let focus = (current ?? upcoming).flatMap { visible.firstIndex(of: $0) } ?? (visible.count - 1)
        let start = min(max(focus - 1, 0), visible.count - 3)
        return Array(visible[start..<(start + 3)])
    }

    /// Empty cues don't occupy a row. Reserve the largest number of wrapped
    /// cues that can be visible together, even when they occur late in a song.
    static func maxWrappedRows(in document: LyricsDocument, needsWrap: (String) -> Bool) -> Int {
        var rows: [Bool] = []
        var maximum = 0
        for cue in document.cues where !cue.lines.isEmpty {
            rows.append(cue.lines.count > 1 || needsWrap(cue.lines[0]))
            if rows.count > visibleLineCount { rows.removeFirst() }
            maximum = max(maximum, rows.count(where: { $0 }))
            if maximum == visibleLineCount { break }
        }
        return maximum
    }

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

/// Five-cue, automatically following preview; transcript management stays in the separate lyrics panel.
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
    @State private var wrappedRows = 0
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
        Group {
            #if os(macOS)
            ViewThatFits(in: .vertical) {
                rows(window.visible, capacity: NowPlayingLyricWindow.visibleLineCount)
                rows(window.compactVisible, capacity: 3)
            }
            #else
            rows(window.visible, capacity: NowPlayingLyricWindow.visibleLineCount)
            #endif
        }
        .clipped()
        .animation(reduceMotion || !animates ? nil : .easeOut(duration: 0.23), value: window)
        .onGeometryChange(for: LyricMeasure.self) { [document, currentSize] proxy in
            LyricMeasure(document: document, width: proxy.size.width, size: currentSize)
        } action: { measure in
            guard measure.width > 0 else { return }
            #if os(macOS)
            let font = NSFont.systemFont(ofSize: measure.size, weight: .semibold)
            #else
            let font = UIFont.systemFont(ofSize: measure.size, weight: .semibold)
            #endif
            wrappedRows = NowPlayingLyricWindow.maxWrappedRows(in: measure.document) { text in
                (text as NSString).size(withAttributes: [.font: font]).width > measure.width
            }
        }
    }

    private struct LyricMeasure: Equatable, Sendable {
        let document: LyricsDocument
        let width: CGFloat
        let size: CGFloat
    }

    // Reserve space for wrapping across the song using the same fonts and padding as the live rows.
    private func rows(_ indices: [Int], capacity: Int) -> some View {
        ZStack {
            VStack(spacing: 0) {
                ForEach(0..<capacity, id: \.self) { row in
                    lyricText(row < wrappedRows ? "歌\n词" : "歌", emphasized: row == 0)
                }
            }
            .hidden()
            .accessibilityHidden(true)
            VStack(spacing: 0) {
                ForEach(indices, id: \.self) { index in
                    line(index).transition(transition(for: index))
                }
            }
            .accessibilityElement(children: .contain)
        }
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
        let text = document.cues[index].lines.joined(separator: "\n")
        return lyricText(text, emphasized: emphasized)
            .blur(radius: amount * 0.85)
            .opacity(1 - amount * 0.59)
            .accessibilityAddTraits(emphasized ? .isSelected : [])
    }

    private func lyricText(_ text: String, emphasized: Bool) -> some View {
        Text(text)
            .font(.system(size: emphasized ? currentSize : inactiveSize,
                          weight: emphasized ? .semibold : .regular))
            .minimumScaleFactor(textSize.isAccessibilitySize ? 1 : 0.76)
            .foregroundStyle(emphasized ? TuneTheme.accent : TuneTheme.secondary)
            .multilineTextAlignment(.center)
            .lineLimit(2)
            .lineSpacing(1)
            // Animate the row's position without cross-fading two copies of its text.
            .contentTransition(.identity)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.vertical, 5)
            .frame(maxWidth: .infinity, minHeight: rowHeight)
    }
}
