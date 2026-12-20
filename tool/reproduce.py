"""Time a clean Linux walkthrough. The release mode also checks a trusted tag and commit."""
import argparse
import json
import os
from pathlib import Path
import platform
import re
import subprocess
import tempfile
import time

ROOT = Path(__file__).resolve().parents[1]


def summarize(lines):
    setup, builds, updates = [], [], []
    for line in lines:
        try:
            row = json.loads(line)
        except ValueError:
            continue
        if not isinstance(row, dict):
            continue
        if 'publisherSetupSeconds' in row:
            setup.append(row['publisherSetupSeconds'])
        if 'flutterBuildSeconds' in row:
            builds.append((row['revision'], row['flutterBuildSeconds']))
        if 'handoffToFrameMs' in row:
            updates.append(row)
    if len(setup) != 1 or [i for i, _ in builds] != [1, 2, 3] or len(updates) != 4:
        raise ValueError('Incomplete build or upgrade timings')
    times = setup + [t for _, t in builds]
    if any(type(t) is not int or t < 0 for t in times):
        raise ValueError('Invalid timings')
    for row, (offline, n) in zip(updates, [(False, 2), (False, 3), (True, 2), (True, 3)]):
        if (row['offline'] is not offline or row['frames'] != n or
                row['from'] != f'{n-1}.0.0' or row['to'] != f'{n}.0.0' or
                (row['requests'] == 0 and row['httpBodyBytes'] == 0) != offline or
                (not offline and min(row['requests'], row['httpBodyBytes']) <= 0)):
            raise ValueError('Missing upgrade or unexpected network activity')
    return dict(scriptedSetupSeconds=setup[0], buildSeconds=times[1:], upgrades=updates)


def resolve(repo, tag, approved):
    if tag is not None:
        if not approved or not re.fullmatch('[0-9a-f]{40}', approved):
            raise ValueError('Supply the independently approved full commit ID')
        subprocess.run(['git', 'check-ref-format', 'refs/tags/' + tag], check=True)
    ref = 'HEAD' if tag is None else 'refs/tags/' + tag
    commit = subprocess.check_output(['git', 'rev-parse', '--verify', ref + '^{commit}'],
                                     cwd=repo, text=True).strip()
    if approved is not None and approved != commit:
        raise ValueError('Revision differs from the approved commit')
    return commit


def run(args):
    commit = resolve(ROOT, args.tag, args.commit)
    env = {k: os.environ[k] for k in ('PATH', 'HOME', 'PUB_CACHE', 'FVM_CACHE_PATH') if k in os.environ}
    env.update(LANG='C.UTF-8', CI='true', LIBGL_ALWAYS_SOFTWARE='1')
    started = time.monotonic()
    with tempfile.TemporaryDirectory(prefix='publisher-') as work:
        repo = Path(work) / 'kit'
        subprocess.run(['git', 'clone', '--quiet', '--no-local', '--no-checkout', ROOT, repo],
                       env=env, check=True)
        subprocess.run(['git', 'checkout', '--detach', commit], cwd=repo, env=env, check=True)
        if args.tag:
            if resolve(repo, args.tag, commit) != commit:
                raise ValueError('Cloned tag changed')
            subprocess.run(['fvm', 'flutter', 'pub', 'get', '--offline'], cwd=repo, env=env, check=True)
            subprocess.run(['python3', '-B', 'tool/verify_publisher.py'], cwd=repo, env=env, check=True)
        cmd = ['dbus-run-session', '--', 'xvfb-run', '-a', 'bash', '.github/probes/appimage.sh']
        lines = []
        with subprocess.Popen(cmd, stdout=subprocess.PIPE, env=env, cwd=repo, text=True) as child:
            for line in child.stdout:
                print(line, end='', flush=True)
                if line.startswith('{'):
                    lines.append(line)
            if child.wait():
                raise subprocess.CalledProcessError(child.returncode, cmd)
    return dict(commit=commit, tag=args.tag, elapsedSeconds=round(time.monotonic() - started, 2),
                handsOnSeconds=args.hands_on_seconds, **summarize(lines))


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--tag')
    parser.add_argument('--commit')
    parser.add_argument('--hands-on-seconds', type=int, help='Measured by the contributor after prerequisites')
    args = parser.parse_args()
    if platform.system() != 'Linux' or platform.machine() != 'x86_64':
        parser.error('Requires Linux x86_64')
    if args.hands_on_seconds is not None and (args.hands_on_seconds <= 0 or os.environ.get('CI')):
        parser.error('Only report measured contributor time outside CI')
    print(json.dumps(run(args), sort_keys=True))
