"""Run the worker study in one disposable macOS Flutter release application."""
import json
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile


ROOT = Path(__file__).resolve().parents[1]
APP = """
import 'dart:convert';
import 'dart:io';
import 'dart:ui' show FramePhase, FrameTiming;
import 'package:flutter/widgets.dart';
import 'package:flutter/scheduler.dart';
import 'study.dart' as study;

Future<void> main() async {
  final binding = WidgetsFlutterBinding.ensureInitialized();
  final contents = File(Platform.resolvedExecutable).parent.parent.path;
  final fixture = '$contents/Resources/index.bin';
  final native = '$contents/Frameworks/cut.dylib';
  final tick = ValueNotifier<int>(0);
  runApp(Directionality(
    textDirection: TextDirection.ltr,
    child: Center(child: ValueListenableBuilder<int>(
      valueListenable: tick,
      builder: (_, frame, __) => Text('Update Kit indexing study · frame $frame'),
    )),
  ));
  await binding.waitUntilFirstFrameRasterized;
  final ticker = Ticker((_) => tick.value++)..start();
  for (final mode in ['dart', 'rust']) {
    await Future<void>.delayed(const Duration(seconds: 1));
    final frames = <FrameTiming>[];
    void collect(List<FrameTiming> samples) => frames.addAll(samples);
    binding.addTimingsCallback(collect);
    await study.main([fixture, if (mode == 'rust') native]);
    binding.removeTimingsCallback(collect);
    final starts = [for (final timing in frames)
      timing.timestampInMicroseconds(FramePhase.vsyncStart)];
    if (starts.length < 10) throw StateError('Missing rendered frames');
    final spacing = [
      for (var i = 1; i < starts.length; i++) starts[i] - starts[i-1],
    ]..sort();
    final spans = frames.map((frame) => frame.totalSpan.inMicroseconds).toList()..sort();
    int p95(List<int> values) => values[(values.length * 0.95).ceil() - 1];
    stdout.writeln(jsonEncode({
      'frames':frames.length, 'mode':mode, 'p95SpanUs':p95(spans),
      'maxSpanUs':spans.last, 'p95SpacingUs':p95(spacing), 'maxSpacingUs':spacing.last,
      'spansOver16667us':spans.where((n) => n > 16667).length,
    }));
  }
  ticker.dispose();
  await stdout.flush();
  exit(0);
}
"""


def main(fixture):
    if not 0 < fixture.stat().st_size <= 128 << 20:
        raise ValueError("Use a 1 byte to 128 MiB fixture")
    version = json.loads((ROOT / ".fvmrc").read_text())["flutter"]
    sdk = Path.home() / "fvm/versions" / version / "bin/flutter"
    with tempfile.TemporaryDirectory(prefix="kit-fastcdc-") as tmp:
        app = Path(tmp).resolve() / "kit_fastcdc"
        subprocess.run([sdk, "create", "--no-pub", "--platforms=macos", app],
                       check=True, stdout=subprocess.DEVNULL)
        (app / "pubspec.yaml").write_text(json.dumps(dict(
            name="kit_fastcdc", publish_to="none", version="1.0.0+1",
            environment={"sdk": "^3.14.0"},
            dependencies={"flutter": {"sdk": "flutter"}, "flutter_update_kit": {"path": str(ROOT)}})))
        (app / "lib/main.dart").write_text(APP)
        shutil.copyfile(ROOT / "tool/rust_study.dart", app / "lib/study.dart")
        subprocess.run([sdk, "pub", "get", "--offline"], cwd=app, check=True, stdout=subprocess.DEVNULL)
        subprocess.run([sdk, "build", "macos", "--release", "--no-pub"], cwd=app, check=True,
                       stdout=subprocess.DEVNULL, timeout=600)
        bundle = app / "build/macos/Build/Products/Release/kit_fastcdc.app"
        native = bundle / "Contents/Frameworks/cut.dylib"
        subprocess.run(["rustc", "--edition=2021", "--crate-type", "cdylib", "-C", "panic=abort",
                        "-C", "strip=symbols", "-O", ROOT / "tool/fastcdc_study.rs", "-o", native],
                       check=True)
        shutil.copyfile(fixture, bundle / "Contents/Resources/index.bin")
        subprocess.run(["codesign", "--force", "--sign", "-", bundle], check=True)
        subprocess.run(["codesign", "--verify", "--strict", bundle], check=True)
        subprocess.run([bundle / "Contents/MacOS/kit_fastcdc"], check=True, timeout=120)


if __name__ == "__main__":
    if sys.platform != "darwin" or len(sys.argv) != 2:
        raise SystemExit("Run on macOS with one trusted local data fixture.")
    main(Path(sys.argv[1]))
