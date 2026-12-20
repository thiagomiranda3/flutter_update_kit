"""Install test packages in disposable directories as a regular Linux user."""
import hashlib
import os
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile


def receive(path):
    """Inert desktop file handler. Only acknowledge the exact staged package."""
    root = Path(os.environ["KIT_TEST_DIR"]).resolve(strict=True)
    expected = Path(os.environ["KIT_PACKAGE_SOURCE"]).resolve(strict=True)
    staged = path.resolve(strict=True)
    payload = staged.read_bytes()
    if (staged.parent.parent != root or staged.suffix != expected.suffix
            or payload != expected.read_bytes()):
        raise RuntimeError("Unexpected desktop payload")
    with (Path(__file__).parent / f"received{staged.suffix}").open("xb") as output:
        output.write(payload)
    (root / "receipt").write_text(hashlib.sha256(payload).hexdigest())
    (root / "receipt").rename(root / "started")


def program(version):
    return f"#!/bin/sh\necho {version}\n".encode()


def packages(root, version, bundle=None, *, uncompressed=False):
    root.mkdir()
    tree = root / "deb"
    (tree / "DEBIAN").mkdir(parents=True)
    (tree / "DEBIAN/control").write_text(f"""Package: kit-fixture
Version: {version}
Description: Update kit file association fixture
Architecture: {"amd64" if bundle else "all"}
Maintainer: Kit tests <test@example.invalid>
""")
    payload = tree / "opt/kit-fixture"
    if bundle:
        if not (bundle / "lib/libapp.so").is_file() or any(
                item.is_symlink() for item in bundle.rglob("*")):
            raise ValueError("Expected a standalone Flutter release")
        shutil.copytree(bundle, payload)
    else:
        payload.mkdir(parents=True)
        binary = payload / "show-version"
        binary.write_bytes(program(version))
        binary.chmod(0o755)
    deb = root / "fixture.deb"
    deb_flags = ["-Znone"] if uncompressed else []
    subprocess.run(["dpkg-deb", *deb_flags, "--build", "--root-owner-group", tree, deb], check=True)

    spec = root / "fixture.spec"
    spec.write_text(f"""Name: kit-fixture
Version: {version}
Release: 1
Summary: Update kit file association fixture
License: MIT
BuildArch: {"x86_64" if bundle else "noarch"}
Prefix: /opt/kit-fixture
AutoReqProv: no
# Preserve the original engine and code images of our disposable fixture.
%global __os_install_post %{{nil}}
%global _build_id_links none

%description
Print the fixture version on launch. No installation scripts.

%install
mkdir -p %{{buildroot}}/opt/kit-fixture
cp -a "{payload}/." %{{buildroot}}/opt/kit-fixture/

%files
/opt/kit-fixture
""")
    rpm_flags = ["--define", "_binary_payload w.ufdio"] if uncompressed else []
    subprocess.run(["rpmbuild", "-bb", "--define", f"_topdir {root}", *rpm_flags, spec], check=True)
    rpm, = (root / "RPMS").rglob("*.rpm")
    return deb, rpm


def launch_getman(root, prefix, suffix, version):
    """Open only the instrumented Getman installed in this private database."""
    profile = root / f"getman{suffix}"
    if version == "1.0.0":
        profile.mkdir()
        (profile / "request").write_text("draft")
        actions = [("seed", 42, "draft")]
    elif version == "2.0.0":
        actions = [("migrate", 0, "draft-v2"), ("reopen", 42, "draft-v2")]
    else:
        raise ValueError("Unexpected Getman release")
    for action, status, marker in actions:
        env = dict(os.environ, UPDATE_PROFILE=str(profile), KIT_PROFILE_ACTION=action)
        launch = subprocess.run([prefix / "getman"], cwd=prefix, env=env,
                                stdout=subprocess.PIPE, text=True, timeout=60)
        if (launch.returncode != status or f"Getman verified {action}," not in launch.stdout
                or (profile / "request").read_text() != marker
                or not (profile / "vault_collections.hive").is_file()
                or (profile / "collections.hive").exists()):
            raise RuntimeError(f"Getman {suffix} {action} failed ({launch.returncode}): {launch.stdout}")
        print(f"Verified installed Getman {suffix} {version} {action} with vault and draft")


def launch_frame(prefix, kind, version):
    launch = subprocess.run([prefix / "update_kit_example"], cwd=prefix, text=True,
                            stdout=subprocess.PIPE, timeout=45)
    if launch.returncode != 42 or f"Rendered Flutter package {version}" not in launch.stdout.splitlines():
        raise RuntimeError(f"Expected first frame on {version}: {launch.stdout}")
    print(f"Verified Flutter frame from installed {kind} at {version}")


def verify_tar(root, fvm, bundle, version):
    # Give each real AOT image its matching public asset in a private copy.
    work = root / f"tar-{version}"
    source = work / "bundle"
    shutil.copytree(bundle, source)
    project = work / "update_kit.yaml"
    shutil.copyfile("example/update_kit.linux.yaml", project)
    (work / "pubspec.yaml").write_text(f"version: {version}+1\n")
    kit = [*fvm, "dart", "run", "bin/update_kit.dart"]
    asset = "data/flutter_assets/assets/update_kit.json"
    (source / asset).write_bytes(subprocess.check_output([*kit, "runtime-config", project], timeout=90))
    subprocess.run([*kit, "export", "tar.gz", source, work / "export", project,
                    "update_kit_example"], check=True, timeout=120)
    prefix = work / "extracted"
    prefix.mkdir()
    subprocess.run(["tar", "-xzf", work / "export/app.tar.gz", "-C", prefix], check=True, timeout=45)
    for relative in ("update_kit_example", "lib/libapp.so", "lib/libflutter_linux_gtk.so", asset):
        target = prefix / relative
        if (target.is_symlink() or not target.resolve(strict=True).is_relative_to(prefix)
                or target.read_bytes() != (source / relative).read_bytes()):
            raise RuntimeError(f"Changed archived Flutter file: {relative}")
    launch_frame(prefix, ".tar.gz", version)


def install_and_launch(root, package, version, bundle=None, *, getman=False):
    """Private package databases, no elevated permissions or host-wide writes."""
    if package.suffix == ".deb":
        tree = root / "debian"
        db = tree / "var/lib/dpkg"
        (db / "updates").mkdir(parents=True, exist_ok=True)
        (db / "status").touch()
        subprocess.run(["dpkg", f"--root={tree}", "--force-not-root", "--no-triggers",
                        "--install", package], check=True)
        query = ["dpkg-query", f"--admindir={db}", "-W", "-f=${Version}", "kit-fixture"]
        prefix = tree / "opt/kit-fixture"
    elif package.suffix == ".rpm":
        db = root / "rpm-db"
        prefix = root / "rpm-app"
        rpm = ["rpm", "--dbpath", db]
        if not db.exists():
            subprocess.run([*rpm, "--initdb"], check=True)
        subprocess.run([*rpm, "-U", "--prefix", prefix, "--noscripts", "--notriggers",
                        package], check=True)
        query = [*rpm, "-q", "--qf", "%{VERSION}", "kit-fixture"]
    else:
        raise ValueError("Unexpected package type")
    installed = subprocess.check_output(query, text=True).strip()
    if installed != version or not prefix.resolve(strict=True).is_relative_to(root):
        raise RuntimeError(f"Unexpected {package.suffix} installation ({installed})")
    if bundle:
        executable = "getman" if getman else "update_kit_example"
        for relative in (executable, "lib/libapp.so", "lib/libflutter_linux_gtk.so"):
            target = prefix / relative
            if (target.is_symlink() or not target.resolve(strict=True).is_relative_to(prefix)
                    or target.read_bytes() != (bundle / relative).read_bytes()):
                raise RuntimeError(f"Changed Flutter file: {relative}")
        if getman:
            launch_getman(root, prefix, package.suffix, version)
        else:
            launch_frame(prefix, package.suffix, version)
    else:
        binary = prefix / "show-version"
        if binary.is_symlink() or binary.read_bytes() != program(version):
            raise RuntimeError("Unexpected installed script")
        if subprocess.check_output([binary], text=True, timeout=10).strip() != version:
            raise RuntimeError(f"Wrong version on launch ({version})")
    print(f"Verified {package.suffix} package database and launch at {version}")


def desktop(root, fixtures):
    profile = root / "desktop"
    apps = profile / "data/applications"
    config = profile / "config"
    apps.mkdir(parents=True)
    config.mkdir()
    handler = profile / "receive.py"
    shutil.copyfile(__file__, handler)
    env = dict(os.environ, HOME=str(profile), XDG_DATA_HOME=str(profile / "data"),
               XDG_CONFIG_HOME=str(config), XDG_CACHE_HOME=str(profile / "cache"),
               XDG_CURRENT_DESKTOP="GNOME")
    mime = {"application/vnd.debian.binary-package", "application/x-deb",
            "application/x-debian-package", "application/x-rpm", "application/x-redhat-package-manager"}
    for file in fixtures:
        kind = subprocess.check_output(["xdg-mime", "query", "filetype", file],
                                       env=env, text=True).strip()
        if kind not in mime:
            raise RuntimeError(f"Unknown package type {kind}")
    app = "kit-receive.desktop"
    (apps / app).write_text(f"""[Desktop Entry]
Type=Application
Name=Kit receiver
Exec=/usr/bin/python3 "{handler}" --receive %f
MimeType={';'.join(sorted(mime))};
Terminal=false
""")
    (config / "mimeapps.list").write_text("[Default Applications]\n" + "".join(
        f"{key}={app};\n" for key in sorted(mime)))
    subprocess.run(["update-desktop-database", apps], env=env, check=True)
    for file in fixtures:
        kind = subprocess.check_output(["xdg-mime", "query", "filetype", file],
                                       env=env, text=True).strip()
        registered = subprocess.check_output(["xdg-mime", "query", "default", kind],
                                              env=env, text=True).strip()
        if registered != app:
            raise RuntimeError(f"Missing private handler for {kind}: {registered}")
    return profile


def main():
    if not sys.platform.startswith("linux") or os.geteuid() == 0:
        raise RuntimeError("Run as a regular Linux user under Xvfb and a private D-Bus session")
    if len(sys.argv) == 3 and sys.argv[1] == "--receive":
        receive(Path(sys.argv[2]))
        return
    fvm = ["dart", "pub", "global", "run", "fvm:main"] if "--global-fvm" in sys.argv else ["fvm"]
    with tempfile.TemporaryDirectory(prefix="kit-formats-", dir="/tmp") as tmp:
        root = Path(tmp)
        getman = "--getman" in sys.argv
        flutter = getman or "--flutter" in sys.argv
        base = "build/probe-base" if getman else "example/build/linux/x64/release/bundle"
        before = Path(base) if flutter else None
        after = Path("build/probe-next") if flutter else None
        if "--compare-layouts" in sys.argv:
            if not getman:
                raise ValueError("Layout comparison requires --getman")
            # Use the same two build directories as the default package run.
            # These alternatives are measured offline and never installed.
            zstd = shutil.which("zstd")
            if not zstd:
                raise RuntimeError("Missing Zstandard executable")
            old = packages(root / "old", "1.0.0", before, uncompressed=True)
            new = packages(root / "new", "2.0.0", after, uncompressed=True)
            for original, source in zip(old, new, strict=True):
                subprocess.run([*fvm, "dart", "run", "tool/compare_installers.dart",
                                "--zstd", zstd, original, source], check=True, timeout=300)
            return
        if flutter and not getman:
            verify_tar(root, fvm, before, "1.0.0")
            verify_tar(root, fvm, after, "2.0.0")
        originals = packages(root / "old", "1.0.0", before)
        fixtures = packages(root / "new", "2.0.0", after)
        profile = desktop(root, fixtures)
        for original, source in zip(originals, fixtures, strict=True):
            if getman:
                subprocess.run([*fvm, "dart", "run", "tool/compare_installers.dart",
                                original, source], check=True, timeout=180)
            install_and_launch(root, original, "1.0.0", before, getman=getman)
            architecture = {
                ".deb": "amd64" if flutter else "all",
                ".rpm": "x86_64" if flutter else "noarch",
            }[source.suffix]
            subprocess.run([*fvm, "dart", "run", "tool/handoff.dart", source], check=True,
                           env=dict(os.environ, KIT_PACKAGE_PROFILE=str(profile),
                                    KIT_PACKAGE_ARCH=architecture), timeout=90)
            received = profile / f"received{source.suffix}"
            if received.read_bytes() != source.read_bytes():
                raise RuntimeError("Package changed after handoff")
            install_and_launch(root, received, "2.0.0", after, getman=getman)


if __name__ == "__main__":
    main()
