"""Guard the two native languages, including the formatting arguments used by SwiftUI."""
import json
from pathlib import Path
import re
import unittest


ROOT = Path(__file__).resolve().parents[2]
APPS = ROOT / 'apps'
HAN = re.compile(r'[\u3400-\u9fff]')


def arguments(text):
    return sorted((int(position or index), kind) for index, (position, kind) in
                  enumerate(re.findall(r'%(?:(\d+)\$)?(lld|@)', text), start=1))


class AppLocalizationTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.catalog = json.loads((APPS / 'Shared/Localizable.xcstrings').read_text())

    def test_catalog_has_complete_chinese_and_english_with_compatible_formats(self):
        self.assertEqual(self.catalog['sourceLanguage'], 'en')
        for key, entry in self.catalog['strings'].items():
            with self.subTest(key=key):
                self.assertNotRegex(key, HAN)
                locales = entry['localizations']
                chinese = locales['zh-Hans']['stringUnit']
                self.assertEqual(chinese['state'], 'translated')
                self.assertTrue(chinese['value'].strip())
                self.assertEqual(arguments(key), arguments(chinese['value']))
                if key not in {'%@ · %@', 'Aa', 'HEX', 'RRGGBB'}:
                    self.assertRegex(chinese['value'], HAN)
                if 'en' in locales:
                    english = locales['en']
                    variants = english.get('variations', {}).get('plural')
                    if variants:
                        self.assertTrue({'one', 'other'}.issubset(variants))
                    for unit in variants.values() if variants else [english]:
                        value = unit['stringUnit']['value']
                        self.assertNotRegex(value, HAN)
                        self.assertEqual(arguments(key), arguments(value))

    def test_no_untranslated_native_labels(self):
        exceptions = {'听页', '简体中文', '上首软糖体', '听页歌单.json'}
        for path in APPS.rglob('*.swift'):
            for line_no, line in enumerate(path.read_text().splitlines(), 1):
                for literal in re.findall(r'"([^"\n]*)"', line.split('//')[0]):
                    if HAN.search(literal):
                        self.assertIn(literal, exceptions, f'{path.name}:{line_no}')
        self.assertEqual(self.catalog['strings']['Language']['localizations']['zh-Hans']['stringUnit']['value'], '语言')

    def test_static_user_facing_keys_are_present(self):
        keys = self.catalog['strings']
        pattern = re.compile(r'(?:Text|Button|Label|Toggle|Picker|Menu|Section|TextField|ProgressView|'
                             r'AppLanguage\.text|LocalizedStringKey|\.accessibilityLabel|\.navigationTitle|'
                             r'\.alert|\.help|\.confirmationDialog|String\(localized:)'
                             r'(?:\(| )"([^"\\]+)"')
        for path in APPS.rglob('*.swift'):
            for key in pattern.findall(path.read_text()):
                if key.strip() and re.search('[a-zA-Z]', key):
                    self.assertIn(key, keys, f'{path.name}: {key}')

    def test_detached_presentations_use_the_active_app_language(self):
        # A macOS popover can otherwise inherit the system locale instead of the parent window.
        source = (APPS / 'Shared/SourceViews.swift').read_text()
        removal = source.split('func removalPopover', 1)[1].split('struct RemovalConfirmation', 1)[0]
        self.assertIn(r'.environment(\.locale, AppLanguage.locale)', removal)
        for file in ['Shared/PhoneActionPopover.swift', 'macOS/FloatingLyricsWindow.swift']:
            self.assertIn(r'.environment(\.locale, AppLanguage.locale)', (APPS / file).read_text())
