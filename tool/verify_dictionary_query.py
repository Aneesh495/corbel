"""Independent process and wire oracle for the standalone weighted dictionary."""
import base64
import itertools
import json
import pathlib
import subprocess
import sys
import tempfile


def read_dictionary(encoded, expected_count, max_depth):
    data = base64.b64decode(encoded, validate=True)
    offset = 0

    def integer():
        nonlocal offset
        value = 0
        for group in range(9):
            byte = data[offset]
            offset += 1
            value |= (byte & 127) << (7 * group)
            if byte < 128:
                assert group == 0 or byte != 0
                return value
        raise AssertionError("noncanonical varint")

    count = integer()
    states = []
    for _ in range(count):
        final, weight, arcs = integer(), integer(), integer()
        assert final in (0, 1) and (final or weight == 0)
        transitions = []
        for _ in range(arcs):
            label = data[offset]
            offset += 1
            output, target = integer(), integer()
            assert not transitions or transitions[-1][0] < label
            transitions.append((label, output, target))
        states.append((final, weight, transitions))
    assert offset == len(data)
    path = bytearray()
    result = {}
    # Explicit path stack handles the deep fixture independently of Dart.
    stack = [(0, 0, -1)]
    while stack:
        state, prefix, cursor = stack[-1]
        final, weight, arcs = states[state]
        if cursor == -1:
            if final:
                term = path.decode("utf-8")
                assert term not in result and len(result) < expected_count
                result[term] = prefix + weight
            stack[-1] = (state, prefix, 0)
        elif cursor == len(arcs):
            stack.pop()
            if stack:
                path.pop()
        else:
            label, output, target = arcs[cursor]
            stack[-1] = (state, prefix, cursor + 1)
            assert 0 <= target < count and len(path) < max_depth
            path.append(label)
            stack.append((target, prefix + output, -1))
    assert len(result) == expected_count
    return result, len(data)


def distance(a, b):
    row = list(range(len(b) + 1))
    for i, value in enumerate(a, 1):
        following = [i]
        for j, other in enumerate(b, 1):
            following.append(min(row[j] + 1, following[-1] + 1,
                                 row[j-1] + (value != other)))
        row = following
    return row[-1]


def main():
    exe = str(pathlib.Path(sys.argv[1]).resolve())
    words = [""] + ["".join(t) for n in range(1, 4)
                    for t in itertools.product("aé😀", repeat=n)]
    with tempfile.TemporaryDirectory() as cwd:
        def run(payload):
            return subprocess.run([exe], input=payload, capture_output=True,
                                  cwd=cwd, timeout=20, check=False)

        def check(req, known=None):
            process = run(json.dumps(req, ensure_ascii=False).encode())
            assert process.returncode == 0, process.stderr
            actual = json.loads(process.stdout)
            expected = {r["term"]: r["weight"] for r in req["entries"]}
            decoded, size = read_dictionary(actual["recordBase64"], len(expected),
                                            max(map(lambda s:len(s.encode()), expected), default=0))
            assert decoded == expected and actual["recordBytes"] == size
            assert actual["entries"] == len(expected) and actual["version"] == 1
            assert actual["lookups"] == [{"term":s,"weight":expected.get(s)} for s in req["lookups"]]
            ordered = sorted(expected, key=lambda s:s.encode())
            assert actual["prefixes"] == [
                {"prefix":p,"matches":[{"term":s,"weight":expected[s]} for s in ordered if s.startswith(p)]}
                for p in req["prefixes"]]
            assert len(actual["fuzzy"]) == len(req["fuzzy"])
            for query, result in zip(req["fuzzy"], actual["fuzzy"]):
                assert result["term"] == query["term"] and result["edits"] == query["edits"]
                costs = known if known is not None else {s:distance(s,query["term"]) for s in expected}
                matches = [{"term":s,"weight":expected[s],"distance":costs[s],"scalarLength":len(s)}
                           for s in ordered if costs.get(s, 3) <= query["edits"]]
                assert result["matches"] == matches
            reverse = dict(req, entries=list(reversed(req["entries"])))
            second = run(json.dumps(reverse, ensure_ascii=False).encode())
            assert second.returncode == 0 and json.loads(second.stdout) == actual
            return req

        for seed in range(24):
            selected = [s for i,s in enumerate(words) if (i+seed)%5 != 0]
            entries = [{"term":s,"weight":(i*37+seed)%99} for i,s in enumerate(selected)]
            req = {"version":1,"entries":entries,"lookups":["","a","é😀","missing"],
                   "prefixes":["","a","é","😀"],"fuzzy":[{"term":"éa","edits":k} for k in range(3)]}
            check(req)
        check({"version":1,"entries":[{"term":"","weight":9223372036854775807},{"term":"a","weight":0}],
               "lookups":["","a"],"prefixes":[""],"fuzzy":[{"term":"","edits":1}]})
        check({"version":1,"entries":[],"lookups":[""],"prefixes":[""],"fuzzy":[{"term":"","edits":0}]})
        prefix = "a"*20000
        target = prefix+"é中😀z"
        variants = {target:0,prefix+"é中😀x":1,prefix+"é中😀zz":1,prefix+"é中😀":1,prefix+"o中😁x":3}
        req = {"version":1,"entries":[{"term":s,"weight":i+3} for i,s in enumerate(variants)],
               "lookups":[target],"prefixes":[prefix],"fuzzy":[{"term":target,"edits":1}]}
        check(req, variants)
        baseline = {"version":1,"entries":[],"lookups":[],"prefixes":[],"fuzzy":[]}
        bad = [b"{",b"null",b"\xff",b" "*(256*1024+1),
               json.dumps(dict(baseline,entries=[{"term":"a","weight":-1}])).encode(),
               json.dumps(dict(baseline,entries=[{"term":"a","weight":1},{"term":"a","weight":2}])).encode(),
               json.dumps(dict(baseline,fuzzy=[{"term":"a","edits":3}])).encode(),
               json.dumps(dict(baseline,version=2)).encode(),
               json.dumps(dict(baseline,lookups=["a"]*17)).encode()]
        for payload in bad:
            process = run(payload)
            assert process.returncode == 2 and not process.stdout and process.stderr
    print("Verified 27 literal dictionary and wire cases, reversed determinism, nine rejected requests")


if __name__ == "__main__":
    main()
