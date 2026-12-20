"""Build a disposable Flutter host and intercept WinSparkle before execution."""
import argparse
import json
import os
from pathlib import Path
import platform
import subprocess
import tempfile

KIT = Path(__file__).resolve().parents[2]
SDK = ["dart", "pub", "global", "run", "fvm:main"]

# WinSparkle invokes this callback on a native thread. Returning 1 consumes
# the verified bytes without starting a process or calling ShellExecute.
CAPTURE = """
#include <atomic>
static std::atomic<int> captured{0};
extern "C" __declspec(dllexport) int __cdecl kit_capture(const wchar_t*) {
  ++captured;
  return 1;
}
extern "C" __declspec(dllexport) int __cdecl kit_captured() {
  return captured.load();
}
"""


def prepare(app, local):
    sdk = ["fvm"] if local else SDK

    def run(cwd, *args):
        subprocess.run([*sdk, *args], cwd=cwd, check=True)

    run(KIT, "flutter", "create", "--no-pub", "--empty", "--platforms=windows",
        "--project-name=kit_win_probe", app)
    (app / ".fvmrc").write_bytes((KIT / ".fvmrc").read_bytes())
    (app / "pubspec.yaml").write_text(f"""name: kit_win_probe
publish_to: none
version: 1.0.0+1
environment:
  sdk: ^3.14.0
dependencies:
  flutter:
    sdk: flutter
  flutter_update_kit:
    path: {json.dumps(KIT.as_posix())}
  auto_updater: 2.0.0
  auto_updater_platform_interface: 2.0.0
  auto_updater_winsparkle: 1.0.0
  ffi: ^2.2.0
  pub_semver: ^2.2.0
  xml: ^7.2.0
  cryptography: ^2.9.0
  http: ^1.6.0
dev_dependencies:
  flutter_lints: ^6.0.0
""")
    with (app / "windows/runner/main.cpp").open("a") as source:
        source.write(CAPTURE)
    # Only the disposable copy changes. The public adapter keeps its
    # interactive native dialog and requires HTTPS in production.
    sample = (KIT / "doc/examples/winsparkle.dart.in").read_text()
    for old, new in [
        ("await native.setFeedURL(feed.toString());",
         "await native.setFeedURL(feed.replace(scheme: 'http').toString());"),
        ("await native.checkForUpdates(inBackground: false);",
         "await native.checkForUpdatesAndInstall();"),
    ]:
        if sample.count(old) != 1:
            raise ValueError("Review the updated host sample before running this probe")
        sample = sample.replace(old, new)
    (app / "lib/migration.dart").write_text(sample)
    (app / "lib/main.dart").write_bytes(Path(__file__).with_suffix(".dart.in").read_bytes())
    run(app, "flutter", "pub", "get", *(["--offline"] if local else []))
    run(app, "dart", "analyze", "--fatal-infos", "lib")
    if local:
        return
    run(app, "flutter", "build", "windows", "--release", "--no-pub")
    bundle = app / "build/windows/x64/runner/Release"
    for name in ["WinSparkle.dll", "auto_updater_winsparkle_plugin.dll"]:
        if not (bundle / name).is_file():
            raise RuntimeError(f"Missing {name}")
    for case in ["damaged", "valid"]:
        phase = app / f"{case}.json"
        result = subprocess.run(
            [bundle / "kit_win_probe.exe"], cwd=app, timeout=90,
            env=dict(os.environ, KIT_WIN_CASE=case, KIT_WIN_RESULT=str(phase)),
        )
        observed = json.loads(phase.read_text()) if phase.exists() else {}
        print(case, observed, flush=True)
        if result.returncode or observed.get("passed") is not True:
            raise RuntimeError(f"WinSparkle probe failed for {case}")


if __name__ == "__main__":
    cli = argparse.ArgumentParser(description=__doc__)
    cli.add_argument("--prepare-only", action="store_true",
                     help="Create and analyze locally without running any native code")
    args = cli.parse_args()
    if not args.prepare_only and (
        platform.system() != "Windows"
        or os.environ.get("GITHUB_ACTIONS") != "true"
        or os.environ.get("RUNNER_ENVIRONMENT") != "github-hosted"
        or not os.environ.get("RUNNER_TEMP")
    ):
        cli.error("Use a disposable GitHub-hosted Windows runner")
    root = None if args.prepare_only else os.environ["RUNNER_TEMP"]
    with tempfile.TemporaryDirectory(prefix="kit-winsparkle-", dir=root) as work:
        prepare(Path(work) / "app", args.prepare_only)
