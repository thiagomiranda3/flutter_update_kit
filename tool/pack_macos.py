"""Package a pair of notarized macOS builds and verify the signed delta."""
import argparse
from pathlib import Path
import plistlib
import subprocess
import sys
from urllib.parse import urlparse


def command(*args):
    return subprocess.run(args, check=True)


def prepare(args):
    url = urlparse(args.prefix)
    if (url.scheme != "https" or not url.hostname or url.username or url.password
            or url.query or url.fragment or not args.prefix.endswith("/")):
        raise ValueError("Expected an HTTPS release directory")
    args.out.mkdir()
    last = None
    for bundle in [args.before, args.after]:
        settings = plistlib.loads((bundle / "Contents/Info.plist").read_bytes())
        version = int(settings["CFBundleVersion"])
        identity = settings["CFBundleIdentifier"], settings["SUPublicEDKey"]
        if last and (last[0] >= version or last[1] != identity):
            raise ValueError("Expected increasing builds of the same signed application")
        last = version, identity
        command("codesign", "--verify", "--deep", "--strict", bundle)
        command("spctl", "--assess", "--type", "execute", bundle)
        command("ditto", "-c", "-k", "--keepParent", bundle, args.out / f"app-{version}.zip")
    command(args.sdk / "generate_appcast", "--ed-key-file", args.key,
            "--download-url-prefix", args.prefix, args.out)
    command(args.sdk / "sign_update", "--verify", "--ed-key-file", args.key, args.out / "appcast.xml")
    command(sys.executable, Path(__file__).with_name("verify_sparkle.py"), args.sdk, args.key, args.out)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    for name in ("sdk", "key", "before", "after", "out"):
        parser.add_argument(name, type=Path)
    parser.add_argument("prefix")
    prepare(parser.parse_args())
