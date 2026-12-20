"""Exercise the publisher's archive checks on a disposable Flutter release."""
import argparse
from pathlib import Path
import plistlib
import subprocess
import sys
import tempfile


def probe(build, global_fvm):
    sdk = build / 'SourcePackages/artifacts/sparkle/Sparkle/bin'
    source, = (build / 'Build/Products/Release').glob('*.app')
    with tempfile.TemporaryDirectory() as tmp:
        root = Path(tmp)
        key = root / 'signing.key'
        key.touch(mode=0o600)
        fvm = ['dart', 'pub', 'global', 'run', 'fvm:main'] if global_fvm else ['fvm']
        with key.open('wb') as out:
            result = subprocess.run([*fvm, 'dart', 'run', 'bin/update_kit.dart', 'keygen'],
                                    check=True, stdout=out, stderr=subprocess.PIPE)
        public, = [line.removeprefix('Public key: ') for line in result.stderr.decode().splitlines()
                   if line.startswith('Public key: ')]
        archives = root / 'archives'
        archives.mkdir()
        for number in (1, 2):
            app = root / str(number) / source.name
            app.parent.mkdir()
            subprocess.run(['ditto', source, app], check=True)
            info = app / 'Contents/Info.plist'
            settings = plistlib.loads(info.read_bytes())
            settings.update(CFBundleVersion=str(number), CFBundleShortVersionString=f'1.0.{number}',
                            SURequireSignedFeed=True, SUVerifyUpdateBeforeExtraction=True,
                            SURequireFeedBundleIdentifier=True, SUPublicEDKey=public,
                            SUFeedURL='https://example.invalid/appcast.xml')
            info.write_bytes(plistlib.dumps(settings))
            (app / 'Contents/Resources/revision.txt').write_text(str(number))
            subprocess.run(['codesign', '--force', '--sign', '-', app], check=True)
            subprocess.run(['ditto', '-c', '-k', '--keepParent', app,
                            archives / f'example-{number}.zip'], check=True)
        subprocess.run([sdk / 'generate_appcast', '--ed-key-file', key,
                        '--download-url-prefix', 'https://example.invalid/', archives], check=True)
        verify = [sys.executable, '-B', Path(__file__).with_name('verify_sparkle.py'),
                  sdk, key, archives, '--require-signed-feed']
        subprocess.run(verify, check=True)
        publisher = [*fvm, 'dart', 'run', 'bin/update_kit.dart']
        check = [*publisher, 'verify-sparkle', sdk, archives]
        with key.open('rb') as seed:
            subprocess.run(check, stdin=seed, check=True)
        wrong = subprocess.run(check, input=b'BwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwc=',
                               capture_output=True)
        if not wrong.returncode or b'BwcHBwcH' in wrong.stderr + wrong.stdout:
            raise RuntimeError('Unexpected handling of a different signer')
        print('Rejected different signer without logging seed')
        dest = root / 'production'
        with key.open('rb') as seed:
            attempt = subprocess.run(
                [*publisher, 'release', 'macos', sdk, root / '1' / source.name,
                 root / '2' / source.name, dest, 'https://example.invalid/'],
                stdin=seed, capture_output=True)
        if not attempt.returncode or dest.exists() or list(root.glob('.sparkle-*')):
            raise RuntimeError('Production release must reject ad hoc builds')
        print('Production release rejected ad hoc builds')
        delta, = archives.glob('*.delta')
        for path in [archives / 'appcast.xml', delta, archives / 'example-2.zip']:
            with path.open('r+b') as file:
                offset = path.stat().st_size // 2
                file.seek(offset)
                original = file.read(1)
                file.seek(offset)
                file.write(bytes([original[0] ^ 1]))
            result = subprocess.run(verify, capture_output=True)
            if not result.returncode or b'sign_update' not in result.stderr:
                raise RuntimeError('Expected signature rejection for ' + path.name)
            print('Rejected damaged ' + path.name)
            with path.open('r+b') as file:
                file.seek(offset)
                file.write(original)


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('build', type=Path, help='Flutter build/macos directory')
    parser.add_argument('--global-fvm', action='store_true')
    args = parser.parse_args()
    probe(args.build.resolve(), args.global_fvm)
