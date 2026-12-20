"""Compare an immutable pub.dev upload with a separately approved Git commit."""

import argparse
import hashlib
import io
import json
import re
import subprocess
import tarfile
from pathlib import Path
from urllib.request import urlopen

ROOT = Path(__file__).resolve().parents[1]
PACKAGE = "flutter_update_kit"
LIMIT = 32 * 1024 * 1024


def inventory(raw, *, source=False):
    files = {}
    remaining = LIMIT
    with tarfile.open(fileobj=io.BytesIO(raw), mode="r:*") as archive:
        for entry in archive:
            if entry.isdir():
                continue
            name = entry.name.removeprefix("./")
            remaining -= entry.size
            if (
                remaining < 0
                or not entry.isfile()
                or entry.size < 0
                or name in files
                or any(component in ("", ".", "..") for component in name.split("/"))
            ):
                raise ValueError("Unexpected file, duplicate or oversized package")
            if source and (name.startswith(".github/") or name in {".gitignore", ".fvmrc"}):
                continue
            files[name] = archive.extractfile(entry).read()
    return files


def compare(source, published, version, digest):
    if hashlib.sha256(published).hexdigest() != digest:
        raise ValueError("Published SHA-256 differs from the approved digest")
    original = inventory(source, source=True)
    actual = inventory(published)
    pubspec = original["pubspec.yaml"].decode().splitlines()
    if f"name: {PACKAGE}" not in pubspec or f"version: {version}" not in pubspec:
        raise ValueError("Source package identity mismatch")
    if original != actual:
        raise ValueError("Package inventory or content differs from Git")
    return len(actual)


def fetch(path):
    with urlopen("https://pub.dev/api/" + path, timeout=30) as response:
        data = response.read(LIMIT + 1)
    if len(data) > LIMIT:
        raise ValueError("Response too large")
    return data


REQUIRED_WORKFLOWS = {
    "ci.yml",
    "platforms.yml",
    "appimage.yml",
    "windows_install.yml",
    "winsparkle.yml",
    "getman.yml",
    "mobile.yml",
}


def workflow_evidence(commit, runs):
    """Require a successful main run at the supplied commit for each suite."""
    latest = {}
    for run in runs:
        if (
            run["head_sha"] != commit
            or run["head_branch"] != "main"
            or run["event"] not in {"push", "workflow_dispatch"}
        ):
            continue
        path = run["path"]
        if path not in latest or run["id"] > latest[path]["id"]:
            latest[path] = run
    result = {}
    for workflow in sorted(REQUIRED_WORKFLOWS):
        job = latest.get(".github/workflows/" + workflow)
        if not job or job["status"] != "completed" or job["conclusion"] != "success":
            raise ValueError(f"Missing successful release evidence for {workflow}")
        result[workflow] = job["id"]
    return result


def check(commit, digest, tag=None):
    if not re.fullmatch("[0-9a-f]{40}", commit) or not re.fullmatch("[0-9a-f]{64}", digest):
        raise ValueError("Supply the full commit and archive SHA-256")
    if tag is not None:
        ref = "refs/tags/" + tag
        subprocess.run(["git", "check-ref-format", ref], cwd=ROOT, check=True)
        resolved = subprocess.check_output(
            ["git", "rev-parse", "--verify", ref + "^{commit}"], cwd=ROOT, text=True
        ).strip()
        if resolved != commit:
            raise ValueError("Tag differs from the approved commit")
    source = subprocess.check_output(["git", "archive", "--format=tar", commit], cwd=ROOT)
    spec = inventory(source, source=True)["pubspec.yaml"].decode()
    (version,) = re.findall(r"^version: ([0-9][a-zA-Z0-9.+-]*)$", spec, re.MULTILINE)
    info = json.loads(fetch(f"packages/{PACKAGE}/versions/{version}"))
    if info["version"] != version or info["archive_sha256"] != digest:
        raise ValueError("Published metadata differs from the release record")
    published = fetch(f"archives/{PACKAGE}-{version}.tar.gz")
    count = compare(source, published, version, digest)
    return {"commit": commit, "tag": tag, "version": version, "sha256": digest, "files": count}


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--commit", required=True)
    parser.add_argument("--sha256", required=True)
    parser.add_argument("--tag")
    parser.add_argument("--ci", action="store_true", help="Also check release workflows on main")
    args = parser.parse_args()
    report = check(args.commit, args.sha256, args.tag)
    if args.ci:
        path = f"repos/thiagomiranda3/{PACKAGE}/actions/runs?head_sha={args.commit}&per_page=100"
        data = json.loads(subprocess.check_output(["gh", "api", path]))
        report["workflows"] = workflow_evidence(args.commit, data["workflow_runs"])
    print(json.dumps(report, sort_keys=True))
