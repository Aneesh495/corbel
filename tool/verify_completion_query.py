"""Check the compiled offline query process against a full-prefix matrix oracle."""
import itertools
import json
import math
import pathlib
import subprocess
import sys
import tempfile


def distance(a, b, swaps):
    rows = [[0] * (len(b) + 1) for _ in range(len(a) + 1)]
    for i in range(len(a) + 1):
        rows[i][0] = i
    for j in range(len(b) + 1):
        rows[0][j] = j
    for i in range(1, len(a) + 1):
        for j in range(1, len(b) + 1):
            rows[i][j] = min(rows[i - 1][j] + 1, rows[i][j - 1] + 1,
                             rows[i - 1][j - 1] + (a[i - 1] != b[j - 1]))
            if swaps and i > 1 and j > 1 and a[i - 1] == b[j - 2] and a[i - 2] == b[j - 1]:
                rows[i][j] = min(rows[i][j], rows[i - 2][j - 2] + 1)
    return rows[-1][-1]


def oracle(req):
    query = req["query"].strip()
    if not query or not req["limit"]:
        return []
    fixed = min(req["prefixLength"], len(query)) if req["fuzzy"] else len(query)
    result = []
    for row in req["entries"]:
        word, weight = row["text"].strip(), row["weight"]
        if not word.startswith(query[:fixed]):
            continue
        if req["fuzzy"]:
            suffix = word[fixed:]
            distances = [distance(query[fixed:], suffix[:n], req["transpositions"])
                         for n in range(len(suffix) + 1)]
            accepted = [d for d in distances if d <= req["maxEdits"]]
            if not accepted:
                continue
            d = max(accepted) if weight < 0 else min(accepted)
        else:
            d = 0
        result.append(dict(text=word, score=weight * (1.0 / (1.0 + d)), distance=d))
    return sorted(result, key=lambda r: (-r["score"], r["distance"], r["text"]))[:req["limit"]]


def main():
    exe = str(pathlib.Path(sys.argv[1]).resolve())
    words = ["".join(chars) for n in range(1, 5)
             for chars in itertools.product("abc", repeat=n)]
    entries = [dict(text=word, weight=(i % 17 + 1) * (-1 if i % 5 == 0 else 1))
               for i, word in enumerate(words)]
    count = 0
    with tempfile.TemporaryDirectory() as cwd:
        def run(data):
            return subprocess.run([exe], input=data, capture_output=True, cwd=cwd,
                                  timeout=10, check=False)
        for query, fuzzy, swaps, fixed, limit in itertools.product(
                ["ab", "cba", "abc", "", "zz"], [False, True],
                [False, True], [0, 1, 3], [0, 1, 7, 64]):
            req = dict(version=1, entries=entries, query=query, fuzzy=fuzzy,
                       transpositions=swaps, prefixLength=fixed, limit=limit, maxEdits=1)
            process = run(json.dumps(req).encode())
            assert process.returncode == 0, process.stderr
            receipt = json.loads(process.stdout)
            expected = oracle(req)
            actual = receipt["suggestions"]
            assert receipt["version"] == 1 and len(actual) == len(expected), (req, actual, expected)
            for a, b in zip(actual, expected):
                assert (a["text"], a["distance"]) == (b["text"], b["distance"]), (req, a, b)
                assert math.isclose(a["score"], b["score"], abs_tol=1e-12)
            stats = receipt["stats"]
            assert all(type(value) is int and value >= 0 for value in stats.values())
            assert stats["peakRetained"] <= limit
            assert stats["terminalEntries"] <= len(entries)
            if not fuzzy:
                assert stats["distanceRows"] == 0
            count += 1
        for data in [b"{", b"null", b"\xff", b" " * (512 * 1024 + 1),
                     json.dumps(dict(req, limit=-1)).encode(),
                     json.dumps(dict(req, entries=[dict(text="a", weight="bad")])).encode()]:
            process = run(data)
            assert process.returncode == 2 and not process.stdout and process.stderr
    print(f"Verified {count} independent process query cases and six fail-closed requests")


if __name__ == "__main__":
    main()
