"""Check the signatures and reconstruct the newest app from two local archives."""
import argparse
import filecmp
from pathlib import Path
import subprocess
import tempfile
import urllib.parse
import xml.etree.ElementTree as ET

parser = argparse.ArgumentParser(description=__doc__)
parser.add_argument('bin', type=Path, help='Sparkle SDK bin directory')
parser.add_argument('key', type=Path, help='private signing key file, publisher only')
parser.add_argument('archives', type=Path, help='directory with local appcast.xml')
args = parser.parse_args()
ns = '{http://www.andymatuschak.org/xml-namespaces/sparkle}'


def verify(item):
    name = Path(urllib.parse.unquote(urllib.parse.urlparse(item.attrib['url']).path)).name
    path = args.archives.resolve() / name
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
        elif a.is_file() and not filecmp.cmp(a, b, shallow=False):
            raise ValueError('Different bytes in ' + str(name))
        elif a.is_dir() != b.is_dir():
            raise ValueError('Different entry type ' + str(name))


items = ET.parse(args.archives / 'appcast.xml').findall('./channel/item')
new = items[0]
patch = new.find(ns + 'deltas/enclosure')
if patch is None:
    raise ValueError('No delta for newest build')
old = next(i for i in items if i.findtext(ns + 'version') == patch.attrib[ns + 'deltaFrom'])
delta = verify(patch)
before = verify(old.find('enclosure'))
after = verify(new.find('enclosure'))
with tempfile.TemporaryDirectory() as tmp:
    root = Path(tmp)
    for dest, archive in [('before', before), ('after', after)]:
        subprocess.run(['ditto', '-x', '-k', archive, root / dest], check=True)
    source, = (root / 'before').glob('*.app')
    target, = (root / 'after').glob('*.app')
    result = root / 'rebuilt.app'
    subprocess.run([args.bin / 'BinaryDelta', 'apply', source, result, delta], check=True)
    compare(result, target)
    print(f'Bundle contents match. Delta {delta.stat().st_size} B, full {after.stat().st_size} B')
