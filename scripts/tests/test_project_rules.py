import fcntl
import os
from pathlib import Path
import re
import subprocess
import sys
import tempfile
import unittest
from unittest.mock import patch

from scripts import check_commit, native_build

ROOT = Path(__file__).resolve().parents[2]


def forbidden_imports(source):
    return re.findall(r'\bimport\s+(?:(?:struct|class|enum|protocol|func|var|let|typealias)\s+)?'
                      r'(SwiftUI|SwiftData|AVFoundation)\b', re.sub(r'//[^\n]*|/\*.*?\*/', ' ', source, flags=re.S))


def slug(title):
    return ''.join(c for c in title.strip().lower() if c.isalnum() or c in ' -_').replace(' ', '-')


def broken_links(path):
    for link in re.findall(r'\]\(([^)]+)\)', path.read_text()):
        if '://' in link or link.startswith('mailto:'):
            continue
        name, _, anchor = link.partition('#')
        dest = path.parent / name if name else path
        if not dest.exists() or (anchor and dest.suffix == '.md' and anchor not in {
            slug(h) for h in re.findall(r'^#+ (.+)$', dest.read_text(), re.M)
        }):
            yield link


class ProjectRules(unittest.TestCase):
    def test_domain_has_no_ui_storage_or_media_imports(self):
        self.assertEqual(forbidden_imports('// import SwiftUI\n@preconcurrency import AVFoundation\n'
                                          'import struct SwiftUI.Color\nimport SwiftData'),
                         ['AVFoundation', 'SwiftUI', 'SwiftData'])
        for path in (ROOT / 'packages/TinytuneKit/Sources/Domain').rglob('*.swift'):
            self.assertFalse(forbidden_imports(path.read_text()), f'{path}: 在平台适配层引入框架，Domain 只接收值')

    def test_relative_document_links_and_anchors(self):
        paths = [*ROOT.glob('*.md'), *(ROOT / 'docs').rglob('*.md'), *(ROOT / 'tools/LyricsWorkbench').glob('*.md')]
        for path in paths:
            self.assertEqual(list(broken_links(path)), [], str(path))
        with tempfile.TemporaryDirectory() as tmp:
            doc = Path(tmp) / 'index.md'
            doc.write_text('# 标题\n[ok](#标题) [lost](#已删除) [missing](missing.md)')
            self.assertEqual(list(broken_links(doc)), ['#已删除', 'missing.md'])

    def test_commit_message_and_protected_paths(self):
        good = 'fix(my-app): 修复导入\n\n保留原文件。未执行真机验证。'
        for bad in ['fix：随便改', 'fix(A): 修复\n正文', 'other(ui): 修复\n正文', 'fix(ui): test\nbody', good.splitlines()[0]]:
            self.assertTrue(list(check_commit.validate(bad, [])), bad)
        self.assertFalse(list(check_commit.validate(good, ['tools/LyricsWorkbench/.env.example',
                                                           'tests/Fixtures/Lyrics/timeline.lrc'])))
        for name in ['tools/LyricsWorkbench/.env.local', 'music/song.MP3', 'music/Fixtures/private.wav', '.build-output/a.log',
                     'tools/LyricsWorkbench/dist/server/index.js', 'profiles/dev.p12', 'a/.local/b']:
            self.assertTrue(list(check_commit.validate(good, [name])), name)
        with tempfile.TemporaryDirectory() as tmp:
            def invoke(*args):
                return subprocess.run(args, cwd=tmp, capture_output=True, text=True,
                                      env={k: v for k, v in os.environ.items() if not k.startswith('GIT_')})
            msg = Path(tmp) / 'message'
            msg.write_text(good)
            hook = [sys.executable, '-B', str(ROOT / 'scripts/check_commit.py'), str(msg)]
            invoke('git', 'init', '-q').check_returncode()
            invoke('git', 'add', 'message').check_returncode()
            invoke(*hook).check_returncode()
            (Path(tmp) / '.env').touch()
            invoke('git', 'add', '-f', '.env').check_returncode()
            self.assertIn('.env', invoke(*hook).stderr)


class BuildGuard(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.root = Path(temp.name).resolve()
        self.target = self.root / 'macOS'
        self.target.mkdir()
        (self.target / native_build.MARKER).write_text(str(self.target))
        self.product = self.target / 'Build'
        self.product.mkdir()
        self.file = self.product / 'old'
        self.file.write_text('fixture')

    def test_clean_is_targeted_and_refuses_busy_outputs(self):
        sibling = self.root / 'iOSSimulator'
        sibling.mkdir()
        with patch.object(native_build, 'idle', side_effect=RuntimeError('busy')):
            with self.assertRaises(RuntimeError):
                native_build.run(self.root, 'macOS', True)
        self.assertTrue(self.file.exists())
        with patch.object(native_build, 'idle'):
            native_build.run(self.root, 'macOS', True)
        self.assertFalse(self.target.exists())
        self.assertTrue(sibling.exists())

    def test_real_build_lock_and_open_file_block_cleanup(self):
        with (self.root / '.macOS.lock').open('w') as lock:
            fcntl.flock(lock, fcntl.LOCK_EX)
            with self.assertRaises(BlockingIOError):
                native_build.run(self.root, 'macOS', True)
        with self.file.open():
            with self.assertRaisesRegex(RuntimeError, '占用'):
                native_build.run(self.root, 'macOS', True)
        self.assertEqual(self.file.read_text(), 'fixture')
        native_build.run(self.root, 'macOS', True)
        self.assertFalse(self.target.exists())

    def test_cleanup_stops_for_other_owners_and_symlinks(self):
        for name in ['.local', '验收记录', 'preview.ipa']:
            (self.target / name).touch()
            with self.assertRaises(RuntimeError):
                native_build.clean(self.target)
            (self.target / name).unlink()
        (self.target / native_build.MARKER).unlink()
        with self.assertRaises(RuntimeError):
            native_build.clean(self.target)
        (self.root / 'iOSSimulator').symlink_to(self.target)
        with self.assertRaises(RuntimeError):
            native_build.run(self.root, 'iOSSimulator', True)
        self.assertEqual(self.file.read_text(), 'fixture')

    def test_clean_precedes_build_and_uses_one_directory(self):
        with patch.object(native_build, 'idle'), patch.object(native_build.subprocess, 'run') as run:
            def check(args, **kwargs):
                self.assertFalse(self.file.exists())
                self.assertIn(str(self.target), args)
                self.assertIn('-derivedDataPath', args)
            run.side_effect = check
            native_build.run(self.root, 'macOS')
            run.assert_called_once()
        self.assertIn('--scratch-path', native_build.command('TinytuneKit', self.target, None))
