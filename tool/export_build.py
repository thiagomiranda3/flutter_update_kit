"""First-install and store exports from trusted, prebuilt Flutter outputs.

Called by the publisher inside a new private staging directory. Never installs,
uploads, signs or executes an application. No third-party Python dependencies.
"""
from pathlib import Path
import os
import re
import shutil
import stat
import subprocess
import sys
import tarfile
import tempfile
import uuid
import xml.etree.ElementTree as ET
import zipfile


def require(condition):
    if not condition:
        raise ValueError("Unexpected build layout, metadata or host")


def run(*command):
    subprocess.run(command, check=True, stdin=subprocess.DEVNULL, timeout=480)


def check_name(name):
    lower = name.lower()
    require(name not in ("", ".", "..") and "\\" not in name and ":" not in name
            and not lower.startswith(".env") and lower not in ("update_kit.yaml", "update_kit.yml")
            and not lower.endswith((".key", ".pem", ".pfx", ".p12", ".jks", ".keystore")))


def files(root, *, windows=False):
    require(root.is_dir() and not root.is_symlink())
    seen = set()
    for path in sorted(root.rglob("*")):
        require(not path.is_symlink() and (path.is_file() or path.is_dir()))
        check_name(path.name)
        if windows:
            # Cross-host ZIP exports must still unpack without collisions on Windows.
            key = path.relative_to(root).as_posix().casefold()
            require(key not in seen and not path.name.endswith((" ", "."))
                    and not re.search(r'[<>"|?*\x00-\x1f]', path.name)
                    and not re.match(r"(?i)^(con|prn|aux|nul|com[0-9]|lpt[0-9])(\.|$)", path.name))
            seen.add(key)
        if path.is_file():
            yield path


def mobile(kind, source, dest):
    require(source.is_file() and not source.is_symlink() and source.suffix == "." + kind)
    # Keep invalid input out of the final destination. Verify the actual
    # staged bytes and bound work before expanding any compressed data.
    with tempfile.TemporaryDirectory(dir=dest.parent) as tmp:
        copy = Path(tmp) / dest.name
        shutil.copyfile(source, copy)
        check_mobile(kind, copy)
        copy.replace(dest)


def check_mobile(kind, copy):
    with zipfile.ZipFile(copy) as archive:
        names = set()
        members = set()
        for item in archive.infolist():
            require(item.orig_filename == item.filename and not item.flag_bits & 1)
            name = item.filename.removesuffix("/")
            for part in name.split("/"):
                check_name(part)
            mode = stat.S_IFMT(item.external_attr >> 16)
            require(mode in (0, stat.S_IFDIR if item.is_dir() else stat.S_IFREG)
                    and name not in members)
            members.add(name)
            if not item.is_dir():
                names.add(name)
        require(sum(item.file_size for item in archive.infolist()) <= 16 * 1024**3)
        if kind == "ipa":
            require(sum(bool(re.fullmatch(r"Payload/[^/]+\.app/Info\.plist", n))
                        for n in names) == 1)
        elif kind == "apk":
            require({"AndroidManifest.xml", "classes.dex"}.issubset(names))
        else:
            require({"BundleConfig.pb", "base/manifest/AndroidManifest.xml"}.issubset(names))
        require(archive.testzip() is None)


def check_windows_metadata(kind, source, app, version, arch, runner):
    major, minor, patch = map(int, version.split("."))
    if kind == "msi":
        # Windows Installer ProductVersion fields have different widths.
        require(major <= 255 and minor <= 255 and patch <= 65535)
        return
    require(max(major, minor, patch) <= 65535 and 3 <= len(app) <= 50)
    # Keep the export within the kit's native MSIX identity reader profile.
    manifest = source / "AppxManifest.xml"
    require(0 < manifest.stat().st_size <= 1048576)
    xml = manifest.read_bytes()
    require(b"<!DOCTYPE" not in xml and b"\x00" not in xml)
    root = ET.fromstring(xml)
    ns = {"m": "http://schemas.microsoft.com/appx/manifest/foundation/windows10"}
    identities = root.findall("m:Identity", ns)
    require(root.tag == "{" + ns["m"] + "}Package" and len(identities) == 1)
    identity = identities[0]
    require(identity.get("Name") == app and identity.get("Publisher", "").strip()
            and not identity.get("ResourceId")
            and identity.get("Version") == version + ".0"
            and identity.get("ProcessorArchitecture") == arch
            and any(item.get("Executable") == runner
                    for item in root.findall("./m:Applications/m:Application", ns)))


def windows(kind, source, dest, app, version, arch, runner, tool):
    require(sys.platform == "win32" and tool.is_absolute() and tool.is_file())
    check_windows_metadata(kind, source, app, version, arch, runner)
    if kind == "msix":
        require(tool.name.lower() == "makeappx.exe")
        run(tool, "pack", "/d", source, "/p", dest, "/no")
        return
    require(tool.name.lower() == "wix.exe")
    code = uuid.uuid5(uuid.NAMESPACE_URL, f"flutter-update-kit/{app}/{arch}")
    Path("package.wxs").write_text(f"""<Wix xmlns="http://wixtoolset.org/schemas/v4/wxs">
  <Package Name="{app}" Manufacturer="{app}" Version="{version}" UpgradeCode="{code}">
    <MajorUpgrade DowngradeErrorMessage="A newer version is already installed." />
    <MediaTemplate EmbedCab="yes" />
    <StandardDirectory Id="ProgramFiles64Folder">
      <Directory Id="INSTALLFOLDER" Name="{app}" />
    </StandardDirectory>
    <Feature Id="Main"><Files Directory="INSTALLFOLDER" Include="payload\\**" /></Feature>
  </Package>
</Wix>""")
    run(tool, "build", "-arch", arch, "-o", "output.msi", "package.wxs")
    shutil.move("output.msi", dest)


def linux(kind, source, dest, app, version, arch, license_id):
    require(sys.platform.startswith("linux") and re.fullmatch("[a-z0-9][a-z0-9.-]+", app))
    payload = Path("tree/opt") / app
    payload.parent.mkdir(parents=True)
    shutil.move(source, payload)
    if kind == "deb":
        Path("tree/DEBIAN").mkdir()
        Path("tree/DEBIAN/control").write_text(f"""Package: {app}
Version: {version}
Architecture: {"amd64" if arch == "x64" else "arm64"}
Maintainer: {app}
Description: {app} desktop application
Depends: libgtk-3-0
""")
        run("/usr/bin/dpkg-deb", "--build", "--root-owner-group", "tree", dest)
        return
    require(re.fullmatch(r"[a-zA-Z0-9.+-]{1,80}", license_id))
    Path("package.spec").write_text(f"""Name: {app}
Version: {version}
Release: 1
Summary: {app} desktop application
License: {license_id}
BuildArch: {"x86_64" if arch == "x64" else "aarch64"}
%global __os_install_post %{{nil}}
%global _build_id_links none
%description
{app} desktop application
%install
mkdir -p "%{{buildroot}}/opt"
cp -a "%{{_topdir}}/tree/opt/{app}" "%{{buildroot}}/opt/"
%files
%defattr(-,root,root,-)
/opt/{app}
""")
    require(re.fullmatch(r"[/a-zA-Z0-9._-]+", str(Path.cwd())))
    run("/usr/bin/rpmbuild", "-bb", "--define", f"_topdir {Path.cwd()}", "package.spec")
    package, = Path("RPMS").rglob("*.rpm")
    shutil.move(package, dest)


def export(kind, source, output, *metadata):
    if kind in ("apk", "aab", "ipa"):
        mobile(kind, source, output / ("app." + kind))
        return
    if kind in ("dmg", "pkg"):
        require(sys.platform == "darwin" and source.suffix == ".app" and not source.is_symlink())
        run("/usr/bin/codesign", "--verify", "--deep", "--strict", source)
        if kind == "pkg":
            run("/usr/bin/productbuild", "--component", source, "/Applications", output / "app.pkg")
        else:
            run("/usr/bin/hdiutil", "create", "-srcfolder", source, "-format", "UDZO", output / "app.dmg")
            run("/usr/bin/hdiutil", "verify", output / "app.dmg")
        return
    members = list(files(source, windows=kind in ("msi", "msix", "windows-zip")))
    if kind in ("web", "web-zip"):
        require((source / "index.html").is_file() and (source / "flutter_bootstrap.js").is_file())
        if kind == "web":
            shutil.copytree(source, output / "web")
            return
    else:
        app, version, target, runner, option = metadata
        platform, arch = target.split("-")
        require(re.fullmatch(r"[a-zA-Z0-9][a-zA-Z0-9.-]{0,99}", app)
                and re.fullmatch(r"[0-9]+\.[0-9]+\.[0-9]+", version)
                and arch in ("x64", "arm64")
                and platform == ("windows" if kind in ("msi", "msix", "windows-zip") else "linux"))
        require(re.fullmatch(r"[a-zA-Z0-9][a-zA-Z0-9._+-]{0,179}", runner)
                and (source / runner).is_file()
                and runner.lower().endswith(".exe") == (platform == "windows"))
        code = source / ("data/app.so" if platform == "windows" else "lib/libapp.so")
        require(code.is_file() and code.stat().st_size > 0)
        if platform == "linux":
            # The staged copy is private to this process. Reject host formats
            # that cannot preserve executable modes.
            require(os.name == "posix")
            (source / runner).chmod(0o755)
    if kind in ("web-zip", "windows-zip"):
        with zipfile.ZipFile(output / "app.zip", "x", zipfile.ZIP_DEFLATED) as archive:
            for item in members:
                archive.write(item, item.relative_to(source).as_posix())
    elif kind == "tar.gz":
        with tarfile.open(output / "app.tar.gz", "x:gz") as archive:
            for item in members:
                archive.add(item, item.relative_to(source).as_posix(), recursive=False)
    elif kind in ("deb", "rpm"):
        linux(kind, source, output / ("app." + kind), app, version, arch, option)
    elif kind in ("msi", "msix"):
        windows(kind, source, output / ("app." + kind), app, version, arch, runner, Path(option))
    else:
        raise ValueError("Unknown format")


if __name__ == "__main__":
    # Desktop inputs are private copies made and validated by the Dart CLI.
    kind, path, *settings = sys.argv[1:]
    output = Path.cwd()
    with tempfile.TemporaryDirectory(dir=output) as tmp:
        try:
            os.chdir(tmp)
            # Compilers may initialize caches on first use. Keep those files
            # out of the one-artifact output directory expected by the CLI.
            if os.name == "nt":
                os.environ.update(HOME=tmp, USERPROFILE=tmp, DOTNET_CLI_HOME=tmp,
                                  TEMP=tmp, TMP=tmp, DOTNET_CLI_TELEMETRY_OPTOUT="1")
            source = Path(path)
            if settings:
                # macOS canonicalizes /var and /tmp in Path.cwd(), whereas
                # the Dart publisher may pass their non-canonical aliases.
                require(source.is_absolute() and source.name == ".payload"
                        and source.parent.samefile(output) and not source.is_symlink())
                source = source.rename(Path.cwd() / "payload")
            export(kind, source, output, *settings)
        finally:
            os.chdir(output)
