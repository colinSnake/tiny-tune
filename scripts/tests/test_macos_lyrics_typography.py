import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]


class NowPlayingTypographyTests(unittest.TestCase):
    def test_following_lyrics_scale_on_mac_and_iphone(self):
        source = (ROOT / 'packages/TinytuneKit/Sources/DesignSystem/NowPlayingLyrics.swift').read_text()
        metrics = source.split('public struct NowPlayingLyricStrip: View', 1)[1].split('@Environment', 1)[0]
        self.assertIn('#if os(macOS)', metrics)
        mac, iphone = metrics.split('#else', 1)
        for fragment in ('private var inactiveSize = 19.0', 'private var currentSize = 23.0',
                         'private var rowHeight = 40.0'):
            self.assertIn(fragment, mac)
        self.assertIn('private var inactiveSize = 18.0', iphone)
        self.assertIn('private var currentSize = 21.0', iphone)
        self.assertIn('static let phoneRowHeight: CGFloat = 36', source)
        self.assertIn('private var rowHeight = NowPlayingLyricWindow.phoneRowHeight', iphone)
        line = source.split('private func line(', 1)[1]
        self.assertIn('.font(.system(size: emphasized ? currentSize : inactiveSize,', line)
        self.assertIn('weight: emphasized ? .semibold : .regular)', line)
        self.assertIn('.lineSpacing(3)', line)
        self.assertIn('.lineLimit(nil)', line)
        self.assertNotIn('maxHeight: rowHeight', line)
        breaker = (ROOT / 'packages/TinytuneKit/Sources/DesignSystem/LyricLineBreaker.swift').read_text()
        self.assertIn('LyricMeasure(document: document, width: proxy.size.width, size: currentSize)', source)
        for font in ['NSFont', 'UIFont']:
            self.assertIn(f'{font}.systemFont(ofSize: size, weight: .semibold)', breaker)
        self.assertIn('static let visibleLineCount = 7', source)

    def test_now_playing_heading_uses_platform_metrics(self):
        source = (ROOT / 'apps/Shared/PlayerViews.swift').read_text()
        player = source.split('struct NowPlayingView: View', 1)[1].split('struct QueueView: View', 1)[0]
        iphone, mac = player.split('#else', 1)
        self.assertIn('private var songTitleSize = 28.0', mac)
        self.assertIn('private var artistSize = 17.0', mac)
        self.assertIn('private var songTitleSize = 32.0', iphone)
        self.assertIn('private var artistSize = 19.0', iphone)
        self.assertIn('detail.frame(minWidth: 300, maxWidth: 428, maxHeight:', player)
        heading = player.split('private var songHeading: some View', 1)[1].split('private var feedback:', 1)[0]
        self.assertIn('.font(.system(size: songTitleSize, weight: .bold))', heading)
        self.assertIn('.font(.system(size: artistSize))', heading)
