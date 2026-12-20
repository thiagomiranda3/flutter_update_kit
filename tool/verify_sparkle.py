"""Check the signatures and reconstruct the newest app from two local archives."""
import argparse
import filecmp
from pathlib import Path
import stat
import subprocess
import tempfile
import urllib.parse
import xml.etree.ElementTree as ET

from sparkle_archives import bundle_identity, check_archive

parser = argparse.ArgumentParser(description=__doc__)
parser.add_argument('bin', type=Path, help='Sparkle SDK bin directory')
parser.add_argument('key', type=Path, help='private signing key file, publisher only')
parser.add_argument('archives', type=Path, help='directory with local appcast.xml')
parser.add_argument('--expected-public-key')
parser.add_argument('--require-signed-feed', action='store_true',
                    help='reject legacy archive-only feeds before reading any items')
args = parser.parse_args()
ns = '{http://www.andymatuschak.org/xml-namespaces/sparkle}'


def verify(item):
    name = Path(urllib.parse.unquote(urllib.parse.urlparse(item.attrib['url']).path)).name
    path = args.archives.resolve() / name
    if path.is_symlink() or not path.is_file():
        raise ValueError('Expected a local regular file')
    if path.stat().st_size != int(item.attrib['length']):
        raise ValueError('Incorrect length for ' + name)
    subprocess.run([args.bin / 'sign_update', '--verify', '--ed-key-file', args.key,
                    path, item.attrib[ns + 'edSignature']], check=True)
    return path


def compare(left, right):
    nodes = {node.relative_to(left) for node in left.rglob('*')}
    if nodes != {node.relative_to(right) for node in right.rglob('*')}:
        raise ValueError('Different bundle entries')
    for name in nodes:
        a, b = left / name, right / name
        if a.is_symlink() or b.is_symlink():
            if not (a.is_symlink() and b.is_symlink() and a.readlink() == b.readlink()):
                raise ValueError('Different symbolic link ' + str(name))
        elif stat.S_IFMT(a.stat().st_mode) != stat.S_IFMT(b.stat().st_mode):
            raise ValueError('Different entry type ' + str(name))
        elif stat.S_IMODE(a.stat().st_mode) != stat.S_IMODE(b.stat().st_mode):
            raise ValueError('Different permissions in ' + str(name))
        elif a.is_file() and not filecmp.cmp(a, b, shallow=False):
            raise ValueError('Different bytes in ' + str(name))


feed = args.archives / 'appcast.xml'
if feed.is_symlink() or not feed.is_file():
    raise ValueError('Missing local appcast')
signed = args.require_signed_feed or b'edSignature:' in feed.read_bytes()
if signed:
    subprocess.run([args.bin / 'sign_update', '--verify', '--ed-key-file', args.key,
                    feed], check=True)
else:
    print('Legacy archive-only check. Appcast metadata is unsigned.')
channel = ET.parse(feed).find('./channel')
identifiers = {node.text for node in channel.findall(ns + 'bundleIdentifier')}
items = channel.findall('item')
new = items[0]
patch = new.find(ns + 'deltas/enclosure')
if patch is None:
    raise ValueError('No delta for newest build')
old = next(i for i in items if i.findtext(ns + 'version') == patch.attrib[ns + 'deltaFrom'])
delta = verify(patch)
before = verify(old.find('enclosure'))
after = verify(new.find('enclosure'))
source_name = check_archive(before)
target_name = check_archive(after)
with tempfile.TemporaryDirectory() as tmp:
    root = Path(tmp)
    for dest, archive in [('before', before), ('after', after)]:
        subprocess.run(['ditto', '-x', '-k', archive, root / dest], check=True)
    source = root / 'before' / source_name
    target = root / 'after' / target_name
    identity = bundle_identity(source, old.findtext(ns + 'version'), signed, identifiers)
    if args.expected_public_key and identity[1] != args.expected_public_key:
        raise ValueError('Archived application expects a different Sparkle key')
    if identity != bundle_identity(target, new.findtext(ns + 'version'), signed, identifiers):
        raise ValueError('Application identity or Sparkle key changed')
    result = root / 'rebuilt.app'
    subprocess.run([args.bin / 'BinaryDelta', 'apply', source, result, delta], check=True)
    compare(result, target)
    if args.require_signed_feed:
        for app in (source, target, result):
            subprocess.run(['codesign', '--verify', '--deep', '--strict', app], check=True)
    print(f'Bundle contents match. Delta {delta.stat().st_size} B, full {after.stat().st_size} B')
