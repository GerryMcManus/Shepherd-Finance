"""Offline checks for staged blobs, or non-ignored working files with --worktree."""
import argparse
import os
from pathlib import Path
import re
import subprocess
import sys

PRIVATE = re.compile(
    r"(?i)(?:^|/)(?:\.env(?:\..*)?|(?:client_secret.*|credentials|secrets|.*key-backup.*)\.json|"
    r"local\.xcconfig|secrets\.plist|id_(?:rsa|ed25519|ecdsa)|.*\.(?:local|private)\..*|"
    r"(?:Inbox|LocalData|Private|Statements|Exports|xcuserdata)/.*|"
    r".*\.(?:pem|key|p12|pfx|mobileprovision|provisionprofile|keychain.*|"
    r"csv|tsv|ofx|qfx|qif|pdf|xlsx?|numbers|eml|log|bak|zip|(?:db|sqlite3?)(?:-.*)?))$"
)
RULES = {
    "private key": rb"-----BEGIN (?:[A-Z0-9 ]+ )?PRIVATE KEY-----",
    "provider token": rb"(?:gh[pousr]_|github_pat_|xox[baprs]-|sk-(?:proj-)?|AIza|GOCSPX-|ya29\.|1//)[A-Za-z0-9_.-]{16,}",
    "cloud key": rb"\b(?:AKIA|ASIA)[A-Z0-9]{16}\b",
    "credential assignment": rb"""(?i)\b(?:api[_-]?key|client[_-]?secret|(?:access|refresh|auth)[_-]?token|secret|password|passwd|token|aws_secret_access_key)["']?[ \t]*(?:[:=][ \t]*["'][^"'\r\n]{8,}|=[ \t]*[A-Za-z0-9_+/.=~-]{12,}|:[ \t]*[A-Za-z0-9_+/=~-]{12,})""",
    "authorization": rb"(?i)\b(?:bearer|basic)\s+[A-Za-z0-9_+/.=~-]{16,}",
    "credential in URL": rb"(?i)://[^/\s:@]+:[^/\s@]+@",
}


def git(*args):
    return subprocess.check_output(["git", *args])


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--worktree", action="store_true")
    working = parser.parse_args().worktree
    os.chdir(os.fsdecode(git("rev-parse", "--show-toplevel").rstrip(b"\n")))
    paths = (git("ls-files", "-co", "--exclude-standard", "-z") if working else
             git("diff", "--cached", "--no-renames", "--name-only", "--diff-filter=ACMT", "-z"))
    failed = False
    for name in filter(None, paths.split(b"\0")):
        path = os.fsdecode(name)
        if PRIVATE.search(path):
            print(f"{path!r}: private file type", file=sys.stderr)
            failed = True
            continue
        if working:
            file = Path(path)
            if file.is_symlink() or not file.exists():
                continue
            data = file.read_bytes()
        else:
            data = git("show", ":" + path)
        for label, pattern in RULES.items():
            match = re.search(pattern, data)
            if match:
                line = data.count(b"\n", 0, match.start()) + 1
                print(f"{path!r}:{line}: possible {label}", file=sys.stderr)
                failed = True
    if failed:
        print("Remove sensitive files or values and review the staged changes.", file=sys.stderr)
    return int(failed)


if __name__ == "__main__":
    sys.exit(main())
