"""Run a clean native build, owning only the selected scratch/DerivedData directory."""
import argparse
import fcntl
import os
from pathlib import Path
import platform
import shutil
import subprocess

ROOT = Path(__file__).resolve().parents[1]
TARGETS = {
    "TinytuneKit": None,
    "macOS": f"platform=macOS,arch={platform.machine()}",
    "iPhoneOS": "generic/platform=iOS",
    "iOSSimulator": "generic/platform=iOS Simulator",
}
MARKER = ".tinytune-build"
PRODUCTS = {"Build", "Index.noindex", "Logs", "ModuleCache.noindex", "SourcePackages",
            "SDKStatCaches.noindex", "SDKExplicitPrecompiledModules", "CompilationCache.noindex", "info.plist",
            "BuildProfile", "SymbolCache", "TextBasedInstallAPI", ".DS_Store"}
SWIFT = {"artifacts", "checkouts", "repositories", "workspace-state.json", "build.db",
         "debug.yaml", "release.yaml", "debug", "release", "plugins", ".DS_Store", ".lock", "manifest.pif", "out",
         "CACHEDIR.TAG", ".buildSystem_debug", ".buildSystem_release"}


def idle(path):
    # Check processes even between compiler invocations when no file is open.
    ps = subprocess.check_output(["ps", "-axo", "command="], text=True, errors="replace")
    if any(str(path) in line and Path(line.split()[0]).name in
           {"swift", "swift-test", "swift-build", "swiftc", "swift-frontend", "xcodebuild", "XCBBuildService"}
           for line in ps.splitlines() if line.strip()):
        raise RuntimeError(f"有构建进程使用 {path}")
    result = subprocess.run(["lsof", "-nP", "-t", "+D", str(path)], capture_output=True)
    if result.returncode != 1 or result.stdout or result.stderr:
        raise RuntimeError(f"目录被占用或无法确定是否空闲，未清理 {path}")


def clean(path):
    if path.is_symlink():
        raise RuntimeError(f"拒绝清理符号链接 {path}")
    if not path.exists():
        return
    if not path.is_dir() or path.is_mount():
        raise RuntimeError(f"非构建目录 {path}")
    entries = {item.name for item in path.iterdir()}
    if entries:
        marker = path / MARKER
        if marker.is_symlink() or not marker.is_file() or marker.read_text() != str(path):
            raise RuntimeError(f"目录未经本脚本标记，请核对后移走旧产物 {path}")
        allowed = SWIFT if path.name == "TinytuneKit" else PRODUCTS
        unknown = entries - allowed - {MARKER}
        if path.name == "TinytuneKit":
            unknown = {x for x in unknown if not x.endswith("-apple-macosx")}
        if unknown:
            raise RuntimeError(f"保留未知文件 {path} 下的 {sorted(unknown)}")
    idle(path)
    shutil.rmtree(path)
    if path.exists():
        raise RuntimeError(f"未清理完毕 {path}")


def command(target, path, filters):
    if target == "TinytuneKit":
        cmd = ["swift", "test", "--package-path", "packages/TinytuneKit", "--scratch-path", str(path)]
        return cmd + (["--filter", filters] if filters else [])
    scheme = "Tinytune-macOS" if target == "macOS" else "Tinytune-iOS"
    return ["xcodebuild", "-workspace", "tinytune.xcworkspace", "-scheme", scheme,
            "-destination", TARGETS[target], "-derivedDataPath", str(path),
            *([] if target == "macOS" else ["CODE_SIGNING_ALLOWED=NO"]), "build"]


def run(root, target, clean_only=False, filters=None):
    if target not in TARGETS:
        raise ValueError(f"未知目标 {target}")
    root = root.absolute()
    if ".." in root.parts or root.resolve() != root:
        raise RuntimeError(f"请使用不含链接的构建目录 {root}")
    root.mkdir(parents=True, exist_ok=True)
    path = root / target
    # A per-target lock covers both cleanup and build. Different targets remain independent.
    fd = os.open(root / f".{target}.lock", os.O_CREAT | os.O_RDWR | os.O_NOFOLLOW, 0o600)
    with os.fdopen(fd, "r+") as lock:
        fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
        clean(path)
        if clean_only:
            return
        path.mkdir()
        (path / MARKER).write_text(str(path))
        subprocess.run(command(target, path, filters), cwd=ROOT, check=True)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("target", nargs="?", choices=[*TARGETS, "all"], default="all")
    parser.add_argument("--clean-only", action="store_true")
    parser.add_argument("--filter", help="Swift test filter for TinytuneKit")
    args = parser.parse_args()
    if args.filter and (args.target != "TinytuneKit" or args.clean_only):
        parser.error("--filter 仅用于 TinytuneKit 测试")
    try:
        for name in TARGETS if args.target == "all" else [args.target]:
            run(Path(os.getenv("TINYTUNE_BUILD_DIR") or ROOT / ".build-output"), name, args.clean_only, args.filter)
    except (OSError, RuntimeError, subprocess.CalledProcessError) as error:
        raise SystemExit(str(error))
