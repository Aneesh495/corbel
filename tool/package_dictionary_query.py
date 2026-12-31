"""Build a deterministic, explicitly scoped Corbel weighted dictionary source tar."""
import hashlib
import io
import json
import pathlib
import sys
import tarfile

ROOT = pathlib.Path(__file__).resolve().parents[1]
FILES = (
    "LICENSE",
    "docs/fst-dictionary.md",
    "docs/fst_internals.md",
    "bin/dictionary_query.dart",
    "lib/src/index/fst/dictionary_receipt.dart",
    "lib/src/index/fst/fst.dart",
    "lib/src/index/fst/fst_builder.dart",
    "lib/src/index/fst/fst_node.dart",
    "lib/src/utils/bytes_ref.dart",
    "lib/src/storage/index_input.dart",
    "lib/src/storage/index_output.dart",
    "lib/src/storage/checksum.dart",
    "lib/src/storage/vbyte.dart",
    "lib/src/storage/byte_buffer.dart",
    "tool/verify_dictionary_query.py",
    "tool/package_dictionary_query.py",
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
