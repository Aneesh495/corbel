"""Deterministic isolated source package for the finite integer study only."""
import hashlib
import io
import json
import pathlib
import tarfile
import sys

ROOT = pathlib.Path(__file__).resolve().parents[1]
FILES = (
    "LICENSE",
    "analysis_options.yaml",
    "bin/integer_rank_study.dart",
    "docs/integer-multiset-study.md",
    "lib/src/mathematics/compact_integer_ranks.dart",
    "lib/src/mathematics/integer_multiset.dart",
    "lib/src/mathematics/integer_rank_receipt.dart",
    "lib/src/mathematics/integer_transport.dart",
    "test/mathematics/compact_integer_ranks_test.dart",
    "test/mathematics/integer_multiset_test.dart",
    "test/mathematics/integer_rank_receipt_test.dart",
    "test/mathematics/integer_transport_test.dart",
)
PUBSPEC = b"""name: corbel
description: Standalone finite integer rank mathematics study
version: 0.1.0
publish_to: none
environment:
  sdk: '>=3.0.0 <4.0.0'
dev_dependencies:
  lints: ^6.1.0
  test: ^1.24.0
"""


def payload(root=ROOT):
    files = {path: (root / path).read_bytes() for path in FILES}
    files["pubspec.yaml"] = PUBSPEC
    manifest = {path: hashlib.sha256(data).hexdigest()
                for path, data in sorted(files.items())}
    files["MANIFEST.json"] = (
        json.dumps(manifest, sort_keys=True, separators=(",", ":")) + "\n"
    ).encode("ascii")
    return files


def archive_bytes(files):
    output = io.BytesIO()
    with tarfile.open(fileobj=output, mode="w", format=tarfile.USTAR_FORMAT) as tar:
        for name, data in sorted(files.items()):
            info = tarfile.TarInfo(name)
            info.size = len(data)
            info.mode = 0o644
            info.uid = info.gid = info.mtime = 0
            info.uname = info.gname = ""
            tar.addfile(info, io.BytesIO(data))
    return output.getvalue()


def main():
    if len(sys.argv) != 2:
        raise SystemExit("usage: package_integer_rank_study.py OUTPUT.tar")
    data = archive_bytes(payload())
    path = pathlib.Path(sys.argv[1])
    path.write_bytes(data)
    print(f"{hashlib.sha256(data).hexdigest()} {len(data)} bytes")


if __name__ == "__main__":
    main()
