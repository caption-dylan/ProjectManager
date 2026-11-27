#!/usr/bin/env python3
"""Static regression for browser adapter branches; does not execute AppleScript."""
from pathlib import Path
import re
import unittest

SOURCE = (Path(__file__).resolve().parents[1] / 'Sources/ProjectManagerApp/BrowserLogin.swift').read_text()

class BrowserAdapterTests(unittest.TestCase):
    def test_no_empty_script_files_for_diagnostic_or_open(self):
        self.assertNotIn('plan?.fillScript ?? ""', SOURCE)
        self.assertNotIn('plan?.probeScript ?? ""', SOURCE)
        self.assertRegex(SOURCE, r'if mode == "login", let plan \{[\s\S]*?fillPath = try write\("fill.js", plan.fillScript\).path[\s\S]*?probePath = try write\("probe.js", plan.probeScript\).path')

    def test_both_adapters_read_only_in_login_mode(self):
        for browser in ('chrome', 'safari'):
            script = re.search(r'private static let '+browser+r' = #"""([\s\S]*?)"""#', SOURCE).group(1)
            branch = re.search(r'if modeValue is "login" then\n([\s\S]*?)\n        end if', script).group(1)
            self.assertEqual(branch.count('read (POSIX file'), 2)
            self.assertEqual(script.count('read (POSIX file'), 2)
            self.assertIn('PM_STAGE_SCRIPT_READ', branch)
            for stage in ('TEST_JS', 'FILL_JS', 'PROBE_JS'):
                self.assertIn('PM_STAGE_'+stage, script)
            self.assertIn('"1+1"', script)
            self.assertIn('return "TEST_OK"', script)

if __name__ == '__main__':
    unittest.main(verbosity=2)
