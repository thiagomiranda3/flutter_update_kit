"""Package a pair of notarized macOS builds and verify the signed delta."""
import argparse
from pathlib import Path
import plistlib
import subprocess
import sys
import tempfile
from urllib.parse import urlparse


def command(*args):
    return subprocess.run(args, check=True)


def prepare(args):
    url = urlparse(args.prefix)
    if (url.scheme != "https" or not url.hostname or url.username is not None
            or url.port == 0 or any(c.isspace() or c in "?#\\" for c in args.prefix)
            or not args.prefix.endswith("/")):
        raise ValueError("Expected an HTTPS release directory")
    if args.out.exists() or args.out.is_symlink():
        raise FileExistsError(args.out)
    # Keep the public destination absent until all verification has passed.
    with tempfile.TemporaryDirectory(dir=args.out.parent, prefix=".sparkle-") as tmp:
        archives = Path(tmp) / "archives"
        archives.mkdir()
        build(args, archives)
        if args.out.exists() or args.out.is_symlink():
            raise FileExistsError(args.out)
        archives.rename(args.out)


def build(args, archives):
    last = None
    for bundle in [args.before, args.after]:
        settings = plistlib.loads((bundle / "Contents/Info.plist").read_bytes())
        version = int(settings["CFBundleVersion"])
        identity = settings["CFBundleIdentifier"], settings["SUPublicEDKey"]
        public = getattr(args, 'expected_public_key', None)
        if public and identity[1] != public:
            raise ValueError('Sparkle signer differs from SUPublicEDKey')
        if getattr(args, 'expected_identifier', None):
            executable = settings.get('CFBundleExecutable', '')
            if (identity[0] != args.expected_identifier
                    or settings.get('SUFeedURL') != args.prefix + 'appcast.xml'
                    or settings.get('SURequireSignedFeed') is not True
                    or not executable or Path(executable).name != executable
                    or executable in ('.', '..')):
                raise ValueError('Sparkle project does not match Info.plist')
            if bundle == args.after:
                actual = f"{settings['CFBundleShortVersionString']}+{settings['CFBundleVersion']}"
                if actual != args.expected_version:
                    raise ValueError('Sparkle build differs from pubspec.yaml')
            arches = {'macos-universal': ['arm64', 'x86_64'], 'macos-arm64': ['arm64'],
                      'macos-x64': ['x86_64']}[args.expected_target]
            actual_arches = subprocess.check_output(
                ['lipo', '-archs', bundle / 'Contents/MacOS' / executable], text=True).split()
            if not set(arches).issubset(actual_arches):
                raise ValueError('Sparkle runner lacks a required architecture')
        if getattr(args, 'require_staple', False):
            command('xcrun', 'stapler', 'validate', bundle)
        if last and (last[0] >= version or last[1] != identity):
            raise ValueError("Expected increasing builds of the same signed application")
        last = version, identity
        command("codesign", "--verify", "--deep", "--strict", bundle)
        command("spctl", "--assess", "--type", "execute", bundle)
        command("ditto", "-c", "-k", "--keepParent", bundle, archives / f"app-{version}.zip")
    command(args.sdk / "generate_appcast", "--ed-key-file", args.key,
            "--download-url-prefix", args.prefix, archives)
    extra = ['--expected-public-key', public] if public else []
    command(sys.executable, '-B', '-E', '-s', Path(__file__).with_name("verify_sparkle.py"),
            args.sdk, args.key, archives, *extra, '--require-signed-feed')


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    for name in ("sdk", "key", "before", "after", "out"):
        parser.add_argument(name, type=Path)
    parser.add_argument("prefix")
    parser.add_argument("--expected-public-key")
    parser.add_argument("--expected-identifier")
    parser.add_argument("--expected-version")
    parser.add_argument("--expected-target")
    parser.add_argument("--require-staple", action="store_true")
    prepare(parser.parse_args())
