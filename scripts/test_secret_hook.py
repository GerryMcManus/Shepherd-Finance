"""Exercise the hook against an isolated index without making commits."""
from pathlib import Path
import shutil
import subprocess
import tempfile
import unittest


class HookTests(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.root = Path(temp.name)
        source = Path(__file__).resolve().parents[1]
        for name in [".githooks/pre-commit", "scripts/scan_secrets.py"]:
            (self.root / name).parent.mkdir()
            shutil.copy2(source / name, self.root / name)
        self.git("init", "-q")
        self.git("config", "core.hooksPath", ".githooks")

    def git(self, *args, check=True):
        return subprocess.run(["git", *args], cwd=self.root, capture_output=True, check=check)

    def test_index_only_and_redaction(self):
        path = self.root / "demo file.txt"
        marker = "fictional" * 4
        path.write_text("api_key" + " = " + marker)
        self.git("add", path.name)
        path.write_text("safe")
        blocked = self.git("hook", "run", "pre-commit", check=False)
        self.assertNotEqual(blocked.returncode, 0)
        self.assertIn(b"credential assignment", blocked.stderr)
        self.assertNotIn(marker.encode(), blocked.stderr)
        self.git("add", path.name)
        path.write_text("api_key" + " = " + marker)
        self.git("hook", "run", "pre-commit")

    def test_private_files_and_tokens(self):
        for name in ["Local.xcconfig", "demo.csv", "credentials.json", ".env", "sample.sqlite"]:
            (self.root / name).write_text("sample")
            self.git("add", "-f", name)
        (self.root / "sample.txt").write_text("ghp_" + "x" * 36)
        self.git("add", "sample.txt")
        blocked = self.git("hook", "run", "pre-commit", check=False)
        self.assertNotEqual(blocked.returncode, 0)
        self.assertEqual(blocked.stderr.count(b"private file type"), 5)
        self.assertIn(b"provider token", blocked.stderr)


if __name__ == "__main__":
    unittest.main()
