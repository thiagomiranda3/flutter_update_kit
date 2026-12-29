"""Check signed feed and disk state compatibility against previous hosted previews."""
import argparse
import base64
import json
from pathlib import Path
import secrets
import shutil
import subprocess
import tempfile
from urllib.parse import urljoin

ROOT = Path(__file__).resolve().parents[1]
PACKAGE = "flutter_update_kit"
PREVIEWS = ("0.3.0-dev.1", "0.3.0-dev.2", "0.3.0-dev.3", "0.3.0-dev.4", "0.3.0-dev.5")


def verify(tmp, options, version):
    fvm = ["dart", "pub", "global", "run", "fvm:main"] if options.global_fvm else ["fvm"]
    (tmp / "state").mkdir()
    for host in ("preview", "current"):
        cwd = tmp / host
        cwd.mkdir()
        shutil.copy(ROOT / ".fvmrc", cwd)
        for source in {"preview", "feed", host}:
            shutil.copy(ROOT / "tool/compatibility" / f"{source}.dart", cwd)
        dep = version if host == "preview" else {"path": str(ROOT)}
        manifest = dict(name="kit_interop", publish_to="none", environment={"sdk": "^3.14.0"},
                        dependencies={PACKAGE: dep, "flutter": {"sdk": "flutter"},
                                      "http": "^1.6.0", "cryptography": "^2.9.0"})
        (cwd / "pubspec.yaml").write_text(json.dumps(manifest))
        flags = ["--offline"] if options.offline else []
        subprocess.run([*fvm, "flutter", "pub", "get", *flags], cwd=cwd, check=True, timeout=180)
        config = json.loads((cwd / ".dart_tool/package_config.json").read_text())
        uri = next(p["rootUri"] for p in config["packages"] if p["name"] == PACKAGE)
        resolved = urljoin((cwd / ".dart_tool/package_config.json").as_uri(), uri).rstrip("/")
        if host == "preview" and not resolved.endswith(f"/hosted/pub.dev/{PACKAGE}-{version}"):
            raise RuntimeError(f"Expected {PACKAGE} {version} from pub.dev, got {resolved}")
        if host == "current" and resolved != ROOT.as_uri():
            raise RuntimeError(f"Expected the local checkout, got {resolved}")
        print(host, resolved, flush=True)
        corpus = ROOT / "test/fixtures/feed-v1.json"
        # dev.4 introduced requiredFeatures validation. Keep legacy clients
        # on the original corpus expectations when replaying the same feed.
        policy = "preview" if host == "preview" and version in PREVIEWS[:3] else "current"
        subprocess.run([*fvm, "dart", "run", "feed.dart", corpus, policy],
                       cwd=cwd, check=True, timeout=90)

    seed = base64.b64encode(secrets.token_bytes(32))
    for step in ("base", "trial", "recover", "next", "installer", "restore", "withdraw", "offline"):
        host = "preview" if step in ("base", "recover", "installer", "withdraw") else "current"
        subprocess.run([*fvm, "dart", "run", f"{host}.dart", step], cwd=tmp / host,
                       input=seed, check=True, timeout=90)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--global-fvm", action="store_true")
    parser.add_argument("--offline", action="store_true", help="Resolve packages from cache only")
    options = parser.parse_args()
    for version in PREVIEWS:
        print(f"Checking compatibility with {PACKAGE} {version}", flush=True)
        with tempfile.TemporaryDirectory(prefix=f"interop-{version}-") as directory:
            verify(Path(directory), options, version)
