"""Check signed feed and disk state compatibility against the hosted preview."""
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
PREVIEW = "0.3.0-dev.1"


def verify(tmp, options):
    fvm = ["dart", "pub", "global", "run", "fvm:main"] if options.global_fvm else ["fvm"]
    (tmp / "state").mkdir()
    for host in ("preview", "current"):
        cwd = tmp / host
        cwd.mkdir()
        shutil.copy(ROOT / ".fvmrc", cwd)
        for source in {"preview", host}:
            shutil.copy(ROOT / "tool/compatibility" / f"{source}.dart", cwd)
        dep = PREVIEW if host == "preview" else {"path": str(ROOT)}
        manifest = dict(name="kit_interop", publish_to="none", environment={"sdk": "^3.14.0"},
                        dependencies={PACKAGE: dep, "flutter": {"sdk": "flutter"},
                                      "http": "^1.6.0", "cryptography": "^2.9.0"})
        (cwd / "pubspec.yaml").write_text(json.dumps(manifest))
        flags = ["--offline"] if options.offline else []
        subprocess.run([*fvm, "flutter", "pub", "get", *flags], cwd=cwd, check=True, timeout=180)
        config = json.loads((cwd / ".dart_tool/package_config.json").read_text())
        uri = next(p["rootUri"] for p in config["packages"] if p["name"] == PACKAGE)
        if host == "preview" and not uri.rstrip("/").endswith(f"/{PACKAGE}-{PREVIEW}"):
            raise RuntimeError("Expected the hosted preview")
        resolved = urljoin((cwd / ".dart_tool/package_config.json").as_uri(), uri)
        if host == "current" and resolved.rstrip("/") != ROOT.as_uri():
            raise RuntimeError("Expected the local checkout")
        print(host, uri, flush=True)

    seed = base64.b64encode(secrets.token_bytes(32))
    for step in ("base", "trial", "recover", "next", "installer", "restore", "withdraw", "offline"):
        host = "preview" if step in ("base", "recover", "installer", "withdraw") else "current"
        subprocess.run([*fvm, "dart", "run", f"{host}.dart", step], cwd=tmp / host,
                       input=seed, check=True, timeout=90)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--global-fvm", action="store_true")
    parser.add_argument("--offline", action="store_true", help="Resolve packages from cache only")
    with tempfile.TemporaryDirectory() as directory:
        verify(Path(directory), parser.parse_args())
