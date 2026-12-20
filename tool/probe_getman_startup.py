"""Reproduce the disposable macOS Getman lifecycle and startup pilot."""
import argparse
import csv
import json
import os
from pathlib import Path
import platform
import secrets
import shutil
import subprocess
import tempfile
import textwrap
import time

KIT = Path(__file__).resolve().parents[1]
PROBES = KIT / ".github/probes"
REVISION = "dacd399ea10b38f95d65a242a30219a690e7b43f"
MODES = ["disabled", "online", "stalled", "offline"]


def run(cwd, *args):
    subprocess.run(args, cwd=cwd, check=True)


def replace(path, old, new):
    source = path.read_text()
    if source.count(old) != 1:
        raise ValueError(f"Unexpected input in {path.name}")
    path.write_text(source.replace(old, new))


def prepare(checkout, root):
    app = root / "getman"
    app.mkdir()
    source = root / "source.tar"
    run(checkout, "git", "archive", "-o", source, REVISION)
    run(app, "tar", "-xf", source)
    (app / "pubspec_overrides.yaml").write_text(
        "dependency_overrides:\n  flutter_update_kit:\n    path: " + json.dumps(str(KIT)) + "\n"
    )
    bundle_id = "br.com.tommiranda.getman"
    replace(app / "macos/Runner/Configs/AppInfo.xcconfig",
            bundle_id + "\n", bundle_id + ".pilot" + secrets.token_hex(8) + "\n")
    shutil.copyfile(PROBES / "getman_vault.dart.in", app / "lib/core/di/probe_vault.dart")
    fixture = root / "fixture.dart"
    fixture.write_text("""
import 'dart:convert';
import 'package:cryptography/cryptography.dart';
import 'package:flutter_update_kit/flutter_update_kit.dart';
Future<void> main() async {
  final pair = await Ed25519().newKeyPair();
  print(base64Encode((await pair.extractPublicKey()).bytes));
  print(await Release(app: 'getman-pilot', channel: 'stable',
      target: 'macos-arm64', version: '2.1.0', sparkle: true).sign(pair));
}
""")
    key, feed = subprocess.check_output(
        ["fvm", "dart", "--packages=.dart_tool/package_config.json", fixture],
        cwd=KIT, text=True,
    ).splitlines()
    helper = (PROBES / "getman_startup.dart.in").read_text()
    def literal(value):
        return "\n        ".join("'" + part + "'" for part in textwrap.wrap(value, 58))
    (app / "lib/startup_io.dart").write_text(
        helper.replace("__KEY__", literal(key)).replace("__FEED__", literal(feed))
    )
    main = app / "lib/runner_probe_io.dart"
    shutil.copyfile(PROBES / "getman.dart.in", main)
    replace(main, "import 'package:google_fonts",
            "import 'package:getman/startup_io.dart';\nimport 'package:google_fonts")
    replace(main, "Directory(Platform.environment['UPDATE_PROFILE']!)", "await probeProfile(action)")
    run(app, "fvm", "flutter", "pub", "get", "--offline")
    return app


def build(app, name):
    run(app, "fvm", "flutter", "build", "macos", "--release", "--no-pub",
        "-t", "lib/runner_probe_io.dart")
    destination = app.parent / (name + ".app")
    run(app, "ditto", "build/macos/Build/Products/Release/getman.app", destination)
    return destination / "Contents/MacOS/getman"


def launch(app, profile, action, expected, mode="disabled"):
    env = dict(os.environ, KIT_MODE=mode, UPDATE_PROFILE=profile, KIT_PROFILE_ACTION=action)
    result = subprocess.run([app], env=env, timeout=90, stdout=subprocess.PIPE, text=True)
    if result.returncode != expected or f"Getman verified {action}," not in result.stdout:
        raise RuntimeError(f"Unexpected {action} exit {result.returncode}")


def measure(app, variant, mode):
    env = dict(os.environ, KIT_MODE=mode, UPDATE_PROFILE="modern", KIT_PROFILE_ACTION="inspect")
    ms = requests = body = None
    restored = False
    start = time.monotonic_ns()
    with subprocess.Popen([app], env=env, stdout=subprocess.PIPE) as child:
        for raw in child.stdout:
            line = raw.decode().strip()
            if line == "FRAME":
                ms = round((time.monotonic_ns() - start) / 1e6, 2)
            elif line.startswith("FEED "):
                requests, body = map(int, line[5:].split())
            elif line.startswith("Getman verified inspect,"):
                restored = True
        _, status, usage = os.wait4(child.pid, 0)
        child.returncode = os.waitstatus_to_exitcode(status)
    if child.returncode != 42 or not restored or ms is None or body is None:
        raise RuntimeError(f"Failed to measure {variant} {mode}")
    return variant, mode, ms, usage.ru_maxrss, requests, body


def pilot(app, output, rounds):
    base = build(app, "base")
    launch(base, "base", "seed", 42)
    replace(app / "lib/features/updates/presentation/update_decision.dart",
            "final parts = v.split('.');",
            "final parts = v.replaceFirst(RegExp(r'^v'), '').split('.');")
    modern = build(app, "modern")
    launch(modern, "modern", "migrate", 0)
    launch(modern, "modern", "reopen", 42)
    launch(modern, "modern", "fail", 17)
    launch(base, "base", "fail", 0)
    launch(modern, "modern", "inspect", 42)
    main = app / "lib/runner_probe_io.dart"
    replace(main, "    runApp(app.MyApp", "    final probe = StartupProbe()..start();\n    runApp(app.MyApp")
    replace(main, "    final context = appMessenger", "    await probe.frame();\n    final context = appMessenger")
    compatible = build(app, "compatible")
    replace(app / "macos/Runner/MainFlutterWindow.swift",
            "self.animationBehavior = .none",
            'self.animationBehavior = .none\n    self.title = "Getman local update pilot"')
    native = build(app, "native")
    variants = [("compatible", compatible), ("native", native)]
    with output.open("x", newline="") as stream:
        writer = csv.writer(stream, lineterminator="\n")
        writer.writerow(["variant", "mode", "ms", "rss", "requests", "body"])
        for i in range(rounds):
            offset = i % len(MODES)
            for name, executable in variants:
                for mode in MODES[offset:] + MODES[:offset]:
                    row = measure(executable, name, mode)
                    writer.writerow(row)
                    stream.flush()
                    print(*row, flush=True)
            variants.reverse()


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("checkout", type=Path)
    parser.add_argument("output", type=Path)
    parser.add_argument("--rounds", default=5, type=int)
    args = parser.parse_args()
    if platform.system() != "Darwin" or platform.machine() != "arm64":
        parser.error("Requires Apple silicon and macOS")
    if args.rounds < 1 or args.output.exists():
        parser.error("Choose a positive sample count and a new CSV path")
    with tempfile.TemporaryDirectory(prefix="kit-getman-") as scratch:
        pilot(prepare(args.checkout, Path(scratch).resolve()), args.output, args.rounds)
