"""Store and first-install exports use prepared outputs, with no upload."""
from pathlib import Path
import subprocess
import sys
import tarfile
import tempfile
import unittest
import zipfile

from tool.export_build import check_windows_metadata, export


class ExportTest(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.root = Path(tmp.name)
        self.source = self.root / "bundle"
        self.source.mkdir()

    def test_store_outputs_are_unchanged_and_distinct(self):
        for kind, files in {
            "apk": ["AndroidManifest.xml", "classes.dex"],
            "aab": ["BundleConfig.pb", "base/manifest/AndroidManifest.xml"],
            "ipa": ["Payload/Test.app/Info.plist"],
        }.items():
            source = self.source / ("sample." + kind)
            with zipfile.ZipFile(source, "w") as archive:
                for name in files:
                    archive.writestr(name, "test")
            export(kind, source, self.root)
            self.assertEqual(source.read_bytes(), (self.root / ("app." + kind)).read_bytes())
            with zipfile.ZipFile(source, "a") as archive:
                archive.writestr("../unexpected", "test")
            with self.assertRaises(ValueError):
                export(kind, source, self.root)

    def test_web_and_private_inputs(self):
        for name in ["index.html", "flutter_bootstrap.js"]:
            (self.source / name).write_text("test")
        export("web-zip", self.source, self.root)
        with zipfile.ZipFile(self.root / "app.zip") as archive:
            self.assertEqual(archive.read("index.html"), b"test")
        (self.source / "sign.key").write_text("test")
        with self.assertRaises(ValueError):
            export("web", self.source, self.root)
        self.assertFalse((self.root / "web").exists())

    def test_rejects_unsafe_mobile_members_before_committing_output(self):
        link = zipfile.ZipInfo("vendor-link")
        link.create_system = 3
        link.external_attr = 0o120777 << 16
        for unsafe in ["assets/../key", "/absolute", "C:/escape", "nested\\key",
                       "a//b", "assets/.env.local", "credentials/release.jks",
                       "private/key.p12", "app/update_kit.yml", link]:
            with self.subTest(name=unsafe):
                source = self.source / "test.apk"
                with zipfile.ZipFile(source, "w") as archive:
                    archive.writestr("AndroidManifest.xml", "test")
                    archive.writestr("classes.dex", "test")
                    archive.writestr(unsafe, "test")
                with self.assertRaises(ValueError):
                    export("apk", source, self.root)
                self.assertFalse((self.root / "app.apk").exists())

    def test_target_specific_runner_and_reserved_names(self):
        (self.source / "data").mkdir()
        (self.source / "data/app.so").write_bytes(b"code")
        (self.source / "demo.exe").write_bytes(b"app")

        def windows(runner="demo.exe"):
            export("windows-zip", self.source, self.root, "demo", "2.0.0",
                   "windows-x64", runner, "")

        for runner in ["../demo.exe", "missing.exe", "data/app.so"]:
            with self.assertRaises(ValueError):
                windows(runner)
        if sys.platform != "win32":
            invalid = self.source / "con.dll"
            invalid.write_bytes(b"test")
            with self.assertRaises(ValueError):
                windows()
            invalid.unlink()
        windows()
        with zipfile.ZipFile(self.root / "app.zip") as archive:
            self.assertEqual(set(archive.namelist()), {"demo.exe", "data/app.so"})

    @unittest.skipIf(sys.platform == "win32", "Requires POSIX symbolic links")
    def test_export_from_an_aliased_output_root(self):
        output = self.root / "output"
        output.mkdir()
        alias = self.root / "alias"
        alias.symlink_to(output, target_is_directory=True)
        payload = alias / ".payload"
        (payload / "lib").mkdir(parents=True)
        (payload / "lib/libapp.so").write_bytes(b"code")
        (payload / "demo").write_bytes(b"app")
        subprocess.run([sys.executable, "-I", "-B", Path("tool/export_build.py").resolve(),
                        "tar.gz", payload, "demo", "2.0.0", "linux-x64", "demo", ""],
                       cwd=alias, check=True, timeout=30)
        with tarfile.open(output / "app.tar.gz") as archive:
            self.assertEqual(archive.getmember("demo").mode & 0o111, 0o111)

    def test_windows_installer_and_msix_identity_match_native_limits(self):
        def check(kind="msix", version="1.0.0"):
            check_windows_metadata(kind, self.source, "demo", version, "x64", "demo.exe")

        check("msi", "255.255.65535")
        for wrong in ["256.0.0", "1.256.0", "1.2.65536"]:
            with self.assertRaises(ValueError):
                check("msi", wrong)

        manifest = self.source / "AppxManifest.xml"
        identity = ('<Identity Name="demo" Publisher="CN=Kit Test" '
                    'Version="1.0.0.0" ProcessorArchitecture="x64"/>')
        body = ('<Package xmlns="http://schemas.microsoft.com/appx/manifest/foundation/windows10">'
                + identity + '<Applications><Application Executable="demo.exe"/>'
                '</Applications></Package>')
        manifest.write_text(body)
        check()
        for invalid in [
            body.replace("windows10", "unexpected"),
            body.replace(identity, identity * 2),
            body.replace("CN=Kit Test", ""),
            body.replace("<Identity", '<Identity ResourceId="unexpected"'),
            body.replace("demo.exe", "other.exe"),
            body.replace("x64", "arm64"),
            body.replace("1.0.0.0", "1.0.0.1"),
            "<!DOCTYPE Package>" + body,
            body + " " * 1048576,
        ]:
            manifest.write_text(invalid)
            with self.assertRaises(ValueError):
                check()
