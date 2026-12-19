"""Check the publisher's accepted single-app ZIP structure without extracting."""
import io
from pathlib import Path
import plistlib
import stat
import tempfile
import unittest
import zipfile

from tool.sparkle_archives import bundle_identity, check_archive


def archive(*extras):
    data = io.BytesIO()
    with zipfile.ZipFile(data, 'w') as output:
        output.writestr('Demo.app/Contents/Info.plist', b'fixture')
        for name, content, mode in extras:
            entry = zipfile.ZipInfo(name)
            entry.create_system = 3
            entry.external_attr = (mode | 0o755) << 16
            output.writestr(entry, content)
    data.seek(0)
    return data


class SparkleArchives(unittest.TestCase):
    def test_framework_layout(self):
        data = archive(('Demo.app/Contents/F/Versions/A/lib', b'app', stat.S_IFREG),
                       ('Demo.app/Contents/F/Versions/Current', b'A', stat.S_IFLNK),
                       ('Demo.app/Contents/F/lib', b'Versions/Current/lib', stat.S_IFLNK),
                       ('__MACOSX/Demo.app/._Contents', b'meta', stat.S_IFREG))
        self.assertEqual(check_archive(data), 'Demo.app')

    def test_unexpected_paths(self):
        for name in ('other.app/Contents/Info.plist', 'demo.txt', 'Demo.app/../other',
                     '/Demo.app', 'Demo.app//file', 'Demo.app/Contents/info.PLIST'):
            with self.subTest(name=name), self.assertRaises(ValueError):
                check_archive(archive((name, b'file', stat.S_IFREG)))

    def test_links_and_special_entries(self):
        for target in (b'/tmp', b'../outside', b'./unknown', bytes(4097)):
            with self.subTest(target=target[:15]), self.assertRaises(ValueError):
                check_archive(archive(('Demo.app/link', target, stat.S_IFLNK)))
        with self.assertRaises(ValueError):
            check_archive(archive(('Demo.app/pipe', b'', stat.S_IFIFO)))
        with self.assertRaises(ValueError):
            check_archive(archive(('Demo.app/link/file', b'data', stat.S_IFREG),
                                  ('Demo.app/link', b'Contents', stat.S_IFLNK)))

    def test_truncation(self):
        with self.assertRaises(zipfile.BadZipFile):
            check_archive(io.BytesIO(archive().getvalue()[:-12]))

    def test_metadata_and_executable(self):
        with tempfile.TemporaryDirectory() as tmp:
            app = Path(tmp)
            binary = app / 'Contents/MacOS/demo'
            binary.parent.mkdir(parents=True)
            binary.touch(mode=0o600)
            info = app / 'Contents/Info.plist'
            settings = dict(CFBundleIdentifier='test.app', CFBundleVersion='2',
                            CFBundleExecutable='demo', SUPublicEDKey='fixture',
                            SURequireSignedFeed=True, SURequireFeedBundleIdentifier=True)
            info.write_bytes(plistlib.dumps(settings))
            ids = {'test.app'}
            with self.assertRaisesRegex(ValueError, 'non-executable'):
                bundle_identity(app, '2', True, ids)
            binary.chmod(0o755)
            for build, signed, allowed in [('1', True, ids), ('2', False, ids), ('2', True, set())]:
                with self.assertRaises(ValueError):
                    bundle_identity(app, build, signed, allowed)
            self.assertEqual(bundle_identity(app, '2', True, ids), ('test.app', 'fixture'))
            # Older Getman fixtures sign the ZIPs and delta without signing the XML.
            settings.pop('SURequireSignedFeed')
            settings.pop('SURequireFeedBundleIdentifier')
            info.write_bytes(plistlib.dumps(settings))
            self.assertEqual(bundle_identity(app, '2', False, set()), ('test.app', 'fixture'))
