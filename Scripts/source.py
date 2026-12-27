#!/usr/bin/env python3
"""Create an offline source package from an explicit, reviewed checksum list."""
import argparse
import hashlib
import io
import os
from pathlib import Path, PurePosixPath
import re
import stat
import struct
import subprocess
import tempfile
import zipfile
import zlib

ROOT = Path(__file__).resolve().parent.parent
LIST = "Scripts/source-files.sha256"
PREFIX = "Mendgrove/"
NAME = "Mendgrove-source.zip"
SCREENS = {
    "Overview", "Summary", "Comparison", "Watch", "Measurements", "Family", "Reports",
    "Dark", "Reading", "Visit", "Imaging", "Assistant", "Answer", "Day", "LabAnswer",
}
FIXED = {
    ".gitignore", ".github/ISSUE_TEMPLATE.md", "Package.swift", "README.md", "LICENSE", "CHANGELOG.md", "CONTRIBUTING.md",
    "Design/Info.plist", "Design/Mendgrove.icon/icon.json",
    "Design/JPEG/README.ijg", "Design/JPEG/LICENSE.md", "Design/JPEG/Attribution.txt",
    "Sources/CSQLite/module.modulemap",
}

def ensure(condition, message):
    if not condition:
        raise SystemExit(message)

def valid_name(name):
    p = PurePosixPath(name)
    if name in FIXED:
        return True
    if not re.fullmatch(r"[a-zA-Z0-9][a-zA-Z0-9_.\-/]*", name):
        return False
    if any(part.startswith(".") for part in p.parts) or str(p) != name:
        return False
    if p.parts[0] in {"Sources", "Tests"}:
        return p.suffix in {".h", ".c", ".swift"}
    if p.parent == PurePosixPath("Scripts"):
        return p.suffix in {".sh", ".py", ".swift"}
    if p.parent == PurePosixPath("Docs"):
        return p.suffix == ".md"
    if p.parent == PurePosixPath("Docs/Screenshots"):
        return p.stem in SCREENS and p.suffix == ".png"
    if p.parent in {PurePosixPath("Design/Brand"), PurePosixPath("Design/Mendgrove.icon/Assets")}:
        return p.suffix == ".svg"
    return False

def check_png(data, name):
    """Allow the screenshot format used by review.sh, without text or camera data."""
    ensure(data.startswith(b"\x89PNG\r\n\x1a\n"), "Expected a PNG for " + name)
    offset = 8
    allowed = {b"IHDR", b"IDAT", b"IEND", b"pHYs", b"cICP", b"sRGB", b"iCCP", b"gAMA", b"cHRM"}
    seen = set()
    while offset < len(data):
        ensure(offset + 12 <= len(data), "Incomplete PNG in " + name)
        length, kind = struct.unpack_from(">I4s", data, offset)
        end = offset + 8 + length
        ensure(kind in allowed and end + 4 <= len(data), "Unreviewed PNG metadata or size in " + name)
        ensure(kind == b"IDAT" or kind not in seen, "Repeated PNG metadata in " + name)
        ensure((offset == 8) == (kind == b"IHDR"), "Invalid PNG header in " + name)
        ensure(zlib.crc32(data[offset + 4:end]) == struct.unpack_from(">I", data, end)[0],
               "PNG checksum mismatch in " + name)
        seen.add(kind)
        offset = end + 4
        if kind == b"IEND":
            ensure(length == 0 and offset == len(data) and b"IDAT" in seen, "Extra or missing PNG data in " + name)
            return
    raise SystemExit("Missing PNG terminator in " + name)


def executable(name):
    return name.startswith("Scripts/") and name.endswith((".py", ".sh"))


def check_git(files, index):
    """Compare the actual staged or committed objects, including modes and paths."""
    def git(*args, payload=None):
        return subprocess.check_output(["git", "--no-replace-objects", *args], cwd=ROOT, input=payload)

    ensure(Path(os.fsdecode(git("rev-parse", "--show-toplevel").rstrip(b"\n"))).resolve() == ROOT,
           "Run inside a dedicated Mendgrove repository")
    items = git("ls-files", "--stage", "-z") if index else git("ls-tree", "-r", "--full-tree", "-z", "HEAD")
    objects = {}
    for entry in items.split(b"\0"):
        if not entry:
            continue
        metadata, path = entry.split(b"\t", 1)
        name = os.fsdecode(path)
        ensure(name in files and name not in objects, "Unexpected or conflicted Git path. Review the tree locally.")
        mode, second, third = metadata.split()
        ensure(third == b"0" if index else second == b"blob", "Unsupported Git entry in " + name)
        ensure(mode == (b"100755" if executable(name) else b"100644"), "Unexpected Git mode for " + name)
        objects[name] = second if index else third
    ensure(objects.keys() == files.keys(), "Git is missing one or more reviewed files")
    stream = io.BytesIO(git("cat-file", "--batch", payload=b"".join(oid + b"\n" for oid in objects.values())))
    for name, oid in objects.items():
        expected = files[name]
        header = stream.readline().split()
        ensure(header == [oid, b"blob", str(len(expected)).encode()] and
               stream.read(len(expected)) == expected and stream.read(1) == b"\n",
               "Git content differs for " + name)
    ensure(not stream.read(1), "Unexpected Git content")
    print("Matched", len(files), "reviewed files against", "the Git index." if index else "HEAD.")


def read_item(name):
    path = ROOT
    for part in PurePosixPath(name).parts:
        path = path / part
        ensure(not path.is_symlink(), "Symlink rejected in " + name)
    ensure(path.resolve().is_relative_to(ROOT), "Path escapes project")
    details = path.lstat()
    ensure(stat.S_ISREG(details.st_mode) and details.st_nlink == 1, "Expected one ordinary file at " + name)
    ensure(0 < details.st_size < 4_194_304, "Unexpected file size for " + name)
    data = path.read_bytes()
    if path.suffix == ".png":
        check_png(data, name)
    else:
        source = data.decode("utf-8")
        ensure("\0" not in source, "Unexpected binary " + name)
        ensure(str(Path.home()) + "/" not in source, "Home directory reference in " + name)
        if name.startswith(("Sources/", "Docs/", "Scripts/")):
            ensure(not re.search(r"/(?:Users|home)/[A-Za-z0-9._-]+/", source), "User path in " + name)
        ensure(not re.search(r"-----BEGIN (?:[A-Z0-9]+ )?PRIVATE KEY-----|(?:gh[pousr]_|github_pat_)[a-zA-Z0-9_]{30,}", source),
               "Possible credential in " + name)
    return data

def digest(data):
    return hashlib.sha256(data).hexdigest()

def main():
    parser = argparse.ArgumentParser(description=__doc__)
    modes = parser.add_mutually_exclusive_group()
    modes.add_argument("--check-index", action="store_true", help="Check all staged paths, modes and contents")
    modes.add_argument("--check-head", action="store_true", help="Check all committed paths, modes and contents")
    modes.add_argument("--refresh", action="store_true", help="Refresh checksums for listed files after reviewing changes")
    args = parser.parse_args()
    original = read_item(LIST)
    files = {}
    seen = set()
    for line in original.decode("utf-8").splitlines():
        checksum, separator, name = line.partition("  ")
        ensure(separator and re.fullmatch("[a-f0-9]{64}", checksum) and valid_name(name), "Invalid source file entry")
        ensure(name.casefold() not in seen, "Duplicate name " + name)
        seen.add(name.casefold())
        data = read_item(name)
        ensure(args.refresh or digest(data) == checksum, "Review changes to " + name + " before refreshing the list")
        files[name] = data
    ensure({"Package.swift","Scripts/source.py","README.md","Design/Info.plist","LICENSE",
            "Design/JPEG/Attribution.txt","Design/JPEG/LICENSE.md","Design/JPEG/README.ijg"} <= files.keys(),
           "Incomplete manifest or missing licenses")
    for directory in ["Sources", "Tests", "Scripts", "Docs", "Design", ".github"]:
        for path in (ROOT / directory).rglob("*"):
            ensure(not path.is_symlink(), "Review symlinks before packaging")
            if path.is_dir() or path.name == ".DS_Store" or "__pycache__" in path.parts:
                continue
            name = path.relative_to(ROOT).as_posix()
            ensure(name in files or name == LIST, "Unlisted project file in " + directory + ". Review it locally.")
    updated = "".join(f"{digest(files[name])}  {name}\n" for name in sorted(files)).encode("utf-8")
    if args.refresh:
        (ROOT / LIST).write_bytes(updated)
        print("Updated checksums for",len(files),"listed files. Review the change before packaging.")
        return
    ensure(original == updated, "The reviewed list needs sorting")
    files[LIST] = original
    if args.check_index or args.check_head:
        check_git(files, args.check_index)
        return
    output = ROOT / "dist"
    ensure(not output.is_symlink(), "Expected an ordinary dist directory")
    output.mkdir(exist_ok=True)
    with tempfile.TemporaryDirectory(dir=output) as scratch:
        path = Path(scratch) / NAME
        with zipfile.ZipFile(path, "x") as archive:
            for name in sorted(files):
                entry = zipfile.ZipInfo(PREFIX + name, (2020,1,1,0,0,0))
                entry.create_system = 3
                entry.external_attr = (stat.S_IFREG | (0o755 if executable(name) else 0o644)) << 16
                archive.writestr(entry,files[name],compress_type=zipfile.ZIP_DEFLATED,compresslevel=9)
        with zipfile.ZipFile(path) as archive:
            ensure(archive.testzip() is None, "Invalid ZIP")
            ensure(archive.namelist() == [PREFIX+n for n in sorted(files)], "Unexpected source ZIP contents")
            for name,data in files.items():
                ensure(archive.read(PREFIX + name) == data, "Source ZIP mismatch")
        result = digest(path.read_bytes())
        sidecar = Path(scratch) / (NAME + ".sha256")
        sidecar.write_text(result + "  " + NAME + "\n",encoding="utf-8")
        for p in [path,sidecar]:
            final = output / p.name
            ensure(not final.is_symlink(), "Unexpected linked output")
            os.replace(p, final)
    print("Verified",len(files),"files in",NAME)
    print(result)

if __name__ == "__main__":
    main()
