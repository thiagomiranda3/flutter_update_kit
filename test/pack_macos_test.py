"""Exercise Sparkle packaging transaction boundaries without a signing identity."""
import argparse
from pathlib import Path
import plistlib
import subprocess
import tempfile
import unittest
from unittest.mock import patch

from tool.pack_macos import prepare


class PackageMacOS(unittest.TestCase):
    def setUp(self):
        directory = tempfile.TemporaryDirectory()
        self.addCleanup(directory.cleanup)
        root = Path(directory.name)
        self.args = argparse.Namespace(before=root / 'before.app', after=root / 'after.app',
                                       sdk=root / 'bin', key=root / 'test.key', out=root / 'out',
                                       prefix='https://example.invalid/beta/')
        for version, bundle in enumerate((self.args.before, self.args.after), 1):
            settings = dict(CFBundleVersion=str(version), CFBundleIdentifier='test.app',
                            SUPublicEDKey='placeholder')
            (bundle / 'Contents').mkdir(parents=True)
            (bundle / 'Contents/Info.plist').write_bytes(plistlib.dumps(settings))

    def simulate(self, *args):
        self.assertFalse(self.args.out.exists())
        if args[0] == 'ditto':
            args[-1].touch()
        if args[0] == self.args.sdk / 'generate_appcast':
            (args[-1] / 'appcast.xml').touch()

    def test_failed_verification_can_retry_the_same_destination(self):
        def fail_check(*args):
            self.simulate(*args)
            if args[-1] == '--require-signed-feed':
                raise subprocess.CalledProcessError(1, args)

        with patch('tool.pack_macos.command', side_effect=fail_check):
            with self.assertRaises(subprocess.CalledProcessError):
                prepare(self.args)
        self.assertFalse(self.args.out.exists())
        self.assertFalse(list(self.args.out.parent.glob('.sparkle-*')))
        with patch('tool.pack_macos.command', side_effect=self.simulate):
            prepare(self.args)
        self.assertEqual({file.name for file in self.args.out.iterdir()},
                         {'app-1.zip', 'app-2.zip', 'appcast.xml'})

    def test_public_key_mismatch_stops_before_signing(self):
        self.args.expected_public_key = 'other'
        with patch('tool.pack_macos.command') as run:
            with self.assertRaisesRegex(ValueError, 'SUPublicEDKey'):
                prepare(self.args)
            run.assert_not_called()
        self.assertFalse(self.args.out.exists())

    def test_existing_output_and_invalid_prefix_never_start_signing(self):
        with patch('tool.pack_macos.command') as run:
            self.args.out.mkdir()
            with self.assertRaises(FileExistsError):
                prepare(self.args)
            for prefix in ['https://@host/', 'https://a:bogus/', 'https://a/b c/',
                           'http://host/', 'https://host/?token/', 'https://host/dir']:
                self.args.prefix = prefix
                with self.assertRaises(ValueError):
                    prepare(self.args)
            run.assert_not_called()

    @patch('tool.pack_macos.subprocess.check_output')
    def test_project_requires_feed_architecture_staple_and_current_pubspec(self, examine):
        self.args.expected_identifier = 'test.app'
        self.args.expected_version = '1.0.0+2'
        self.args.expected_target = 'macos-universal'
        self.args.require_staple = True
        for bundle in (self.args.before, self.args.after):
            info = bundle / 'Contents/Info.plist'
            data = plistlib.loads(info.read_bytes())
            data.update(CFBundleShortVersionString='1.0.0', CFBundleExecutable='test',
                        SUFeedURL=self.args.prefix + 'appcast.xml', SURequireSignedFeed=True)
            info.write_bytes(plistlib.dumps(data))
        with patch('tool.pack_macos.command', side_effect=self.simulate) as run:
            examine.return_value = 'arm64'
            with self.assertRaisesRegex(ValueError, 'architecture'):
                prepare(self.args)
            examine.return_value = 'x86_64 arm64\n'
            self.args.expected_version = '1.0.0+3'
            with self.assertRaisesRegex(ValueError, 'pubspec'):
                prepare(self.args)
            self.assertFalse(self.args.out.exists())
            self.args.expected_version = '1.0.0+2'
            prepare(self.args)
            for bundle in (self.args.before, self.args.after):
                examine.assert_any_call(['lipo', '-archs', bundle / 'Contents/MacOS/test'],
                                        text=True)
                run.assert_any_call('xcrun', 'stapler', 'validate', bundle)
