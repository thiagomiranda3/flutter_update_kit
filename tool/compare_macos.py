"""Use identical Flutter inputs for Sparkle and Velopack on macOS."""
import argparse
import hashlib
import json
from pathlib import Path
import subprocess
import tempfile
from zipfile import ZipFile

from rehearse_sparkle import build, digest, inventory, NAME, rehearse, require
from sparkle_host import SparkleHost


def payload(path):
    with ZipFile(path) as archive:
        files = [name for name in archive.namelist() if name.startswith('lib/app/')]
        require(files and len(files) == len(set(files)), 'Invalid application payload')
        return {name: hashlib.sha256(archive.read(name)).hexdigest() for name in files}


def compare(root, program):
    def vpk(*args):
        subprocess.run([program, *args], cwd=root, timeout=180, check=True)

    packages = root / 'packages'
    def full(n):
        return packages / f'Editor-{n}.0.0-osx-full.nupkg'
    def delta(n):
        return packages / f'Editor-{n}.0.0-osx-delta.nupkg'
    for n in (1, 2, 3):
        app = root / f'signed-{n}' / NAME
        original = inventory(app)
        vpk('pack', '--packId', 'Editor', '--packVersion', f'{n}.0.0', '--packDir', app,
            '--outputDir', packages, '--mainExe', app.stem)
        require(inventory(app) == original, 'Input changed during packaging')
        print(json.dumps(dict(velopack=n, full=full(n).stat().st_size,
                              delta=delta(n).stat().st_size if n > 1 else None)), flush=True)
    direct = root / 'direct.nupkg'
    vpk('delta', 'generate', '--base', full(1), '--new', full(3), '--output', direct)
    for start, end, patches in [(1, 2, [delta(2)]), (2, 3, [delta(3)]),
                                (1, 3, [delta(2), delta(3)]), (1, 3, [direct])]:
        target = root / f'rebuilt-{start}-{end}-{len(patches)}.nupkg'
        vpk('delta', 'patch', '--base', full(start),
            *[arg for patch in patches for arg in ('--patch', patch)], '--output', target)
        result = payload(target)
        require(result == payload(full(end)), 'Reconstructed application differs')
        print(json.dumps(dict(start=start, end=end, hops=len(patches), verifiedEntries=len(result),
                              bytes=sum(p.stat().st_size for p in patches))), flush=True)
    broken = root / 'incomplete.nupkg'
    broken.write_bytes(delta(3).read_bytes()[:delta(3).stat().st_size // 2])
    before = digest(full(2))
    incomplete = subprocess.run([program, 'delta', 'patch', '--base', full(2),
                                 '--patch', broken, '--output', root / 'failed.nupkg'],
                                cwd=root, timeout=60, capture_output=True)
    require(incomplete.returncode != 0 and digest(full(2)) == before, 'Missing rejection or changed base')
    print('Rejected truncated package and retained base', flush=True)


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--vpk', required=True, type=Path, help='Path to installed vpk executable')
    parser.add_argument('revision', nargs='?', default='HEAD')
    args = parser.parse_args()
    program = args.vpk.resolve(strict=True)
    with tempfile.TemporaryDirectory(dir='/private/tmp') as work, SparkleHost() as server:
        root = Path(work)
        identity = build(root, args.revision, frames=True, host=server, change_runner=True)
        require(digest(root / '2' / NAME / 'Contents/MacOS/update_kit_example') !=
                digest(root / '3' / NAME / 'Contents/MacOS/update_kit_example'), 'No runner change')
        rehearse(root, identity, server)
        compare(root, program)
