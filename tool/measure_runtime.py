"""Compare release apps built with the full plugin and its runtime export."""
import json
from pathlib import Path
from statistics import median
import subprocess
import sys
from tempfile import TemporaryDirectory
import time

ROOT = Path(__file__).resolve().parents[1]
MAIN = """
import 'dart:async';
import 'dart:io';
import 'package:flutter/widgets.dart';
import 'package:flutter_update_kit/setup.dart';

class Feed extends PlatformDriver {
  @override
  Future<PlatformOffer?> check() => Completer<PlatformOffer?>().future;
  @override
  Future<bool> apply(PlatformOffer offer, {required bool immediate}) async => false;
}

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  final session = FlutterUpdateKit.setup(
    version: '1.0.0', updates: PlatformUpdates.withDriver(Feed()),
  );
  runApp(const SizedBox.shrink());
  await WidgetsBinding.instance.waitUntilFirstFrameRasterized;
  stdout.writeln('frame ${session.status.operation.name}');
  await stdout.flush();
  exit(0);
}
"""


def measure(tmp, kit, sdk, label):
    app = tmp / label
    subprocess.run([sdk, "create", "--no-pub", "--platforms=macos",
                    "--project-name", "kit_measure", app], check=True, stdout=subprocess.DEVNULL)
    (app / "pubspec.yaml").write_text(json.dumps(dict(
        name="kit_measure", publish_to="none", version="1.0.0+1",
        environment={"sdk": "^3.14.0"},
        dependencies={"flutter": {"sdk": "flutter"}, "flutter_update_kit": {"path": str(kit)}})))
    (app / "lib/main.dart").write_text(MAIN)
    subprocess.run([sdk, "pub", "get", "--offline"], cwd=app, check=True, stdout=subprocess.DEVNULL)
    packages = json.loads((app / ".dart_tool/package_config.json").read_text())["packages"]
    start = time.monotonic()
    subprocess.run([sdk, "build", "macos", "--release", "--no-pub"], cwd=app,
                   check=True, timeout=900, stdout=subprocess.DEVNULL)
    elapsed = time.monotonic() - start
    bundle = app / "build/macos/Build/Products/Release/kit_measure.app"
    binary = bundle / "Contents/MacOS/kit_measure"
    code = bundle / "Contents/Frameworks/App.framework/App"
    sizes = sum(item.stat().st_size for item in bundle.rglob("*")
                if item.is_file() and not item.is_symlink())
    launches = []
    for _ in range(7):
        start = time.monotonic()
        child = subprocess.run([binary], check=True, timeout=30, capture_output=True)
        launches.append(round((time.monotonic() - start) * 1000, 1))
        if b"frame checking" not in child.stdout:
            raise RuntimeError(f"Frame failed with a stalled check: {child.stdout!r}")
    print(json.dumps(dict(profile=label, dependencies=len(packages)-1,
                          buildSeconds=round(elapsed, 2), bytes=sizes, appCode=code.stat().st_size,
                          launchToExitMs=launches, medianMs=median(launches))), flush=True)


if __name__ == "__main__":
    if sys.platform != "darwin":
        raise SystemExit("Run on macOS with a provisioned Flutter and Xcode toolchain.")
    with TemporaryDirectory(prefix="kit-runtime-") as folder:
        tmp = Path(folder)
        runtime = tmp / "runtime"
        version = json.loads((ROOT / ".fvmrc").read_text())["flutter"]
        sdk = Path.home() / "fvm/versions" / version / "bin/flutter"
        subprocess.run(["fvm", "dart", "run", "tool/export_runtime.dart", runtime],
                       cwd=ROOT, check=True)
        for kit, label in [(ROOT, "full"), (runtime, "minimal")]:
            measure(tmp, kit, sdk, label)
