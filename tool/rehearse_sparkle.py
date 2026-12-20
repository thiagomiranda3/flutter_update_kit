"""Reconstruct three isolated macOS examples, optionally rendering a test editor."""
import argparse
from contextlib import nullcontext
import hashlib
import json
import os
from pathlib import Path
import platform
import plistlib
import secrets
import subprocess
import tempfile
from urllib.parse import unquote, urlparse
import xml.etree.ElementTree as ET

from sparkle_archives import bundle_identity, check_archive
from sparkle_host import SparkleHost

KIT = Path(__file__).resolve().parents[1]
NAME = 'update_kit_example.app'
IDENTIFIER = 'com.example.updateKitExample'
NS = '{http://www.andymatuschak.org/xml-namespaces/sparkle}'
PREFIX = 'https://example.invalid/'


def run(*args, **options):
    return subprocess.run(args, check=True, **options)


def require(ok, reason):
    if not ok:
        raise RuntimeError(reason)


def prepare_editor(repo, identifier, host=None):
    app = repo / 'example'
    config = app / 'macos/Runner/Configs/AppInfo.xcconfig'
    setting = 'PRODUCT_BUNDLE_IDENTIFIER = ' + IDENTIFIER
    text = config.read_text()
    require(text.splitlines().count(setting) == 1, 'Unexpected Runner identifier')
    config.write_text(text.replace(setting, 'PRODUCT_BUNDLE_IDENTIFIER = ' + identifier))
    source = (repo / '.github/probes/frame.dart').read_text()
    editor = source[source.index('Future<void> _renderEditor('):]
    if host:
        rights = app / 'macos/Runner/Release.entitlements'
        info = plistlib.loads(rights.read_bytes())
        require(info['com.apple.security.app-sandbox'], 'Expected sandbox')
        info['com.apple.security.network.client'] = True
        info['com.apple.security.temporary-exception.mach-lookup.global-name'] = [
            '$(PRODUCT_BUNDLE_IDENTIFIER)-spks', '$(PRODUCT_BUNDLE_IDENTIFIER)-spki']
        rights.write_bytes(plistlib.dumps(info))
        probe = (KIT / '.github/probes/sparkle.dart.in').read_text()
        (app / 'lib/frame_probe.dart').write_text(probe + editor)
        return
    (app / 'lib/frame_probe.dart').write_text(r"""import 'dart:convert';
import 'dart:io';
import 'package:flutter/widgets.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  const version = String.fromEnvironment('KIT_PACKAGE_VERSION');
  const token = String.fromEnvironment('KIT_TEMP_ID');
  try {
    if (!Platform.isMacOS || token.isEmpty) throw StateError('Invalid probe');
    final path = '${Directory.systemTemp.path}/editor-$token';
    final profile = Directory(path);
    final kind = await FileSystemEntity.type(path, followLinks: false);
    if (version == '1.0.0') {
      if (kind != FileSystemEntityType.notFound) throw StateError('Profile exists');
      await profile.create();
    } else if (kind != FileSystemEntityType.directory) {
      throw StateError('Missing sandbox profile');
    }
    await _renderEditor(path, version);
    if (version == '3.0.0') await profile.delete(recursive: true);
    stdout.writeln('EDITOR_FRAME $version');
    await stdout.flush();
    exit(0);
  } catch (error) {
    stderr.writeln('Editor failed in $version: $error');
    await stderr.flush();
    exit(1);
  }
}

""" + editor)


def build(root, revision, frames=False, host=None, change_runner=False):
    repo = root / 'repo'
    repo.mkdir()
    commit = subprocess.check_output(
        ['git', 'rev-parse', '--verify', '--end-of-options', revision + '^{commit}'],
        cwd=KIT, text=True).strip()
    print('Kit revision', commit, flush=True)
    archive = root / 'source.tar'
    run('git', 'archive', '-o', archive, commit, cwd=KIT)
    run('tar', '-xf', archive, cwd=repo)
    app = repo / 'example'
    run('fvm', 'flutter', 'pub', 'get', '--offline', cwd=repo)
    run('fvm', 'flutter', 'create', '--platforms=macos', '--no-pub',
        '--project-name=update_kit_example', '.', cwd=app)
    run('fvm', 'flutter', 'pub', 'get', '--offline', cwd=app)
    identifier = IDENTIFIER
    if frames:
        identifier += '.pilot' + secrets.token_hex(12)
        prepare_editor(repo, identifier, host)
    for n in (1, 2, 3):
        if change_runner and n == 3:
            window = app / 'macos/Runner/MainFlutterWindow.swift'
            source = window.read_text()
            marker = 'super.awakeFromNib()'
            require(source.count(marker) == 1, 'Unknown Flutter window template')
            window.write_text(source.replace(marker, marker + '\n    title = "Editor 3"'))
        target = ['--target=lib/frame_probe.dart', f'--dart-define=KIT_TEMP_ID={identifier}',
                  f'--dart-define=KIT_PACKAGE_VERSION={n}.0.0'] if frames else []
        if host:
            target.append(f'--dart-define=KIT_PORT={host.server_port}')
        run('fvm', 'flutter', 'build', 'macos', '--release', '--no-pub',
            f'--build-name={n}.0.0', f'--build-number={n}',
            f'--dart-define=APP_VERSION={n}.0.0+{n}', *target, cwd=app)
        dest = root / str(n)
        dest.mkdir()
        run('ditto', app / 'build/macos/Build/Products/Release' / NAME, dest / NAME)
    return identifier


def entitlements(bundle):
    return plistlib.loads(subprocess.check_output(
        ['codesign', '-d', '--entitlements', '-', '--xml', bundle]))


def digest(path):
    h = hashlib.sha256()
    with path.open('rb') as f:
        for block in iter(lambda: f.read(1024 * 1024), b''):
            h.update(block)
    return h.hexdigest()


def inventory(app):
    run('codesign', '--verify', '--strict', '--deep', app)
    result = {}
    for node in app.rglob('*'):
        data = (node.readlink() if node.is_symlink()
                else digest(node) if node.is_file() else None)
        result[node.relative_to(app)] = (node.lstat().st_mode, data)
    return result


def render_editor(bundle, version, identifier, expected):
    metadata = plistlib.loads((bundle / 'Contents/Info.plist').read_bytes())
    require(identifier.startswith(IDENTIFIER + '.pilot') and
            metadata['CFBundleIdentifier'] == identifier, 'Expected disposable identifier')
    require(entitlements(bundle).get('com.apple.security.app-sandbox') is True,
            'Refusing to launch outside App Sandbox')
    require(inventory(bundle) == expected, 'Changed app before launch')
    binary = bundle / 'Contents/MacOS' / NAME.removesuffix('.app')
    marker = f'EDITOR_FRAME {version}.0.0'
    result = run(binary, cwd=bundle.parent, timeout=45, text=True,
                 stdout=subprocess.PIPE, env={'PATH': os.defpath})
    require(result.stdout.splitlines().count(marker) == 1, 'Missing frame confirmation')
    require(inventory(bundle) == expected, 'App changed during launch')
    print(marker, bundle.parent.name, bundle.name, flush=True)


def rehearse(root, identifier=IDENTIFIER, host=None):
    prefix = host.prefix if host else PREFIX
    repo = root / 'repo'
    sdk = repo / 'example/build/macos/SourcePackages/artifacts/sparkle/Sparkle/bin'
    archives = root / 'archives'
    archives.mkdir()
    home = root / 'sparkle-home'
    home.mkdir()
    env = dict(os.environ, HOME=str(home), CFFIXED_USER_HOME=str(home),
               TMPDIR=str(home) + '/')
    publisher = ['fvm', 'dart', 'run', 'bin/update_kit.dart']
    key = root / 'disposable.key'
    key.touch(mode=0o600, exist_ok=False)
    with key.open('wb') as out:
        generated = run(*publisher, 'keygen', cwd=repo, stdout=out, stderr=subprocess.PIPE)
    public, = [line.removeprefix('Public key: ') for line in generated.stderr.decode().splitlines()
               if line.startswith('Public key: ')]
    verify = [sdk / 'sign_update', '--verify', '--ed-key-file', key]

    def verified(item):
        url = item.attrib['url']
        path = archives / Path(unquote(urlparse(url).path)).name
        require(url == prefix + path.name and path.is_file() and not path.is_symlink(),
                'Unexpected enclosure location')
        require(path.stat().st_size == int(item.attrib['length']), 'Incorrect length')
        run(*verify, path, item.attrib[NS + 'edSignature'], env=env)
        if host:
            host.assets['/' + path.name] = path
        return path

    expected = {}
    aot = set()
    zips = {}
    current = None
    chain = []
    fallback = root / 'fallback'
    for n in (1, 2, 3):
        original = root / str(n) / NAME
        bundle = root / f'signed-{n}' / NAME
        bundle.parent.mkdir()
        run('ditto', original, bundle)
        info = bundle / 'Contents/Info.plist'
        metadata = plistlib.loads(info.read_bytes())
        require(metadata['CFBundleVersion'] == str(n) and
                metadata['CFBundleShortVersionString'] == f'{n}.0.0', 'Unexpected version')
        rights = entitlements(bundle)
        require(rights.get('com.apple.security.app-sandbox') is True, 'Expected sandbox')
        metadata.update(SURequireSignedFeed=True, SUVerifyUpdateBeforeExtraction=True,
                        SURequireFeedBundleIdentifier=True, SUPublicEDKey=public,
                        SUFeedURL=prefix + 'appcast.xml')
        if host:
            metadata.update(SUEnableInstallerLauncherService=True, SUAllowsAutomaticUpdates=True,
                            SUAutomaticallyUpdate=True, SUEnableAutomaticChecks=False,
                            FlutterUpdateKitLocalTesting=True, SUSignedFeedFailureExpirationInterval=0)
        info.write_bytes(plistlib.dumps(metadata))
        run('codesign', '--force', '--sign', '-', '--preserve-metadata=entitlements', bundle)
        require(entitlements(bundle) == rights, 'Changed entitlements')
        expected[n] = inventory(bundle)
        aot.add(digest(bundle / 'Contents/Frameworks/App.framework/App'))
        require(len(aot) == n, 'Expected different Dart AOT builds')
        archive = archives / f'app-{n}.zip'
        run('ditto', '-c', '-k', '--keepParent', bundle, archive)
        zips[archive] = digest(archive)
        run(sdk / 'generate_appcast', '--ed-key-file', key,
            '--download-url-prefix', prefix, archives, env=env)
        feed = archives / 'appcast.xml'
        run(*verify, feed, env=env)
        channel = ET.parse(feed).find('./channel')
        identifiers = {node.text for node in channel.findall(NS + 'bundleIdentifier')}
        items = {int(i.findtext(NS + 'version')): i for i in channel.findall('item')}
        require(set(items) == set(expected), 'Release missing from appcast')
        for number, item in items.items():
            path = verified(item.find('enclosure'))
            require(path == archives / f'app-{number}.zip' and digest(path) == zips[path],
                    'A previously signed ZIP changed')
        require(check_archive(archive) == NAME, 'Wrong archive layout')
        extracted = root / f'extracted-{n}'
        run('ditto', '-x', '-k', archive, extracted)
        target = extracted / NAME
        identity = bundle_identity(target, str(n), True, identifiers)
        require(identity == (identifier, public), 'Identity mismatch')
        require(inventory(target) == expected[n], 'ZIP differs from signed bundle')
        summary = {'version': n, 'feed': feed.stat().st_size, 'full': archive.stat().st_size,
                   'delta': {}}
        if n == 1:
            current = target
        else:
            with key.open('rb') as seed:
                run(*publisher, 'verify-sparkle', sdk, archives, stdin=seed, cwd=repo)
            deltas = {int(d.attrib[NS + 'deltaFrom']): d for d in
                      items[n].findall(NS + 'deltas/enclosure')}
            require(set(deltas) == set(range(1, n)), 'Missing expected delta')
            for number in range(1, n):
                item = deltas[number]
                delta = verified(item)
                source = current if number == n - 1 else root / 'extracted-1' / NAME
                if n == 3 and number == 2:
                    damaged = root / 'damaged.delta'
                    data = bytearray(delta.read_bytes())
                    data[len(data) // 2] ^= 1
                    damaged.write_bytes(data)
                    rejected = subprocess.run([*verify, damaged, item.attrib[NS + 'edSignature']],
                                              env=env, capture_output=True)
                    require(rejected.returncode != 0, 'Accepted damaged delta')
                    require(inventory(source) == expected[2], 'Lost working v2')
                    full = verified(items[3].find('enclosure'))
                    run('ditto', '-x', '-k', full, fallback)
                    require(inventory(fallback / NAME) == expected[3], 'Bad full fallback')
                    summary['damaged_delta_rejected_and_zip_restored'] = True
                result = root / f'rebuilt-{number}-{n}.app'
                run(sdk / 'BinaryDelta', 'apply', source, result, delta, env=env)
                require(inventory(result) == expected[n], 'Different reconstructed bundle')
                require(inventory(source) == expected[number], 'Changed predecessor')
                summary['delta'][number] = delta.stat().st_size
                if number == n - 1:
                    current = result
        if host:
            host.feeds[n] = feed.read_bytes()
        chain.append(current)
        print(json.dumps(summary), flush=True)
    if host:
        installed = root / 'Applications' / NAME
        run('ditto', chain[0], installed)
        host.exercise(installed, identifier, expected, inventory)
    elif identifier != IDENTIFIER:
        # The third release clears the disposable profile before the next run.
        for route in (chain, [chain[0], chain[1], fallback / NAME]):
            for n, bundle in enumerate(route, 1):
                render_editor(bundle, n, identifier, expected[n])


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    modes = parser.add_mutually_exclusive_group()
    modes.add_argument('--native', action='store_true',
                       help='Let Sparkle install and relaunch two sandboxed updates')
    modes.add_argument('--frames', action='store_true',
                        help='Launch sandboxed editor probes after reconstruction')
    parser.add_argument('revision', nargs='?', default='HEAD')
    args = parser.parse_args()
    if platform.system() != 'Darwin':
        parser.error('Requires macOS, Xcode and FVM')
    with tempfile.TemporaryDirectory(prefix='kit-sparkle-', dir='/private/tmp') as work:
        directory = Path(work)
        with (SparkleHost() if args.native else nullcontext()) as server:
            bundle_id = build(directory, args.revision, args.frames or args.native, server)
            rehearse(directory, bundle_id, server)
