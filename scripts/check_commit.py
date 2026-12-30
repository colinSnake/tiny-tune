"""Check the staged index locally and every newly reachable commit in CI."""
import argparse
from pathlib import Path, PurePosixPath
import re
import subprocess

TITLE = re.compile(r"(feat|fix|refactor|perf|test|docs|build|ci|chore|revert)"
                   r"\([a-z]+(?:-[a-z]+)*\): (?=.*[\u3400-\u9fff])\S.*")
PRIVATE = {".local", ".build-output", ".build", "deriveddata", "xcuserdata",
           "node_modules", ".playwright-cli", "tinytune-ios-signing.xcconfig"}
FIXTURES = ("tests/fixtures/", "packages/tinytunekit/tests/librarytests/fixtures/")
AUDIO = {".mp3", ".flac", ".aac", ".m4a", ".wav", ".lrc"}


def validate(message, paths):
    if message is not None:
        yield from message_errors(message)
    yield from path_errors(paths)


def message_errors(message):
    lines = [line for line in message.splitlines() if not line.startswith("#")]
    if not lines or not TITLE.fullmatch(lines[0]):
        yield "提交标题示例：fix(playback): 修复暂停后的续播"
    if not any(line.strip() for line in lines[1:]):
        yield "请在正文说明原因、修改范围和实际验证情况"


def path_errors(paths):
    for name in paths:
        path = PurePosixPath(name.lower())
        if (PRIVATE.intersection(path.parts) or path.parts[:3] == ("tools", "lyricsworkbench", "dist")
                or path.suffix in {".mobileprovision", ".p12", ".p8", ".pem", ".key", ".ipa", ".xcuserstate"}
                or (path.name == ".env" or path.name.startswith(".env.")) and path.name != ".env.example"
                or path.suffix in AUDIO and not name.lower().startswith(FIXTURES)):
            yield f"请移出私有文件、曲库或构建产物：{name}"


def git(*args):
    return subprocess.check_output(["git", *args])


def check_diff(diff, message, label):
    names = git(*diff, "--no-renames", "--name-only", "--diff-filter=ACMRT", "-z").decode().split("\0")
    errors = list(validate(message, filter(None, names)))
    if errors:
        raise SystemExit(label + "\n" + "\n".join(errors))
    whitespace = subprocess.run(["git", *diff, "--check"], capture_output=True, text=True)
    if whitespace.returncode:
        raise SystemExit(label + "\n" + ((whitespace.stdout or whitespace.stderr).strip() or "git diff --check 失败"))


def resolve(ref):
    return git("rev-parse", "--verify", "--end-of-options", ref + "^{commit}").decode().strip()


def check_revision(sha):
    parents = git("show", "-s", "--format=%P", sha).decode().split()
    message = None if len(parents) > 1 else git("show", "-s", "--format=%B", sha).decode()
    # Compare merges with the first parent, including files created during resolution.
    diff = ["diff", parents[0], sha] if parents else ["diff-tree", "--root", "-r", "--no-commit-id", sha]
    check_diff(diff, message, sha[:12])


def check_range(base, head, default_branch=None):
    if git("rev-parse", "--is-shallow-repository").strip() == b"true":
        raise SystemExit("提交范围检查需要完整 Git 历史")
    if base in ("0" * 40, "0" * 64):
        base = git("merge-base", head, resolve("refs/remotes/origin/" + default_branch)).decode().strip() if default_branch else None
    else:
        base = resolve(base)
    revisions = git("rev-list", "--reverse", head, *(["^" + base] if base else []))
    for sha in revisions.decode().splitlines():
        check_revision(sha)
    if base:
        check_diff(["diff", base, head], None, f"{base[:12]}..{head[:12]}")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    mode = parser.add_mutually_exclusive_group(required=True)
    mode.add_argument("message", nargs="?", type=Path)
    mode.add_argument("--revision")
    parser.add_argument("--base")
    parser.add_argument("--default-branch", help="Base for the first push of a new branch")
    args = parser.parse_args()
    if args.base is not None and not args.revision:
        parser.error("--base 需要 --revision")
    try:
        if args.message:
            check_diff(["diff", "--cached"], args.message.read_text(), "暂存区")
        elif args.base is not None:
            check_range(args.base, resolve(args.revision), args.default_branch)
        else:
            check_revision(resolve(args.revision))
    except subprocess.CalledProcessError as error:
        raise SystemExit(f"无法验证 Git 历史，检查已停止：{error}")
