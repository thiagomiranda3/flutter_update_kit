"""Test a trusted Getman commit with both its locked kit and this checkout."""
import argparse
import hashlib
import json
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile

KIT = Path(__file__).resolve().parents[1]
TESTS = [
    "test/features/updates/desktop_update_test.dart",
    "test/features/updates/presentation/signed_update_gate_test.dart",
    "test/features/updates/portable_update_test.dart",
]


def prepare_assets(app, assets):
    # Digests from the public GitHub release assets. No installer is executed.
    expected = {
        "getman-1.13.1-windows-x64-setup.exe": "a8981fb7890bc25989bebeaa6e0582e629c80a86adf4e3cfe38349f49b46cca1",
        "getman-v1.13.1-linux-x86_64.AppImage": "1e4febec61cb0fd4efdbe921040ad57dd2b85f1714439648b5bca41a5f5fc41c",
        "getman-1.14.0-windows-x64-setup.exe": "db9d6bc564dcab97b992399ee310d2f31ebacccfce4bea6b6bc024e934d26723",
        "getman-v1.14.0-linux-x86_64.AppImage": "9cdda9de6620dd78545e9644625359c31215e9868981b3d3a1e177093c15742b",
    }
    for name, digest in expected.items():
        version = name.split("-")[1].lstrip("v")
        folder = app / "build/official-assets" / version
        folder.mkdir(parents=True, exist_ok=True)
        payload = (assets / name).read_bytes()
        if hashlib.sha256(payload).hexdigest() != digest:
            raise SystemExit(f"Unexpected Getman release asset: {name}")
        (folder / name).write_bytes(payload)
    test = "test/getman_transfer_test.dart"
    shutil.copyfile(KIT / ".github/probes/getman_transfer.dart.in", app / test)
    return test


def check(repository, assets):
    revision = subprocess.check_output(
        ["git", "rev-parse", "--verify", "HEAD"], cwd=repository, text=True
    ).strip()
    print(f"Getman {revision}", flush=True)
    with tempfile.TemporaryDirectory(prefix="getman-contract-") as tmp:
        root = Path(tmp)
        archive = root / "getman.tar"
        app = root / "getman"
        app.mkdir()
        subprocess.run(
            ["git", "archive", "-o", archive, revision], cwd=repository, check=True
        )
        subprocess.run(["tar", "-xf", archive], cwd=app, check=True)
        for test in TESTS:
            if not (app / test).is_file():
                raise SystemExit(f"Getman {revision} does not contain {test}")

        policy_test = app / "tool/update_pilot/test_release_policy.py"
        if policy_test.is_file():
            subprocess.run(
                [sys.executable, "-B", policy_test], cwd=app, check=True
            )

        tests = list(TESTS)
        if assets is not None:
            tests.append(prepare_assets(app, assets))

        def flutter(*args):
            subprocess.run(["fvm", "flutter", *args], cwd=app, check=True)

        override = app / "pubspec_overrides.yaml"
        if override.exists():
            raise SystemExit("Expected a Getman checkout without overrides")
        print("Checking Getman's locked pub.dev dependency", flush=True)
        flutter("pub", "get", "--enforce-lockfile")
        flutter("test", "--no-pub", "-r", "expanded", *tests)
        print(f"Checking the working kit in {KIT}", flush=True)
        override.write_text(
            json.dumps({"dependency_overrides": {"flutter_update_kit": {"path": str(KIT)}}}),
            encoding="utf-8",
        )
        flutter("pub", "get")
        flutter("test", "--no-pub", "-r", "expanded", *tests)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("repository", type=Path, help="Local trusted Getman checkout")
    parser.add_argument("--installers", type=Path, help="Getman 1.13.1 and 1.14.0 assets")
    args = parser.parse_args()
    check(args.repository.resolve(strict=True), args.installers)
