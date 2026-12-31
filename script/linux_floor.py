"""Run inside a pinned Python slim Bookworm container without Ruby."""
import json
import os
import platform
import shutil
import subprocess
import sys
import tarfile
import tempfile
from pathlib import Path


def check(archive, version):
    libc = os.confstr("CS_GNU_LIBC_VERSION")
    print(platform.machine(), libc, flush=True)
    if platform.machine() != "x86_64" or libc != "glibc 2.36" or shutil.which("ruby"):
        sys.exit("Expected x86_64 glibc 2.36 without Ruby")

    with tempfile.TemporaryDirectory() as tmp:
        exe = Path(tmp, "fuz")
        with tarfile.open(archive, "r:gz") as package:
            member = package.getmember(f"fuz-{version}-x86_64-linux-gnu/fuz")
            if not member.isfile() or not member.mode & 0o100:
                sys.exit("Expected an executable file")
            exe.write_bytes(package.extractfile(member).read())
            exe.chmod(0o700)

        def run(status, *args):
            result = subprocess.run([exe, *args], cwd=tmp, capture_output=True, text=True)
            if result.returncode != status or result.stderr:
                sys.exit(f"Expected exit {status}, got {result}")
            return result.stdout

        if run(0, "--version").strip() != f"fuz {version}":
            sys.exit("Unexpected Fuz version")
        cop = "Lint/DuplicateHashKey"
        for status, source in enumerate(["{ a: 1 }", "{ a: 1, a: 2 }"]):
            Path(tmp, "test.rb").write_text(source + "\n")
            report = json.loads(run(status, "check", "--no-cache", "--only", cop,
                                    "--format", "json", "test.rb"))
            if report["complete"] is not True or [d["code"] for d in report["diagnostics"]] != [cop] * status:
                sys.exit(f"Unexpected report: {report}")


if __name__ == "__main__":
    check(*sys.argv[1:])
