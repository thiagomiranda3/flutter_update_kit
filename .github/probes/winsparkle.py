"""Build a disposable Flutter host and intercept WinSparkle before execution."""
import argparse
import json
import os
from pathlib import Path
import platform
import statistics
import time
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
    editor = (KIT / ".github/probes/frame.dart").read_text(encoding="utf-8")
    editor = editor[editor.index("Future<void> _renderEditor("):]
    probe = Path(__file__).with_suffix(".dart.in").read_text(encoding="utf-8")
    (app / "lib/main.dart").write_text(probe + "\n" + editor, encoding="utf-8")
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

    if os.environ.get("GITHUB_EVENT_NAME") == "workflow_dispatch":
        measure(app, bundle / "kit_win_probe.exe")


def measure(app, executable):
    trials = {"kit": [], "auto_updater": []}
    for index in range(6):
        for name in (reversed(trials) if index % 2 else trials):
            root = app / f"{name}-{index}"
            root.mkdir()
            marker = root / "first-frame"
            result = root / "result.json"
            env = dict(os.environ, KIT_WIN_CASE=name, KIT_WIN_RESULT=str(result))
            start = time.perf_counter()
            with subprocess.Popen([executable], cwd=app, env=env) as process:
                try:
                    while not marker.exists() and time.perf_counter() - start < 15:
                        if process.poll() is not None:
                            break
                        time.sleep(0.002)
                    elapsed = round((time.perf_counter() - start) * 1000, 1)
                    status = process.wait(timeout=10)
                finally:
                    if process.poll() is None:
                        process.kill()
            observed = json.loads(result.read_text()) if result.exists() else {}
            if (status or observed.get("stalled") is not True
                    or observed.get("adapter") != name or marker.read_text() != "1.0.0"
                    or not observed["peakRssBytes"] > 0):
                raise RuntimeError(f"Stalled feed failed: {name} {observed}")
            trials[name].append((elapsed, observed["peakRssBytes"]))
    for name, rows in trials.items():
        times, memory = zip(*rows)
        print(json.dumps(dict(adapter=name, frameMs=times, peakRssBytes=memory,
                              medianMs=statistics.median(times))), flush=True)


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
