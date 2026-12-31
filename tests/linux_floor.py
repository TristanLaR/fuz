"""Offline archive fixtures. No container or release executable required."""
import runpy
import tarfile
import tempfile
import unittest
from pathlib import Path
from unittest.mock import patch

check = runpy.run_path(str(Path(__file__).resolve().parents[1] / "script/linux_floor.py"))["check"]


class LinuxFloor(unittest.TestCase):
    @patch("platform.machine", return_value="x86_64")
    @patch("os.confstr", return_value="glibc 2.36")
    @patch("shutil.which", return_value=None)
    def test_archive(self, ruby, libc, machine):
        with tempfile.TemporaryDirectory() as tmp:
            exe = Path(tmp, "fuz")
            archive = Path(tmp, "archive.tar.gz")
            for status, code in [(1, "Lint/DuplicateHashKey"), (0, "wrong"), (1, "wrong")]:
                exe.write_text(f"""#!/bin/sh
if [ "$1" = --version ]; then echo 'fuz 1'; exit 0; fi
if grep -q 'a: 2' test.rb; then
  echo '{{"complete":true,"diagnostics":[{{"code":"{code}"}}]}}'
  exit {status}
fi
echo '{{"complete":true,"diagnostics":[]}}'
""")
                exe.chmod(0o755)
                with tarfile.open(archive, "w:gz") as package:
                    package.add(exe, "fuz-1-x86_64-linux-gnu/fuz")
                if code == "wrong":
                    with self.assertRaises(SystemExit):
                        check(archive, "1")
                else:
                    check(archive, "1")
            libc.return_value = "glibc 2.41"
            with self.assertRaises(SystemExit):
                check(archive, "1")


if __name__ == "__main__":
    unittest.main()
