import unittest
from pathlib import Path

SHARED = Path(__file__).resolve().parents[2] / 'apps/Shared'


class MacControlStyleTests(unittest.TestCase):
    def test_volume_and_playback_share_the_native_dot_cell(self):
        player = (SHARED / 'PlayerViews.swift').read_text()
        for control in ('VerticalVolumeSlider', 'PlaybackDotSlider'):
            mac = player.split(f'private struct {control}: NSViewRepresentable', 1)[1]
            self.assertIn('slider.cell = MacDotSliderCell()', mac.split('func updateNSView', 1)[0])

    def test_all_shared_scroll_views_use_the_tuned_indicator(self):
        for file in SHARED.glob('*.swift'):
            if file.name == 'TinytuneApp.swift':
                source = file.read_text().split('struct TuneScrollView<', 1)[0]
            else:
                source = file.read_text()
            self.assertNotRegex(source, r'\bScrollView\s*(?:\{|\()', file.name)
