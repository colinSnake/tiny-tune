import CoreText
import Foundation
#if os(macOS)
import AppKit
#else
import UIKit
#endif

/// Presentation only. Use the highlighted font even for neighbouring cues so
/// moving the highlight never changes the words on either side of a break.
public final class LyricLineBreaker {
    private var cache: [String: String] = [:]
    private let width: CGFloat
    private let attributes: [NSAttributedString.Key: Any]

    init(width: CGFloat, size: CGFloat) {
        self.width = max(1, width - 2)
        #if os(macOS)
        attributes = [.font: NSFont.systemFont(ofSize: size, weight: .semibold)]
        #else
        attributes = [.font: UIFont.systemFont(ofSize: size, weight: .semibold)]
        #endif
    }

    /// Bluetooth metadata has no layout metrics. Estimate the available space in full-width characters.
    public static func segments(_ text: String, columns: Int) -> [String] {
        guard columns > 0 else { return [text] }
        let size: CGFloat = 16
        let breaker = LyricLineBreaker(width: CGFloat(columns) * size + 2, size: size)
        return breaker.wrap(text).split(separator: "\n").map(String.init)
    }

    func format(_ source: String) -> String {
        if let formatted = cache[source] { return formatted }
        let formatted = wrap(source)
        cache[source] = formatted
        return formatted
    }

    private func wrap(_ source: String) -> String {
        let text = source.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        guard measured(text) > width else { return text }

        // Start with the system's legal line breaks (including punctuation,
        // long words and composed characters), then balance neighbouring lines.
        let typesetter = CTTypesetterCreateWithAttributedString(NSAttributedString(string: text, attributes: attributes))
        var starts = [text.startIndex]
        var offset = 0
        let length = text.utf16.count
        while offset < length {
            let count = CTTypesetterSuggestLineBreak(typesetter, offset, Double(width))
            guard count > 0 else { return text }
            offset += count
            starts.append(String.Index(utf16Offset: offset, in: text))
        }
        guard starts.count > 2 else { return text }
        for i in (1..<(starts.count - 1)).reversed() {
            let pair = starts[i - 1]..<starts[i + 1]
            starts[i] = balancedBreak(in: text, range: pair, fallback: starts[i])
        }
        return zip(starts, starts.dropFirst()).map { start, end in
            text[start..<end].trimmingCharacters(in: .whitespaces)
        }.joined(separator: "\n")
    }

    private func measured(_ text: String) -> CGFloat {
        (text as NSString).size(withAttributes: attributes).width
    }

    private func balancedBreak(in text: String, range: Range<String.Index>, fallback: String.Index) -> String.Index {
        let punctuation = "，。！？、；：,.!?;:…—"
        var best = fallback
        var bestCost = CGFloat.infinity
        func consider(_ cut: String.Index, penalty: CGFloat) {
            guard cut > range.lowerBound, cut < range.upperBound else { return }
            let left = text[range.lowerBound..<cut].trimmingCharacters(in: .whitespaces)
            let right = text[cut..<range.upperBound].trimmingCharacters(in: .whitespaces)
            guard !left.isEmpty, let first = right.first, !punctuation.contains(first) else { return }
            let a = measured(left), b = measured(right)
            guard a <= width, b <= width else { return }
            let cost = abs(a - b) + penalty * width
            if cost < bestCost {
                best = cut
                bestCost = cost
            }
        }
        for index in text[range].indices where text[index].isWhitespace || punctuation.contains(text[index]) {
            consider(text.index(after: index), penalty: 0)
        }
        // Prefer a pause unless it leaves a very short line. For unspaced
        // Chinese, use system word boundaries instead of cutting by byte/count.
        if bestCost > width * 0.35 {
            text.enumerateSubstrings(in: range, options: [.byWords, .substringNotRequired]) { _, word, _, _ in
                consider(word.lowerBound, penalty: 0.35)
            }
        }
        return best
    }
}
