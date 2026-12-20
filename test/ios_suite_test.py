"""Check the connection watchdog with local child processes, without Xcode."""
import os
import sys
import unittest
from unittest.mock import patch

from tool.ios_suite import attempt, run


@unittest.skipUnless(os.name == "posix", "Simulator CI uses POSIX process groups")
class SimulatorStartup(unittest.TestCase):
    def command(self, lines):
        return attempt([sys.executable, "-u", "-c", "import time\n" + lines], connect_seconds=0.2)

    def test_stalled_connection(self):
        self.assertIsNone(self.command("print('Xcode build done.')\ntime.sleep(15)"))

    def test_preserve_test_failure_and_long_test(self):
        lines = "print('Xcode build done.')\nprint('store channel belongs')\ntime.sleep(0.3)\n"
        self.assertEqual(self.command(lines + "print('Error waiting for a debug connection:')\nexit(3)"), 3)
        self.assertEqual(self.command(lines + "exit(0)"), 0)
        self.assertEqual(self.command("print('build failed')\nexit(4)"), 4)

    def test_connection_error_before_first_test(self):
        self.assertIsNone(self.command("print('Error waiting for a debug connection:')\nexit(1)"))

    @patch("tool.ios_suite.subprocess.run")
    @patch("tool.ios_suite.attempt")
    def test_single_reboot(self, suite, simctl):
        suite.side_effect = [None, None]
        self.assertEqual(run("fixture"), 1)
        self.assertEqual(suite.call_count, 2)
        self.assertEqual(simctl.call_count, 3)
        suite.side_effect = [2]
        self.assertEqual(run("fixture"), 2)
        self.assertEqual(simctl.call_count, 3)
