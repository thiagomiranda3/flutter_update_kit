"""Build disposable macOS runners and exercise signed staging with bounded space."""
import json
from pathlib import Path
import random
import re
import resource
import select
import signal
import statistics
import subprocess
import tempfile
import time

ROOT = Path(__file__).resolve().parents[1]
SDK = Path.home() / "fvm/versions" / json.loads((ROOT / ".fvmrc").read_text())["flutter"] / "bin"
ENTRY = """
import 'dart:io';
import 'package:flutter/widgets.dart';

@pragma('vm:never-inline')
int transform(int input) => input * FACTOR;
const table = <int>[TABLE];

Future<void> main() async {
  final binding = WidgetsFlutterBinding.ensureInitialized();
  final index = DateTime.now().microsecondsSinceEpoch % table.length;
  runApp(Directionality(textDirection: TextDirection.ltr,
    child: Text('Update Kit study ${transform(table[index])}')));
  await binding.waitUntilFirstFrameRasterized;
  stdout.writeln('first-frame');
  await stdout.flush();
  exit(0);
}
"""


def sample(command, marker):
    started = time.perf_counter()
    process = subprocess.Popen(command, stdout=subprocess.PIPE, stderr=subprocess.PIPE)
    if not select.select([process.stdout], [], [], 30)[0]:
        process.kill()
        process.wait()
        raise TimeoutError("No result within 30 seconds")
    output = process.stdout.readline()
    elapsed = round((time.perf_counter() - started) * 1000, 2)
    _, error = process.communicate(timeout=30)
    if process.returncode or marker not in output:
        raise RuntimeError(error.decode())
    if marker == b"first-frame":
        return elapsed, int(re.search(rb"(\d+)\s+maximum resident set size", error)[1])
    return elapsed, json.loads(output)


def restrict_file_size():
    # Child-only filesystem write error. No volume gets filled.
    signal.signal(signal.SIGXFSZ, signal.SIG_IGN)
    resource.setrlimit(resource.RLIMIT_FSIZE, (4096, 4096))


def measure(root):
    app = root / "kit_layout"
    cli = root / "cli"
    subprocess.run([SDK / "dart", "build", "cli", "--target=tool/measure_runner.dart",
                    f"--output={cli}"], cwd=ROOT, check=True, stdout=subprocess.DEVNULL)
    runner = cli / "bundle/bin/measure_runner"
    subprocess.run([SDK / "flutter", "create", "--no-pub", "--platforms=macos", app],
                   check=True, stdout=subprocess.DEVNULL)
    (app / "pubspec.yaml").write_text(json.dumps(dict(
        name="kit_layout", publish_to="none", version="1.0.0+1",
        environment={"sdk": "^3.14.0"}, dependencies={"flutter": {"sdk": "flutter"}})))
    subprocess.run([SDK / "flutter", "pub", "get", "--offline"], cwd=app,
                   check=True, stdout=subprocess.DEVNULL)
    bundle = app / "build/macos/Build/Products/Release/kit_layout.app"
    binary = bundle / "Contents/MacOS/kit_layout"
    image = bundle / "Contents/Frameworks/App.framework/Versions/A/App"
    rng = random.Random(42)
    for label, factor, count in [("base", 3, 8), ("constant", 5, 8), ("layout", 5, 32768)]:
        table = ",".join(map(str, range(count))) if count == 8 else ",".join(
            str(rng.randrange(1 << 31)) for _ in range(count))
        (app / "lib/main.dart").write_text(ENTRY.replace("FACTOR", str(factor)).replace("TABLE", table))
        subprocess.run([SDK / "flutter", "build", "macos", "--release", "--no-pub"],
                       cwd=app, check=True, timeout=300, stdout=subprocess.DEVNULL)
        # Reseal the disposable outer bundle after Xcode updates App.framework.
        subprocess.run(["codesign", "--force", "--sign", "-",
                        "--preserve-metadata=entitlements,flags", bundle], check=True)
        subprocess.run(["codesign", "--verify", "--strict", "--deep", bundle], check=True)
        target = root / label
        target.write_bytes(image.read_bytes())
        launches = [sample(["/usr/bin/time", "-l", binary], b"first-frame") for _ in range(7)]
        frames = [frame for frame, _ in launches]
        report = dict(case=label, image=target.stat().st_size, frameMs=frames,
                      medianFrameMs=statistics.median(frames), framePeakRss=max(rss for _, rss in launches))
        if label != "base":
            state = root / (label + "-fixture")
            subprocess.run([runner, state, root / "base", target], check=True)
            command = [runner, state, "--pressure"]
            failed = subprocess.run(command, preexec_fn=restrict_file_size,
                                    capture_output=True, timeout=30)
            if failed.returncode == 0 or b"errno = 27" not in failed.stderr or list(state.glob("measure-*")):
                raise RuntimeError(f"Unexpected limited write result: {failed.stderr!r}")
            trials = [sample(command, b"patchBytes") for _ in range(7)]
            report.update(patchBytes=trials[0][1]["patchBytes"], writeLimitRejected=True,
                          treeBytes=trials[0][1]["treeBytes"], shortageRejected=trials[0][1]["shortageRejected"],
                          processMs=[t for t, _ in trials],
                          stagingUs=[r["elapsedUs"] for _, r in trials],
                          peakRss=max(r["peakRss"] for _, r in trials))
        print(json.dumps(report), flush=True)


if __name__ == "__main__":
    with tempfile.TemporaryDirectory(prefix="kit-aot-limits-") as temp:
        measure(Path(temp).resolve())
