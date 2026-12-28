import hashlib
import io
import tarfile
import unittest

from tool.verify_release import (
    REQUIRED_WORKFLOWS,
    compare,
    inventory,
    workflow_evidence,
)


def archive(entries):
    data = io.BytesIO()
    with tarfile.open(fileobj=data, mode="w:gz") as stream:
        for name, content in entries:
            entry = tarfile.TarInfo(name)
            entry.size = len(content)
            stream.addfile(entry, io.BytesIO(content))
    return data.getvalue()


class ReleaseTest(unittest.TestCase):
    def test_published_inventory_requires_identical_code_and_no_extras(self):
        meta = ("pubspec.yaml", b"name: flutter_update_kit\nversion: 1.0.0\n")
        file = ("lib/main.dart", b"example")
        excluded = (".github/workflows/build.yml", b"workflow")
        source = archive([meta, file, excluded])
        package = archive([meta, file])
        digest = hashlib.sha256(package).hexdigest()
        self.assertEqual(compare(source, package, "1.0.0", digest), 2)
        for items in [[meta], [meta, file, excluded], [meta, (file[0], b"changed")]]:
            changed = archive(items)
            with self.assertRaises(ValueError):
                compare(source, changed, "1.0.0", hashlib.sha256(changed).hexdigest())
        with self.assertRaises(ValueError):
            compare(source, package, "1.0.0", "0" * 64)
        with self.assertRaises(ValueError):
            compare(source, package, "1.0.1", digest)

    def test_fail_closed_on_ambiguous_paths(self):
        for names in [["../unexpected"], ["/absolute"], ["file", "./file"]]:
            with self.assertRaises(ValueError):
                inventory(archive([(name, b"") for name in names]))

    def test_ci_requires_the_same_revision_and_latest_success_for_every_suite(self):
        commit = "a" * 40
        runs = [
            {
                "head_sha": commit,
                "head_branch": "main",
                "event": "push",
                "id": i,
                "status": "completed",
                "conclusion": "success",
                "path": ".github/workflows/" + name,
            }
            for i, name in enumerate(sorted(REQUIRED_WORKFLOWS))
        ]
        self.assertEqual(set(workflow_evidence(commit, runs)), REQUIRED_WORKFLOWS)
        for override in [
            {"head_sha": "b" * 40},
            {"head_branch": "other"},
            {"event": "pull_request"},
            {"status": "in_progress"},
            {"conclusion": "failure"},
        ]:
            with self.assertRaises(ValueError):
                workflow_evidence(commit, [*runs[:-1], {**runs[-1], **override}])
        with self.assertRaises(ValueError):
            workflow_evidence(commit, [*runs, {**runs[0], "id": 100, "conclusion": "cancelled"}])
