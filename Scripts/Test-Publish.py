"""Check Git blobs and ZIP contents without echoing suspect source lines."""
import argparse
from pathlib import Path, PurePosixPath
import re
import subprocess
import sys
import zipfile


config = argparse.ArgumentParser()
group = config.add_mutually_exclusive_group(required=True)
group.add_argument("--staged", action="store_true")
group.add_argument("--history", action="store_true")
group.add_argument("--zip", type=Path)
args = config.parse_args()

forbidden = re.compile(
    r"(?i)(?:^|/)(?:runtime|observe|qa|.git|.env[^/]*)(?:/|$)|"
    r"(?:^|/)(?:config(?:.good)?.json|service.enabled|network.local.json|hosts.yml)$|"
    r"\.(?:log|jsonl|evtx|dmp|lnk|pem|pfx)$"
)
rules = {
    "absolute user profile": re.compile(r"(?i)[A-Z]:[\\/]+Users[\\/]+[\w.-]+"),
    "GitHub token": re.compile(r"\b(?:gh[pousr]_[A-Za-z0-9]{20,}|github_pat_[A-Za-z0-9_]{25,})\b"),
    "private key": re.compile(r"-----BEGIN (?:RSA |OPENSSH |EC )?PRIVATE KEY-----"),
    "secret literal": re.compile(r"(?im)\b(?:password|passwd|api[_-]?key|client[_-]?secret|access[_-]?token|cookie)\s*[:=]\s*['\"][A-Za-z0-9_-]{8,}['\"]"),
    "session portal data": re.compile(r"(?i)https?://[^\s'\"\x00]+[?&](?:token|sessionid|username|password|accesstoken)=[A-Za-z0-9%._-]{5,}"),
    "private network address": re.compile(r"(?<![\d.])(?:192\.168|172\.(?:1[6-9]|2\d|3[01])|10\.\d{1,3})\.\d{1,3}\.\d{1,3}(?![\d.])"),
    "local interface identifier": re.compile(r"(?i)\b(?:CampusInterface\"?\s*:\s*\"|\[guid\]\s*['\"])(?!00000000-0000-0000-0000-000000000000)[0-9a-f]{8}-(?:[0-9a-f]{4}-){3}[0-9a-f]{12}"),
}


def read_git(*items):
    return subprocess.check_output(["git", *items])


def examine(name, data, bundle=False):
    if forbidden.search(name) or (not bundle and Path(name).suffix.lower() in {".exe", ".dll", ".zip"}):
        raise ValueError(f"{name}: prohibited file type or local-only path")
    if Path(name).suffix.lower() in {".png", ".jpg", ".webp"}:
        raise ValueError(f"{name}: live screenshots stay outside the remote archive")
    if Path(name).suffix.lower() == ".ico":
        return
    if Path(name).suffix.lower() == ".exe":
        text = "\n".join(data.decode(codec, errors="ignore") for codec in ("utf-8", "utf-16-le"))
    else:
        text = data.decode("utf-8-sig")
    for label, rule in rules.items():
        if name.endswith("Test-Publish.py"):
            continue
        if rule.search(text):
            raise ValueError(f"{name}: {label}")


count = 0
try:
    if args.zip:
        with zipfile.ZipFile(args.zip) as package:
            for item in package.infolist():
                if item.is_dir():
                    continue
                path = PurePosixPath(item.filename)
                if path.is_absolute() or ".." in path.parts or item.file_size > 25 * 1024 * 1024:
                    raise ValueError("Unexpected archive entry")
                examine(path.as_posix(), package.read(item), bundle=True)
                count += 1
    elif args.staged:
        for name in read_git("ls-files", "-z").decode().split("\0"):
            if name:
                examine(name, read_git("show", ":" + name))
                count += 1
    else:
        seen = set()
        for revision in read_git("rev-list", "--all").decode().split():
            for raw in read_git("ls-tree", "-r", "-z", revision).split(b"\0"):
                if not raw:
                    continue
                meta, path = raw.split(b"\t", 1)
                _, kind, oid = meta.decode().split()
                name = path.decode()
                if (oid, name) in seen or kind != "blob":
                    continue
                examine(name, read_git("cat-file", "blob", oid))
                seen.add((oid, name))
                count += 1
except (OSError, ValueError, subprocess.CalledProcessError, zipfile.BadZipFile) as failure:
    print(f"Archive validation stopped: {failure}", file=sys.stderr)
    sys.exit(1)

print(f"Archive privacy checks passed for {count} files/blobs.")
