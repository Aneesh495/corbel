"""Build a deterministic, explicitly scoped Corbel completion source tar."""
import hashlib
import io
import json
import pathlib
import sys
import tarfile

ROOT = pathlib.Path(__file__).resolve().parents[1]
FILES = (
    "LICENSE",
    "docs/completion-query.md",
    "bin/completion_query.dart",
    "lib/src/suggest/completion_suggester.dart",
    "lib/src/suggest/suggest_models.dart",
    "lib/src/suggest/query_receipt.dart",
    "tool/verify_completion_query.py",
    "tool/package_completion_query.py",
)


def add(archive, name, data):
    member = tarfile.TarInfo(name)
    member.size = len(data)
    member.mode = 0o644
    member.mtime = 0
    archive.addfile(member, io.BytesIO(data))


def main():
    data = {name: (ROOT / name).read_bytes() for name in FILES}
    manifest = {name: hashlib.sha256(value).hexdigest() for name, value in data.items()}
    with tarfile.open(sys.argv[1], "w", format=tarfile.USTAR_FORMAT) as archive:
        for name, value in sorted(data.items()):
            add(archive, name, value)
        add(archive, "MANIFEST.json",
            (json.dumps(manifest, sort_keys=True, indent=2) + "\n").encode())


if __name__ == "__main__":
    main()
