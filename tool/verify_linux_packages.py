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


def packages(root, version):
    root.mkdir()
    tree = root / "deb"
    (tree / "DEBIAN").mkdir(parents=True)
    (tree / "DEBIAN/control").write_text(f"""Package: kit-fixture
Version: {version}
Description: Update kit file association fixture
Architecture: all
Maintainer: Kit tests <test@example.invalid>
""")
    binary = tree / "opt/kit-fixture/show-version"
    binary.parent.mkdir(parents=True)
    binary.write_bytes(program(version))
    binary.chmod(0o755)
    deb = root / "fixture.deb"
    subprocess.run(["dpkg-deb", "--build", "--root-owner-group", tree, deb], check=True)

    spec = root / "fixture.spec"
    spec.write_text(f"""Name: kit-fixture
Version: {version}
Release: 1
Summary: Update kit file association fixture
License: MIT
BuildArch: noarch
Prefix: /opt/kit-fixture
AutoReqProv: no

%description
Print the fixture version on launch. No installation scripts.

%install
install -Dm755 {binary} %{{buildroot}}/opt/kit-fixture/show-version

%files
/opt/kit-fixture/show-version
""")
    subprocess.run(["rpmbuild", "-bb", "--define", f"_topdir {root}", spec], check=True)
    rpm, = (root / "RPMS").rglob("*.rpm")
    return deb, rpm


def install_and_launch(root, package, version):
    """Private package databases, no elevated permissions or host-wide writes."""
    if package.suffix == ".deb":
        tree = root / "debian"
        db = tree / "var/lib/dpkg"
        (db / "updates").mkdir(parents=True, exist_ok=True)
        (db / "status").touch()
        subprocess.run(["dpkg", f"--root={tree}", "--force-not-root", "--no-triggers",
                        "--install", package], check=True)
        query = ["dpkg-query", f"--admindir={db}", "-W", "-f=${Version}", "kit-fixture"]
        binary = tree / "opt/kit-fixture/show-version"
    elif package.suffix == ".rpm":
        db = root / "rpm-db"
        prefix = root / "rpm-app"
        rpm = ["rpm", "--dbpath", db]
        if not db.exists():
            subprocess.run([*rpm, "--initdb"], check=True)
        subprocess.run([*rpm, "-U", "--prefix", prefix, "--noscripts", "--notriggers",
                        package], check=True)
        query = [*rpm, "-q", "--qf", "%{VERSION}", "kit-fixture"]
        binary = prefix / "show-version"
    else:
        raise ValueError("Unexpected package type")
    installed = subprocess.check_output(query, text=True).strip()
    if (installed != version or binary.is_symlink() or not binary.resolve().is_relative_to(root)
            or binary.read_bytes() != program(version)):
        raise RuntimeError(f"Unexpected {package.suffix} installation ({installed})")
    launched = subprocess.check_output([binary], text=True, timeout=10).strip()
    if launched != version:
        raise RuntimeError(f"Wrong version on launch ({launched})")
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
        originals = packages(root / "old", "1.0.0")
        fixtures = packages(root / "new", "2.0.0")
        profile = desktop(root, fixtures)
        for original, source in zip(originals, fixtures, strict=True):
            install_and_launch(root, original, "1.0.0")
            subprocess.run([*fvm, "dart", "run", "tool/handoff.dart", source], check=True,
                           env=dict(os.environ, KIT_PACKAGE_PROFILE=str(profile)), timeout=90)
            received = profile / f"received{source.suffix}"
            if received.read_bytes() != source.read_bytes():
                raise RuntimeError("Package changed after handoff")
            install_and_launch(root, received, "2.0.0")


if __name__ == "__main__":
    main()
