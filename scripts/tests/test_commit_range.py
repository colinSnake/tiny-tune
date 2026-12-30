"""Exercise the same Git objects and CLI used by the push and pull-request jobs."""
import os
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest


CHECK = Path(__file__).resolve().parents[1] / "check_commit.py"
GOOD = "fix(library): 修复路径检查\n\n测试夹具。未执行构建。"


class CommitRangeTests(unittest.TestCase):
    def setUp(self):
        repo = tempfile.TemporaryDirectory()
        self.addCleanup(repo.cleanup)
        self.root = Path(repo.name)
        self.env = {k: v for k, v in os.environ.items() if not k.startswith("GIT_")}
        self.env.update(GIT_CONFIG_NOSYSTEM="1", GIT_CONFIG_GLOBAL=os.devnull)
        self.git("init", "-q")
        self.git("config", "user.name", "Test")
        self.git("config", "user.email", "fixture@example.invalid")
        self.base = self.revision("initial", message="legacy history")

    def git(self, *args):
        return subprocess.check_output(["git", *args], cwd=self.root, env=self.env, text=True).strip()

    def revision(self, path, *parents, message=GOOD, content="fixture\n"):
        self.git("read-tree", parents[0] if parents else "--empty")
        if content is None:
            self.git("update-index", "--force-remove", "--", path)
        else:
            (self.root / path).write_text(content)
            self.git("add", "-f", "--", path)
        tree = self.git("write-tree")
        return self.git("commit-tree", tree, *(arg for parent in parents for arg in ("-p", parent)), "-m", message)

    def check(self, head, *options):
        return subprocess.run([sys.executable, "-B", str(CHECK), "--revision", head, *options],
                              cwd=self.root, env=self.env, capture_output=True, text=True)

    def test_earlier_private_file_is_rejected_even_when_removed_before_tip(self):
        early = self.revision(".env.local", self.base)
        end = self.revision(".env.local", early, content=None)
        self.check(end).check_returncode()
        result = self.check(end, "--base", self.base)
        self.assertNotEqual(result.returncode, 0)
        self.assertIn(".env.local", result.stderr)
        self.assertIn(early[:8], result.stderr)

    def test_merge_exempts_generated_message_only_and_inspects_all_parents_in_range(self):
        left = self.revision("left", self.base)
        right = self.revision("right", self.base)
        merge = self.revision("right", left, right, message="Merge feature")
        self.check(merge, "--base", self.base).check_returncode()
        private = self.revision("leaked.p12", left, right, message="Merge feature")
        for args in [(), ("--base", self.base)]:
            result = self.check(private, *args)
            self.assertNotEqual(result.returncode, 0)
            self.assertIn("leaked.p12", result.stderr)
        bad_parent = self.revision("right", self.base, message="oops")
        merged = self.revision("right", left, bad_parent, message="Merge feature")
        self.assertIn(bad_parent[:8], self.check(merged, "--base", self.base).stderr)

    def test_branch_creation_excludes_legacy_default_branch_and_checks_new_commits(self):
        self.git("update-ref", "refs/remotes/origin/main", self.base)
        options = ("--base", "0" * 40, "--default-branch", "main")
        self.check(self.revision("new", self.base), *options).check_returncode()
        private = self.revision(".env", self.base)
        self.assertIn(".env", self.check(self.revision("ok", private), *options).stderr)

    def test_whitespace_in_early_commit_and_unresolvable_base_fail_closed(self):
        bad = self.revision("text", self.base, content="bad  \n")
        fixed = self.revision("text", bad)
        result = self.check(fixed, "--base", self.base)
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("text", result.stdout + result.stderr)
        self.assertNotEqual(self.check(fixed, "--base", "no-such-base").returncode, 0)
