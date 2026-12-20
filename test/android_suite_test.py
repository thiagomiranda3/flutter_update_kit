"""A throttled dependency can retry. A running Android suite cannot."""
import unittest
from unittest.mock import patch

from tool.android_suite import run


class AndroidStartup(unittest.TestCase):
    @patch("tool.android_suite.time.sleep")
    @patch("tool.android_suite.attempt")
    def test_bounded_backoff(self, attempt, sleep):
        attempt.return_value = (1, False, True, False)
        self.assertEqual(run(["fixture"]), 1)
        self.assertEqual(attempt.call_count, 3)
        self.assertEqual([item.args[0] for item in sleep.call_args_list], [60, 180])

    @patch("tool.android_suite.attempt")
    def test_no_retries_after_suite_start_or_compilation_error(self, attempt):
        for code, started, limited, dds in [(1, True, True, True), (2, False, False, False)]:
            attempt.reset_mock()
            attempt.return_value = (code, started, limited, dds)
            self.assertEqual(run(["fixture"]), code)
            self.assertEqual(attempt.call_count, 1)

    @patch("tool.android_suite.attempt")
    def test_only_one_dds_retry(self, attempt):
        attempt.return_value = (1, False, False, True)
        self.assertEqual(run(["fixture"]), 1)
        self.assertEqual(attempt.call_count, 2)
