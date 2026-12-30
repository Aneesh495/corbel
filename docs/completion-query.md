# Offline completion query

A standalone native Dart entry point for the weighted completion trie.
It reads one UTF-8 JSON request from standard input and returns one JSON result.
The command does not open a network connection, use a search service, or access
the current working directory. No Dart package download is needed for this entry
point or its isolated source kit.

```sh
dart compile exe bin/completion_query.dart -o /tmp/corbel-completion
printf '%s\n' '{"version":1,"entries":[{"text":"abcd","weight":12},{"text":"acbd","weight":9}],"query":"acbd","limit":5,"fuzzy":true,"maxEdits":1,"prefixLength":1,"transpositions":true}' | /tmp/corbel-completion
python3 tool/verify_completion_query.py /tmp/corbel-completion
```

The first suggestion is `acbd` (score 9, distance 0); the second is
`abcd` (score 6, distance 1). Fuzzy queries accept matching prefixes, not
necessarily the entire candidate, with optional adjacent transpositions.
With negative weights the highest score uses the greatest accepted distance.
Exact queries retain duplicate entries; fuzzy queries retain the best row
per text. The engine trims leading/trailing whitespace and uses UTF-16 units.

The version-1 request has exactly the fields shown. Bounds: one request up
to 512 KiB, up to 1,000 entries, nonempty text up to 128 UTF-16 units,
finite weights within +/-1 billion, query up to 64 units, result limit 0-64,
edit budget 0-4 and fixed prefix 0-64. Missing/unknown fields or malformed
input produce exit code 2 and no result on stdout. The empty query or zero
limit returns no suggestions.

The receipt includes explicit integer distance for every row. Its stats
are actual trie visits (excluding traversal to the fixed prefix), terminal
entries inspected, dynamic-programming rows computed, and peak retained
ranked results. They are not timing measurements.

The standalone source kit includes the MIT license, this guide, the exact
engine, adapter, command, independent process verifier and packager. It
does not claim to package the entire Corbel search server.
