"""Build data-only DEB and RPM fixtures. Never install them or edit the user's desktop."""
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
    if (staged.parent.parent != root or staged.suffix != expected.suffix
            or staged.read_bytes() != expected.read_bytes()):
        raise RuntimeError("Unexpected desktop payload")
    (root / "receipt").write_text(hashlib.sha256(staged.read_bytes()).hexdigest())
    (root / "receipt").rename(root / "started")


def packages(root):
    tree = root / "deb"
    (tree / "DEBIAN").mkdir(parents=True)
    (tree / "DEBIAN/control").write_text("""Package: kit-fixture
Version: 2.0.0
Description: Update kit file association fixture
Architecture: all
Maintainer: Kit tests <test@example.invalid>
""")
    data = tree / "usr/share/kit-fixture"
    data.mkdir(parents=True)
    (data / "version").write_text("2.0.0")
    deb = root / "fixture.deb"
    subprocess.run(["dpkg-deb", "--build", "--root-owner-group", tree, deb], check=True)

    spec = root / "fixture.spec"
    spec.write_text("""Name: kit-fixture
Version: 2.0.0
Release: 1
Summary: Update kit file association fixture
License: MIT
BuildArch: noarch

%description
Data only

%install
mkdir -p %{buildroot}/usr/share/kit-fixture
echo 2.0.0 > %{buildroot}/usr/share/kit-fixture/version

%files
/usr/share/kit-fixture/version
""")
    subprocess.run(["rpmbuild", "-bb", "--define", f"_topdir {root}", spec], check=True)
    rpm, = (root / "RPMS").rglob("*.rpm")
    return deb, rpm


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
        fixtures = packages(root)
        profile = desktop(root, fixtures)
        for source in fixtures:
            subprocess.run([*fvm, "dart", "run", "tool/handoff.dart", source], check=True,
                           env=dict(os.environ, KIT_PACKAGE_PROFILE=str(profile)), timeout=90)


if __name__ == "__main__":
    main()
