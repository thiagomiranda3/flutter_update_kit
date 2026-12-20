"""Release rehearsal must distinguish missing evidence from measured zero."""
import json
from pathlib import Path
import subprocess
import tempfile
import unittest

from tool.reproduce import resolve, summarize


class ReproduceTest(unittest.TestCase):
    def test_complete_routes(self):
        rows = [dict(publisherSetupSeconds=7)]
        rows.extend(dict(revision=n, flutterBuildSeconds=11) for n in (1, 2, 3))
        for offline in (False, True):
            for n in (2, 3):
                rows.append(dict(offline=offline, frames=n, handoffToFrameMs=42,
                                 requests=0 if offline else 3, httpBodyBytes=0 if offline else 20,
                                 **{'from': f'{n-1}.0.0', 'to': f'{n}.0.0'}))
        self.assertEqual(summarize(map(json.dumps, rows))['buildSeconds'], [11]*3)
        for broken in (rows[:-1], rows + [rows[-1]], rows[:-1] + [dict(rows[-1], requests=1)]):
            with self.assertRaises(ValueError):
                summarize(map(json.dumps, broken))

    def test_check_tag_before_running_code(self):
        with tempfile.TemporaryDirectory() as work:
            repo = Path(work)
            def git(*args):
                return subprocess.check_output(['git', *args], cwd=repo, text=True).strip()
            git('init', '--quiet')
            git('-c', 'user.name=Fixture', '-c', 'user.email=test@example.invalid',
                'commit', '--no-gpg-sign', '-qm', 'fixture', '--allow-empty')
            git('-c', 'tag.gpgSign=false', 'tag', 'v1')
            sha = git('rev-parse', 'HEAD')
            self.assertEqual(resolve(repo, 'v1', sha), sha)
            for wrong in (None, sha[:7], '0'*40):
                with self.assertRaises(ValueError):
                    resolve(repo, 'v1', wrong)
