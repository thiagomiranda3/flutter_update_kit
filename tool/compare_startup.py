"""Compare two Flutter adapters on macOS with the same editor and a stalled appcast."""
import http.server
import json
import os
from pathlib import Path
import plistlib
import secrets
import statistics
import subprocess
import tempfile
import threading
import time

KIT = Path(__file__).resolve().parents[1]
NAME = 'update_kit_example'
ADAPTERS = {
    'kit': ('  flutter_update_kit:\n    path: ' + json.dumps(str(KIT)),
            "import 'package:flutter_update_kit/macos.dart';",
            'await MacUpdates.check(background: true);'),
    'auto_updater': ('  auto_updater: 2.0.0\n  auto_updater_sparkle: 1.0.0',
                     "import 'package:auto_updater/auto_updater.dart';",
                     "await autoUpdater.setFeedURL('$url');\n  await autoUpdater.checkForUpdates(inBackground: true);")
}


class Stall(http.server.BaseHTTPRequestHandler):
    def do_GET(self):
        if self.path.split('?')[0] != '/appcast.xml':
            self.send_error(404)
            return
        self.server.arrived.set()
        self.server.release.wait(20)


def build(root, name, url, public):
    work = root / name
    work.mkdir()
    (work / '.fvmrc').write_bytes((KIT / '.fvmrc').read_bytes())
    def flutter(*args):
        subprocess.run(['fvm', 'flutter', *args], cwd=work, check=True)

    flutter('create', '--no-pub', '--platforms=macos', '--project-name=' + NAME, '.')
    deps, imports, check = ADAPTERS[name]
    (work / 'pubspec.yaml').write_text(f"""name: {NAME}
version: 1.0.0+1
environment:
  sdk: ^3.14.0
dependencies:
  flutter:
    sdk: flutter
{deps}
""")
    editor = (KIT / '.github/probes/frame.dart').read_text()
    editor = editor[editor.index('Future<void> _renderEditor('):]
    (work / 'lib/main.dart').write_text("""import 'dart:io';
import 'dart:convert';
import 'package:flutter/widgets.dart';
""" + imports + """
Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  final profile = await Directory.systemTemp.createTemp('probe-');
  """ + check.replace('$url', url) + """
  await _renderEditor(profile.path, '1.0.0');
  stdout.writeln('EDITOR_FRAME');
  await stdout.flush();
  await stdin.first;
  await profile.delete(recursive: true);
  exit(0);
}
""" + editor)
    runner = work / 'macos/Runner'
    config = runner / 'Configs/AppInfo.xcconfig'
    config.write_text(config.read_text().replace('com.example.updateKitExample',
        'com.example.updateKitExample.pilot' + secrets.token_hex(8)))
    info = runner / 'Info.plist'
    settings = plistlib.loads(info.read_bytes())
    settings.update(SUEnableInstallerLauncherService=True, SUFeedURL=url, SUPublicEDKey=public,
                    SURequireSignedFeed=True, SUVerifyUpdateBeforeExtraction=True,
                    SURequireFeedBundleIdentifier=True, SUSignedFeedFailureExpirationInterval=0,
                    FlutterUpdateKitLocalTesting=True, SUEnableAutomaticChecks=False)
    info.write_bytes(plistlib.dumps(settings))
    rights = runner / 'Release.entitlements'
    data = plistlib.loads(rights.read_bytes())
    data['com.apple.security.network.client'] = True
    data['com.apple.security.temporary-exception.mach-lookup.global-name'] = [
        '$(PRODUCT_BUNDLE_IDENTIFIER)-spks', '$(PRODUCT_BUNDLE_IDENTIFIER)-spki']
    rights.write_bytes(plistlib.dumps(data))
    flutter('pub', 'get')
    start = time.monotonic()
    flutter('build', 'macos', '--release', '--no-pub')
    print(json.dumps(dict(adapter=name, buildSeconds=round(time.monotonic()-start, 2))), flush=True)
    return work / 'build/macos/Build/Products/Release' / (NAME + '.app/Contents/MacOS/' + NAME)


def measure(executable, server):
    server.arrived = threading.Event()
    server.release = threading.Event()
    start = time.monotonic()
    with subprocess.Popen([executable], stdin=subprocess.PIPE, stdout=subprocess.PIPE,
                          env={'PATH': os.defpath}, text=True) as app:
        timer = threading.Timer(18, app.kill)
        timer.start()
        try:
            for line in app.stdout:
                if line.strip() == 'EDITOR_FRAME':
                    elapsed = round((time.monotonic()-start)*1000, 1)
                    break
            else:
                raise RuntimeError('Missing editor frame')
            if not server.arrived.wait(5):
                raise RuntimeError('No appcast request')
            app.communicate('done\n', timeout=8)
            if app.returncode:
                raise RuntimeError('Editor failed')
            return elapsed
        finally:
            timer.cancel()
            server.release.set()
            if app.poll() is None:
                app.kill()


if __name__ == '__main__':
    with tempfile.TemporaryDirectory(dir='/private/tmp') as tmp, \
            http.server.ThreadingHTTPServer(('127.0.0.1', 0), Stall) as server:
        url = f'http://127.0.0.1:{server.server_port}/appcast.xml'
        result = subprocess.run(['fvm', 'dart', 'run', 'bin/update_kit.dart', 'keygen'],
                                cwd=KIT, stdout=subprocess.DEVNULL, stderr=subprocess.PIPE,
                                text=True, check=True)
        public, = [line.split(': ')[1] for line in result.stderr.splitlines()
                   if line.startswith('Public key: ')]
        apps = {name: build(Path(tmp), name, url, public) for name in ADAPTERS}
        threading.Thread(target=server.serve_forever, daemon=True).start()
        times = {name: [] for name in apps}
        for i in range(6):
            for name in (reversed(apps) if i % 2 else apps):
                times[name].append(measure(apps[name], server))
        server.shutdown()
        for name, runs in times.items():
            print(json.dumps(dict(adapter=name, frameMs=runs, medianMs=statistics.median(runs))))
