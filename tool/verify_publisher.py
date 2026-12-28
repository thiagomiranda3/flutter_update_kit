"""Run the offline release CLI with temporary, independent signing identities."""
import base64
import json
from pathlib import Path
import random
import shutil
import subprocess
import sys
import tempfile


def check(condition, message):
    if not condition:
        raise RuntimeError(message)


def verify(root):
    fvm = ["dart", "pub", "global", "run", "fvm:main"] if "--global-fvm" in sys.argv else ["fvm"]
    dart = [*fvm, "dart"]
    kernel = root / "publisher.dill"
    subprocess.run([*dart, "compile", "kernel", "bin/update_kit.dart", "-o", kernel],
                   check=True, timeout=120)

    def run(command, *args, data=b"", success=True):
        result = subprocess.run([*dart, "--packages=.dart_tool/package_config.json", kernel, command, *args], input=data,
                                capture_output=True, timeout=60)
        # Never echo command output on failure. Key generation uses stdout.
        check((result.returncode == 0) == success, f"Unexpected {command} result")
        if data:
            for line in data.splitlines():
                check(line not in result.stdout + result.stderr, "Seed in CLI output")
        return result

    def keygen():
        result = run("keygen")
        key = result.stderr.split(b"Public key: ")[-1].strip().decode()
        return result.stdout.strip() + b"\n", key

    feed, public = keygen()
    runner, _ = keygen()
    for name in ["old", "new"]:
        directory = root / name
        (directory / "lib").mkdir(parents=True)
        (directory / "app").write_bytes(b"runner")
        (directory / "lib/libapp.so").write_bytes(name.encode() + b"x" * 24000)
    installer = root / "demo.AppImage"
    installer.write_bytes(b"z" * 60000)
    configuration = root / "config.json"
    output = root / "release"

    def configure(native_bytes=None, previous=None):
        aot = dict(installed=str(root / "old"), updated=str(root / "new"),
                   adaptive=True, entry="app", nativeBytes=native_bytes, previousInstaller=previous)
        config = dict(app="demo", channel="stable", target="linux-x64", version="1.1.0",
                      sequence=7, baseline="1.0.0", abi="code-v2", base=aot["installed"],
                      next=aot["updated"], installer=str(installer), aotBuild=aot, out=str(output))
        configuration.write_text(json.dumps(config))

    configure()
    project = root / "update_kit.yaml"
    (root / "pubspec.yaml").write_text("name: demo\nversion: 1.1.0+12\n")
    (root / "linux").mkdir()
    target = "linux-x64"
    init_args = [root, "demo", target, "https://example.invalid/update.json", public]
    run("init", *init_args)
    initial = project.read_bytes()
    run("init", *init_args, success=False)
    check(project.read_bytes() == initial, "Repeated init changed the configuration")
    report = run("doctor", project, "--json")
    check(json.loads(report.stdout)["ok"], "Valid staging configuration rejected")
    usage = run("doctor", project, "--unexpected", success=False)
    check(usage.returncode == 64, "Expected a usage error")
    project.write_text(f"""schema: 1
app: demo
target: linux-x64
publicKey: "{public}"
feed: https://update.invalid/update.json
build:
  base: old
  next: new
  out: project-release
  installer: demo.AppImage
  baseline: 1.0.0
  sequence: 7
  abi: code-v2
  aotBuild:
    installed: old
    updated: new
    adaptive: true
    entry: app
""")
    check(run("plan", configuration).stdout == run("plan", project).stdout,
          "YAML plan differs from legacy JSON")
    bundled = run("runtime-config", project)
    check(json.loads(bundled.stdout) == dict(schema=1, app="demo", target="linux-x64",
          version="1.1.0+12", publicKey=public, channel="stable",
          feed="https://update.invalid/update.json"), "Unexpected runtime settings")
    run("build", project, data=runner + feed, success=False)
    destination = root / "project-release"
    check(not destination.exists(), "Wrong signer left a release")
    run("build", project, data=feed + runner)
    run("verify", destination / "update.json", public)
    check((destination / "code.aot").is_file(), "Missing AOT from project build")
    versioned = root / "immutable-release"
    project.write_text(project.read_text().replace("out: project-release",
                       "out: immutable-release\n  versionedAssets: true"))
    run("build", project, data=feed + runner)
    names = json.loads(run("verify", versioned / "update.json", public).stdout)["files"]
    check(set(names) == {"update.json", "v1.1.0-7-code.aot", "v1.1.0-7-demo.AppImage"},
          "Incorrect versioned installer or code filename")
    (versioned / "secret.key").write_text("never upload")
    verify_remote = ["verify-remote", versioned / "update.json", public]
    check(run(*verify_remote, success=False).returncode == 64, "Expected a feed URL")
    invalid_key = run("verify-remote", versioned / "update.json", "PRIVATE-KEY!",
                      "https://host/update.json", success=False)
    check(b"PRIVATE-KEY" not in invalid_key.stdout + invalid_key.stderr, "Leaked key argument")
    short_key = run("verify-remote", versioned / "update.json", "AA==",
                    "https://example.invalid/update.json", "--json", success=False)
    check(short_key.returncode == 1 and not short_key.stderr and
          json.loads(short_key.stdout) == {"verified": False, "message": "Check the signed manifest and public key"},
          "Wrong-length public key bypassed the sanitized JSON diagnostic")
    for urls, code in [(b'{"broken":"PRIVATE', 64),
                       (b'{"update.json":"https://other.invalid/update.json?token=PRIVATE"}', 1)]:
        rejected = run(*verify_remote, "https://example.invalid/update.json", "--get-urls-stdin",
                       "--live", "--json", data=urls, success=False)
        check(rejected.returncode == code and b"PRIVATE" not in rejected.stdout + rejected.stderr
              and json.loads(rejected.stdout)["verified"] is False, "Unexpected GET grant result")
    for bad_key in ("AA==", "PRIVATE-KEY!"):
        rejected = run("publish", "--provider", "s3", versioned / "update.json", bad_key,
                       "https://example.invalid/update.json", "--dry-run", success=False)
        check(rejected.returncode == 1 and not rejected.stdout and
              rejected.stderr.strip() == b"Check the signed manifest and public key",
              "Expected sanitized object-store key error")
    for url in ["http://localhost/update.json", "https://host/update.json?token=PRIVATE-URL",
                "https://PRIVATE-URL@host/update.json", "https://[PRIVATE-URL"]:
        rejected = run(*verify_remote, url, success=False)
        check(b"PRIVATE-URL" not in rejected.stdout + rejected.stderr, "Leaked a feed URL")
    probe = run(*verify_remote, "https://example.invalid/update.json?token=PRIVATE",
                "--live", "--json", success=False)
    check(json.loads(probe.stdout)["verified"] is False and b"PRIVATE" not in probe.stdout,
          "Expected sanitized live verification failure")
    for provider in ("s3", "r2", "minio", "b2", "azure"):
        command = ["publish", "--provider", provider, versioned / "update.json",
                   public, "https://example.invalid/update.json"]
        check(json.loads(run(*command, "--dry-run").stdout)["dryRun"], "Missing preview")
        run(*command, data=b'{"secret":"PROTECTED"}', success=False)
        check(json.loads(run(*command, "--private-reads", "--dry-run").stdout)["dryRun"],
              "Missing private preview")
        for grants in [b'{"get":"PROTECTED"}', b'{"get":{},"put":{"asset":"PROTECTED"}}']:
            rejected = run(*command, "--private-reads", data=grants, success=False)
            check(b"PROTECTED" not in rejected.stdout + rejected.stderr, "Private grant leaked")
    web = root / "web"
    web.mkdir()
    (web / "index.html").write_text("<main>fixture</main>")
    (web / "flutter_bootstrap.js").write_text("void 0")
    run("export", "web", web, web / "bad" / "output", success=False)
    check(not (web / "bad").exists(), "Export changed its input")
    run("export", "web", web, root / "website")
    run("export", "web-zip", web, root / "website-zip")
    check((root / "website/web/index.html").read_bytes() == (web / "index.html").read_bytes(),
          "Changed web export")
    local, static = root / "export", root / "static"
    for provider, path in [("local", local), ("static", static)]:
        command = ["publish", "--provider", provider, versioned / "update.json", public, path]
        bad = run(*command[:-2], "AA==", path, "--dry-run", success=False)
        check(bad.returncode == 1 and not bad.stdout and
              bad.stderr.strip() == b"Check the signed manifest and public key",
              "Expected sanitized publication key error")
        check(run(*command[:-1], "--dry-run", success=False).returncode == 64,
              "A missing destination consumed the preview flag")
        run(*command, "--typo", success=False)
        check(json.loads(run(*command, "--dry-run").stdout)["dryRun"], "Missing preview")
        check(not path.exists(), "Preview wrote to the destination")
        run(*command)
        check(not (path / "secret.key").exists(), "Export included a private file")
        if provider == "static":
            check(not (path / "update.json").exists(), "Premature promotion")
            member = path / "v1.1.0-7-code.aot"
            member.unlink()
            run(*command, "--promote", success=False)
            check(not (path / "update.json").exists(), "Promoted incomplete release")
            run(*command)
            run(*command, "--promote", "--dry-run")
            check(not (path / "update.json").exists(), "Preview promoted release")
            run(*command, "--promote")
            run(*command, "--promote")
        else:
            run(*command, success=False)
            check({f.name for f in path.iterdir()} == set(names), "Unexpected export contents")
        run("verify", path / "update.json", public)
    later = root / 'clean-runner'
    later.mkdir()
    spec = later / 'update_kit.yaml'
    spec.write_text(project.read_text().replace('sequence: 7', 'sequence: 8'))
    (later / 'pubspec.yaml').write_text('version: 1.2.0+13')
    lookup = ['fetch-previous', spec, static / 'update.json', later / 'cache']
    previous = json.loads(run(*lookup).stdout)
    cached = json.loads(run(*lookup).stdout)
    check(previous['available'] and not previous['cached'] and cached['cached']
          and previous['autoMapFrom'] == cached['autoMapFrom']
          and Path(previous['autoMapFrom']).read_bytes() == installer.read_bytes(),
          'Unexpected cached baseline')
    # Only source trees, the selected verified seed and a new installer enter
    # these builds. Reuse no intermediate output from the first build.
    (later / 'old').mkdir()
    (later / 'new').mkdir()
    (later / 'old/app').write_bytes(b'old')
    (later / 'new/app').write_bytes(b'new')
    (later / 'demo.AppImage').write_bytes(installer.read_bytes() + b'changed')
    spec.write_text(f'''schema: 1
app: demo
target: linux-x64
publicKey: "{public}"
feed: https://update.invalid/update.json
build:
  base: old
  next: new
  out: repeat
  versionedAssets: true
  installer: demo.AppImage
  abi: code-v2
  sequence: 8
  autoMapFrom: {json.dumps(previous['autoMapFrom'])}
''')
    for attempt in (1, 2):
        run("build", spec, data=feed)
        repeated = later / 'repeat'
        run("verify", repeated / "update.json", public)
        snapshot = {item.name: item.read_bytes() for item in repeated.iterdir()}
        if attempt == 1:
            original = snapshot
        else:
            check(snapshot == original, 'Different signed outputs for identical inputs')
        repeated.rename(later / f'repeat-{attempt}')
    Path(previous['autoMapFrom']).write_bytes(b'damaged')
    run(*lookup, success=False)
    # Rotate the static feed using public keys only. Existing clients must
    # receive the new key via a trusted host update before this step.
    replacement, next_public = keygen()
    rotated = root / 'rotation'
    rotated.mkdir()
    next_image = rotated / "demo-1.2.AppImage"
    next_image.write_bytes(b"replacement")
    rotate_config = rotated / "release.json"
    rotate_config.write_text(json.dumps(dict(app="demo", channel="stable", target="linux-x64",
        version="1.2.0", sequence=8, installer=str(next_image))))
    manifest = rotated / "update.json"
    manifest.write_bytes(run("sign", rotate_config, data=replacement).stdout)
    rotate = ["publish", "--provider", "static", manifest, next_public, static]
    flag = "--previous-public-key"
    for invalid in [[flag], [flag, public, flag, public], [flag, "PRIVATE-INVALID!"],
                    [flag, "--promote"], [flag, "YWJj"]]:
        rejected = run(*rotate, *invalid, success=False)
        check(rejected.returncode == 64 and b"PRIVATE-INVALID" not in rejected.stderr,
              "Expected rejection of malformed rotation flags")
    for provider in ["github", "local"]:
        rejected = run("publish", "--provider", provider, *rotate[3:], flag, public,
                       "--dry-run", success=False)
        check(rejected.returncode == 64, "Wrong provider accepted a rotation flag")
    run(*rotate, success=False)
    run(*rotate, flag, public, "--dry-run")
    check(not (static / next_image.name).exists(), "Preview wrote rotated assets")
    run(*rotate, flag, public)
    run("verify", static / "update.json", public)
    run(*rotate, "--promote", success=False)
    run(*rotate, "--promote", flag, public)
    run(*rotate, flag, public, "--promote")
    run("verify", static / "update.json", next_public)
    run("verify", static / "update.json", public, success=False)
    project.write_text(project.read_text() + "token: PRIVATE-PROJECT-INPUT\n")
    invalid = run("doctor", project, "--json", success=False)
    check(invalid.returncode == 1 and not json.loads(invalid.stdout)["ok"]
          and b"PRIVATE-PROJECT-INPUT" not in invalid.stdout + invalid.stderr,
          "Invalid doctor diagnostics")
    for command in ["plan", "runtime-config", "build"]:
        result = run(command, project, success=False)
        check(b"PRIVATE-PROJECT-INPUT" not in result.stdout + result.stderr,
              "Private project field in output")

    for data in (feed, feed + feed, feed + b"INVALID-PRIVATE-INPUT!\n", b"x" * 4097):
        run("build", configuration, data=data, success=False)
        check(not output.exists(), "Failed build left a release")
        check(not list(root.glob(".update-kit-*")), "Failed build left temporary files")

    # Fill the envelope to the base64 boundary with genuine release notes.
    # An expanded policy must still be publishable without dropping revocations.
    large = dict(app="demo", channel="stable", target="linux-x64", version="1.1.0",
                 sequence=5, differential=True, installer=str(installer))
    configuration.write_text(json.dumps(large))
    seed_manifest = run("sign", configuration, data=feed).stdout.strip()
    large["notes"] = "x" * ((128 * 1024 - len(seed_manifest)) // 4 * 3)
    configuration.write_text(json.dumps(large))
    boundary = root / "boundary.json"
    boundary.write_bytes(run("sign", configuration, data=feed).stdout)
    run("verify", boundary, public)
    previous = json.loads(base64.b64decode(json.loads(boundary.read_bytes())["data"]))
    check("blocks" in previous["installer"], "Unexpected map loss before withdrawal")
    request = dict(app="demo", channel="stable", target="linux-x64",
                   version="1.1.0", sequence=6, versions=["1.1.0", "1.0.1"])
    configuration.write_text(json.dumps(request))
    result = run("withdraw", boundary, public, configuration, data=feed)
    check(b"Manifest limit" in result.stderr, "Missing full transfer notice")
    boundary.write_bytes(result.stdout)
    run("verify", boundary, public)
    revised = json.loads(base64.b64decode(json.loads(result.stdout)["data"]))
    previous["installer"].pop("blocks")
    previous.update(sequence=6, revoked=sorted(request["versions"]), rollout=0)
    check(revised == previous, "Compaction dropped release data")

    # A local installer can make the differential much smaller than a code
    # patch. Only the last four bytes need a GET. Never publish the seed.
    seed = root / "private-old.AppImage"
    prefix = b"z" * (2 * 1024 * 1024)
    installer.write_bytes(prefix + b"next")
    seed.write_bytes(prefix + b"old!")
    configure(previous=str(installer))
    run("build", configuration, data=feed + runner, success=False)
    check(not output.exists(), "Self comparison should never publish")
    configure(previous=str(root / "missing.AppImage"))
    run("build", configuration, data=feed + runner, success=False)
    check(not output.exists(), "Missing previous installer left output")
    configure(previous=str(seed))
    result = run("build", configuration, data=feed + runner)
    estimate = json.loads(result.stderr.splitlines()[-1])
    check(estimate["delivery"] == "native" and estimate["installerBytes"] == 4
          and estimate["installerRequests"] == 1 and estimate["differential"],
          "Wrong differential estimate")
    check({f.name for f in output.iterdir()} == {"update.json", installer.name},
          "Unexpected seed or patch in native release")
    run("verify", output / "update.json", public)
    output.rename(root / "differential")

    configure()
    auto = json.loads(configuration.read_text())
    auto["autoMapFrom"] = str(seed)
    configuration.write_text(json.dumps(auto))
    result = run("build", configuration, data=feed + runner)
    selected, delivery = map(json.loads, result.stderr.splitlines()[-2:])
    check(selected["installerMap"] == "fixed" and delivery["installerBytes"] == 4
          and delivery["delivery"] == "native", "Automatic map lost the native saving")
    check({f.name for f in output.iterdir()} == {"update.json", installer.name},
          "Unexpected seed in automatic output")
    run("verify", output / "update.json", public)
    output.rename(root / "auto-fixed")

    # Only build may generate and remove automatic sidecars. The source
    # directory and any unrelated files alongside the installer stay intact.
    if zstd := shutil.which("zstd"):
        outside = Path(f"{installer}.zst")
        outside.write_bytes(b"unrelated")
        auto["zstdPath"] = zstd
        configuration.write_text(json.dumps(auto))
        for expected in ("fixed", "fastcdc-zstd"):
            if expected == "fastcdc-zstd":
                seed.write_bytes(b"other")
            result = run("build", configuration, data=feed + runner)
            selected, delivery = map(json.loads, result.stderr.splitlines()[-2:])
            check(selected["installerMap"] == expected, "Incorrect compressed map choice")
            plan = selected["plans"][expected]
            check(plan["bodyBytes"] == delivery["installerBytes"] and plan["requests"] == 1,
                  "AOT estimate out of sync with selected installer")
            check(outside.read_bytes() == b"unrelated", "Changed a sibling of the input")
            manifest = output / "update.json"
            run("verify", manifest, public)
            names = {"update.json", installer.name}
            if delivery["delivery"] == "aot":
                names.add("code.aot")
            if expected == "fastcdc-zstd":
                names.add(outside.name)
                frames = output / outside.name
                check(frames.stat().st_size == plan["bodyBytes"], "Bad frame estimate")
                frames.write_bytes(b"damaged")
                run("verify", manifest, public, success=False)
            check({f.name for f in output.iterdir()} == names, "Left an unused sidecar")
            output.rename(root / f"zstd-{expected}")
        auto["zstdPath"] = str(root / "missing-encoder")
        configuration.write_text(json.dumps(auto))
        run("build", configuration, data=feed + runner, success=False)
        check(not output.exists() and not list(root.glob(".update-kit-*")), "Partial compressed release")
        check(outside.read_bytes() == b"unrelated", "Input sidecar was damaged")
        outside.unlink()
        print("Verified automatic frame choice, rejection, cleanup and AOT estimates")

    simple = dict(app="demo", channel="stable", target="linux-x64", version="1.1.0",
                  sequence=5, autoMapFrom=str(seed), installer=str(installer))
    for invalid in (dict(autoMapFrom=str(installer)), dict(fastCdc=True),
                    dict(zstdPath="not-used"), dict(autoMapFrom=str(root / "missing"))):
        configuration.write_text(json.dumps({**simple, **invalid}))
        run("sign", configuration, data=feed, success=False)
    configuration.write_text(json.dumps(simple))
    stable = random.Random(79).randbytes(12 * 1024 * 1024)
    seed.write_bytes(stable)
    installer.write_bytes(b"a" + stable[1:-1] + b"b")
    for penalty in (0, 32 * 1024 * 1024):
        configuration.write_text(json.dumps({**simple, "mapRequestCostBytes": penalty}))
        result = run("sign", configuration, data=feed)
        report = json.loads(result.stderr)
        chosen = report["installerMap"]
        check((chosen == "full") == (penalty > 0), "Request cost did not change selection")
        plans = report["plans"]
        for candidate in plans.values():
            check(candidate["comparisonCost"] == candidate["bodyBytes"] + candidate["manifestBytes"]
                  + candidate["requests"] * penalty, "Incorrect ranking cost")
        check(plans[chosen]["comparisonCost"] == min(p["comparisonCost"] for p in plans.values()),
              "Wrong map for request penalty")
        print("Publisher cost", penalty, chosen, plans[chosen]["bodyBytes"], plans[chosen]["requests"])
    direct = dict(simple)
    direct.pop("autoMapFrom")
    configuration.write_text(json.dumps({**direct, "disableInstallerMap": True}))
    result = run("sign", configuration, data=feed)
    asset = json.loads(base64.b64decode(json.loads(result.stdout)["data"]))["installer"]
    check("blocks" not in asset and "fastcdc1" not in asset, "Disabled maps still included")
    configuration.write_text(json.dumps(simple))
    for name, contents in [("fastcdc", b"inserted" + stable), ("full", b"unrelated")]:
        installer.write_bytes(contents)
        result = run("sign", configuration, data=feed)
        report = json.loads(result.stderr)
        check(report["installerMap"] == name, f"Expected {name} map")
        selected = json.loads(base64.b64decode(json.loads(result.stdout)["data"]))["installer"]
        check(("fastcdc1" in selected) == (name == "fastcdc") and "blocks" not in selected,
              "Signed map differs from planner")
        check(str(seed).encode() not in result.stdout + result.stderr, "Exposed previous path")
        check(report["plans"][name]["manifestBytes"] == len(result.stdout.strip()),
              "Incorrect signed manifest size")
        manifest = root / f"auto-{name}.json"
        manifest.write_bytes(result.stdout)
        run("verify", manifest, public)
    installer.write_bytes(b"z" * 60000)

    for case in ("compatible", "cheaper", "native"):
        if case == "native":
            (root / "new/app").write_bytes(b"changed native runner")
        configure(4 if case == "cheaper" else None)
        run("build", configuration, data=feed + runner)
        manifest = output / "update.json"
        run("build", configuration, data=feed + runner, success=False)
        files = json.loads(run("verify", manifest, public).stdout)["files"]
        preview = ["publish", manifest, public, "example/fixture", "--dry-run"]
        report = json.loads(run(*preview).stdout)
        check(json.loads(run("publish", "--provider", "github", *preview[1:]).stdout) == report,
              "GitHub provider differs from the legacy draft command")
        sizes = {file: (output / file).stat().st_size for file in files}
        check(report == dict(dryRun=True, draft=True, repository="example/fixture",
                             tag="v1.1.0", app="demo", channel="stable",
                             target="linux-x64", sequence=7, files=sizes,
                             totalBytes=sum(sizes.values())), "Wrong draft contents")
        expected = {"update.json", installer.name}
        if case == "compatible":
            expected.add("code.aot")
            run("publish", manifest, public, "bad:repo", "--dry-run", success=False)
            run("publish", manifest, public, "example/fixture", "--typo", success=False)
            link = root / "indirect.json"
            link.symlink_to(manifest)
            run("publish", link, public, "example/fixture", "--dry-run", success=False)
            (output / "code.aot").write_bytes(b"changed")
            run(*preview, success=False)
            policy = root / "withdrawal.json"
            request = dict(app="demo", channel="stable", target="linux-x64", version="1.1.0",
                           sequence=8, versions=["1.1.0"])
            withdraw = ["withdraw", manifest, public, policy]
            for change in [dict(sequence=7), dict(versions=[]), dict(channel="beta"),
                           dict(target="windows-x64"), dict(app="other"), dict(version="1.0.0")]:
                policy.write_text(json.dumps({**request, **change}))
                run(*withdraw, data=feed, success=False)
            policy.write_text(json.dumps(request))
            run(*withdraw, data=runner, success=False)
            signed = run(*withdraw, data=feed).stdout
            decoded = json.loads(base64.b64decode(json.loads(signed)["data"]))
            check(decoded["revoked"] == ["1.1.0"] and decoded["rollout"] == 0,
                  "Withdrawal did not pause the affected offer")
            withdrawn = root / "withdrawn.json"
            withdrawn.write_bytes(signed)
            policy.write_text(json.dumps({**request, "sequence": 9, "versions": ["1.0.1"]}))
            revised = run("withdraw", withdrawn, public, policy, data=feed).stdout
            cumulative = json.loads(base64.b64decode(json.loads(revised)["data"]))
            check(cumulative["revoked"] == ["1.0.1", "1.1.0"], "Lost previous withdrawal")
            run("verify", manifest, public, success=False)
        check(set(files) == expected, f"Unexpected {case} artifacts")
        output.rename(root / case)


if __name__ == "__main__":
    with tempfile.TemporaryDirectory() as tmp:
        verify(Path(tmp))
    print("Verified offline GitHub drafts, independent keys, fallback and damage rejection")
