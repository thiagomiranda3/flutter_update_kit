"""Compare the same complete installer bytes on a disposable desktop runner."""

import hashlib
import json
import os
import statistics
import subprocess
import sys
import tempfile
import time
from pathlib import Path
from zipfile import ZIP_DEFLATED, ZipFile


def require(ok, message):
    if not ok:
        raise RuntimeError(message)


def rehearsal(root, tmp):
    win = sys.platform == "win32"
    ext = ".exe" if win else ".AppImage"
    entry = "update_kit_example" + (".exe" if win else "")
    times = {n: [] for n in (1, 2, 3)}
    peaks = {n: [] for n in times}
    for sample in range(5):
        profile = tmp / str(sample)
        profile.mkdir()
        for n, marker in enumerate(("first-frame", "next-frame", "third-frame"), 1):
            before = time.monotonic()
            subprocess.run(
                [root / f"editor-{n}" / entry],
                check=True,
                timeout=45,
                env={**os.environ, "KIT_FRAME_DIR": str(profile), "KIT_MEASURE_RSS": "1"},
            )
            times[n].append(round((time.monotonic() - before) * 1000, 1))
            require((profile / marker).read_text() == f"{n}.0.0", "Missing editor frame")
            peaks[n].append(int((profile / (marker + ".rss")).read_text()))
    for n, samples in times.items():
        print(
            json.dumps(
                {
                    "version": n,
                    "processMs": samples,
                    "medianMs": statistics.median(samples),
                    "peakRssBytes": peaks[n],
                }
            ),
            flush=True,
        )

    tools = tmp / "tools"
    subprocess.run(
        ["dotnet", "tool", "install", "vpk", "--version", "1.2.161", "--tool-path", tools],
        check=True,
        timeout=180,
    )
    program = tools / ("vpk.exe" if win else "vpk")

    def vpk(*args):
        subprocess.run([program, "delta", *args], cwd=tmp, check=True, timeout=180)

    def package(n):
        return tmp / f"Editor-{n}.0.0-full.nupkg"

    files = {}
    payload = "lib/app/editor" + ext
    for n in times:
        (files[n],) = (root / f"export-{n}").glob("*" + ext)
        # Give vpk a minimal NuGet envelope. Both algorithms receive the
        # same installer as an opaque file, never an extracted app tree.
        with ZipFile(package(n), "w", ZIP_DEFLATED) as z:
            z.writestr(
                "Editor.nuspec",
                f"""<?xml version="1.0"?>
<package><metadata><id>Editor</id><version>{n}.0.0</version>
<authors>Fixture</authors><description>Transfer experiment</description>
</metadata></package>""",
            )
            z.write(files[n], payload)
    sdk = ["dart", "pub", "global", "run", "fvm:main", "dart"]
    for start, end in [(1, 2), (2, 3), (1, 3)]:
        patch = tmp / f"{start}-{end}-delta.nupkg"
        result = tmp / f"patched-{start}-{end}.nupkg"
        vpk("generate", "--base", package(start), "--new", package(end), "--output", patch)
        vpk("patch", "--base", package(start), "--patch", patch, "--output", result)
        with ZipFile(result) as z:
            require(z.read(payload) == files[end].read_bytes(), "vpk payload differs")
        digest = hashlib.sha256(files[end].read_bytes()).hexdigest()
        print(
            json.dumps(
                {"route": [start, end], "vpkBytes": patch.stat().st_size, "targetSha256": digest}
            ),
            flush=True,
        )
        subprocess.run(
            [*sdk, "run", "tool/compare_installers.dart", files[start], files[end]],
            check=True,
            timeout=150,
        )


if __name__ == "__main__":
    require(
        os.environ.get("RUNNER_ENVIRONMENT") == "github-hosted"
        and os.environ.get("GITHUB_EVENT_NAME") == "workflow_dispatch",
        "Use the manual CI job",
    )
    with tempfile.TemporaryDirectory() as scratch:
        rehearsal(Path(sys.argv[1]).resolve(strict=True), Path(scratch))
