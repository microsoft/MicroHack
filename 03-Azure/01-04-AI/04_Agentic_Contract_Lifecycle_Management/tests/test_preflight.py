from __future__ import annotations

import sys
import unittest
from pathlib import Path
from types import SimpleNamespace
from unittest.mock import patch

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "src" / "scripts"))

import preflight  # noqa: E402


class VersionTests(unittest.TestCase):
    def test_parse_version_reads_the_first_dotted_number(self):
        self.assertEqual(preflight.parse_version("azure-cli                         2.87.0 *"), (2, 87, 0))
        self.assertEqual(preflight.parse_version("azd version 1.23.2 (commit abc123)"), (1, 23, 2))
        self.assertIsNone(preflight.parse_version("no version here"))

    def test_at_least_compares_numbers_not_strings(self):
        self.assertTrue(preflight.at_least((2, 100, 0), (2, 87, 0)))  # "2.100" < "2.87" as text
        self.assertTrue(preflight.at_least((2, 87), (2, 87, 0)))
        self.assertFalse(preflight.at_least((2, 86, 0), (2, 87, 0)))


class AzureCliCheckTests(unittest.TestCase):
    def _check(self, which, outputs):
        with patch.object(preflight.shutil, "which", return_value=which), \
                patch.object(preflight, "run", side_effect=outputs):
            return preflight.check_azure_cli()

    def test_missing_cli_fails(self):
        status, _ = self._check(None, [])
        self.assertEqual(status, preflight.FAIL)

    def test_the_buggy_2_86_0_fails(self):
        status, message = self._check("az", [(0, '{"azure-cli": "2.86.0"}')])
        self.assertEqual(status, preflight.FAIL)
        self.assertIn("2.86.0", message)

    def test_2_87_0_and_newer_pass(self):
        self.assertEqual(self._check("az", [(0, '{"azure-cli": "2.87.0"}')])[0], preflight.OK)
        self.assertEqual(self._check("az", [(0, '{"azure-cli": "2.100.1"}')])[0], preflight.OK)

    def test_falls_back_to_az_version_text_when_json_is_unreadable(self):
        status, _ = self._check("az", [(0, "not json"), (0, "azure-cli   2.88.0 *")])
        self.assertEqual(status, preflight.OK)


class PythonCheckAndExitCodeTests(unittest.TestCase):
    def test_python_older_than_3_11_fails(self):
        with patch.object(preflight, "sys", SimpleNamespace(version_info=(3, 10, 4))):
            self.assertEqual(preflight.check_python()[0], preflight.FAIL)
        with patch.object(preflight, "sys", SimpleNamespace(version_info=(3, 12, 1))):
            self.assertEqual(preflight.check_python()[0], preflight.OK)

    def test_exit_code_is_1_only_when_something_fails(self):
        passing = (preflight.OK, "ok")
        warning = (preflight.WARN, "optional")
        failing = (preflight.FAIL, "broken")
        checks = ("check_python", "check_azure_cli", "check_azure_login", "check_azd", "check_git", "check_vscode")

        def run_main(results):
            patches = [patch.object(preflight, name, return_value=result) for name, result in zip(checks, results)]
            for p in patches:
                p.start()
            try:
                with patch("builtins.print"):
                    return preflight.main()
            finally:
                for p in patches:
                    p.stop()

        self.assertEqual(run_main([passing, passing, warning, warning, warning, warning]), 0)
        self.assertEqual(run_main([passing, failing, passing, passing, passing, passing]), 1)


if __name__ == "__main__":
    unittest.main()
