"""Build three disposable macOS releases for the HTTPS transfer experiment."""
import argparse
import hashlib
from pathlib import Path
import subprocess
import tempfile

from probe_getman_startup import build, prepare, replace, run


def digest(path):
    return hashlib.sha256(path.read_bytes()).hexdigest()


def assemble(app, out):
    versions = []
    for number in (1, 2, 3):
        replace(app / 'pubspec.yaml',
                'version: ' + ('1.13.0+2' if number == 1 else f'{number-1}.0.0+{number-1}'),
                f'version: {number}.0.0+{number}')
        if number == 2:
            replace(app / 'lib/features/updates/presentation/update_decision.dart',
                    "final parts = v.split('.');",
                    "final parts = v.replaceFirst(RegExp(r'^v'), '').split('.');")
        if number == 3:
            replace(app / 'native/getman_core/src/lib.rs', 'start + 4096', 'start + 4095')
        product = build(app, f'build-{number}').parents[2]
        run(app, 'codesign', '--force', '--sign', '-', '--preserve-metadata=entitlements', product)
        run(app, 'codesign', '--verify', '--deep', '--strict', product)
        version = subprocess.check_output(['plutil', '-extract', 'CFBundleShortVersionString',
                                           'raw', '-o', '-', product / 'Contents/Info.plist'], text=True)
        if version.strip() != f'{number}.0.0':
            raise RuntimeError('Wrong bundled version')
        frameworks = product / 'Contents/Frameworks'
        core = frameworks / 'getman_core.framework/getman_core'
        versions.append(digest(core))
        print('Native', number, versions[-1], flush=True)
        dest = out / f'{number}.zip'
        # Keep the installed app name constant between the three inputs.
        named = product.with_name('getman.app')
        product.rename(named)
        run(app, 'ditto', '-c', '-k', '--keepParent', named, dest)
        named.rename(product)
        print('Archive', number, dest.stat().st_size, digest(dest), flush=True)
    if versions[0] != versions[1] or versions[1] == versions[2]:
        raise RuntimeError('Expected the Rust library to change only in v3')


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('checkout', type=Path)
    parser.add_argument('output', type=Path)
    args = parser.parse_args()
    out = args.output.resolve()
    out.mkdir()
    with tempfile.TemporaryDirectory(prefix='getman-release-') as directory:
        assemble(prepare(args.checkout.resolve(), Path(directory).resolve()), out)
