from __future__ import annotations

import subprocess
import sys
import unittest
from pathlib import Path
from unittest.mock import patch

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "src" / "scripts"))

import write_env  # noqa: E402


class RunTests(unittest.TestCase):
    def test_runs_the_resolved_executable_so_az_cmd_is_found_on_windows(self):
        done = subprocess.CompletedProcess(args=[], returncode=0, stdout="{}", stderr="")
        with patch("shutil.which", return_value=r"C:\CLI2\wbin\az.CMD") as which, \
                patch("subprocess.run", return_value=done) as run:
            output = write_env._run(["az", "deployment", "sub", "show"])

        which.assert_called_once_with("az")
        self.assertEqual(run.call_args.args[0], [r"C:\CLI2\wbin\az.CMD", "deployment", "sub", "show"])
        self.assertEqual(output, "{}")

    def test_missing_executable_exits_with_a_clear_message(self):
        with patch("shutil.which", return_value=None), patch("subprocess.run") as run:
            with self.assertRaises(SystemExit) as raised:
                write_env._run(["az", "version"])

        self.assertIn("az not found on PATH", str(raised.exception))
        run.assert_not_called()


if __name__ == "__main__":
    unittest.main()
