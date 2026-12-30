import fcntl
import os
from pathlib import Path
import re
import subprocess
import sys
import tempfile
import unittest
from unittest.mock import patch

from scripts import native_build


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
