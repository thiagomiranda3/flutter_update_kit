"""Exercise macOS Installer on a clean, disposable Actions VM only."""
import os
from pathlib import Path
import plistlib
import sys
import tempfile

sys.path.insert(0, str(Path(__file__).resolve().parents[2] / 'tool'))
from rehearse_sparkle import build, inventory, NAME, render_editor, require, run


def check(root):
    installed = Path('/Applications') / NAME
    require(not os.path.lexists(installed), 'Existing application')
    identity = build(root, 'HEAD', frames=True)
    export = ['fvm', 'dart', 'run', 'bin/update_kit.dart', 'export']
    for n in (1, 2, 3):
        bundle = root / str(n) / NAME
        expected = inventory(bundle)
        package = root / f'pkg-{n}'
        run(*export, 'pkg', bundle, package)
        run(*export, 'dmg', bundle, root / f'dmg-{n}')
        mount = root / f'mount-{n}'
        run('hdiutil', 'attach', '-readonly', '-nobrowse', '-mountpoint',
            mount, root / f'dmg-{n}' / 'app.dmg')
        try:
            require(inventory(mount / NAME) == expected, 'Mounted application changed')
        finally:
            run('hdiutil', 'detach', mount)
        if n > 1:
            info = plistlib.loads((installed / 'Contents/Info.plist').read_bytes())
            require(info['CFBundleIdentifier'] == identity, 'Unrelated installation')
        run('sudo', '-n', '/usr/sbin/installer', '-pkg', package / 'app.pkg', '-target', '/')
        render_editor(installed, n, identity, expected)
        print(f'Installer and mounted image verified at {n}.0.0', flush=True)


if __name__ == '__main__':
    require(sys.platform == 'darwin' and os.environ.get('RUNNER_ENVIRONMENT') == 'github-hosted'
            and os.environ.get('GITHUB_ACTIONS') == 'true' and os.environ.get('GITHUB_EVENT_NAME') == 'push',
            'Only use a disposable macOS Actions VM')
    with tempfile.TemporaryDirectory(dir='/private/tmp') as tmp:
        check(Path(tmp))
