# Exact finite integer multiset study

A standalone native Dart mathematical reference for synthetic integer labels and
positive arbitrary-precision multiplicities. This does not modify Corbel's
retrieval, vector, server or approximate floating-point aggregation behavior.

The immutable canonical representation stores one sorted run per distinct
label and two cumulative arrays. Rank intervals, selection and exact inclusive
range totals take logarithmic comparisons in distinct run count. Merge and
partial subtraction traverse both ordered input sequences once, without
expanding multiplicities. Nearest-rank quantiles use exact rational fractions
and a documented endpoint convention. Empty selections reject explicitly.

The independent test oracle expands every one of 243 finite count vectors
over five labels, compares every rank, interval and eighth-quantile, and tests
counts exceeding 2^100 without expansion. The compact representation preserves exact masses and boundary multiplicities,
providing explicit rank and selected-label intervals. Its source-bound verifier
checks every run and canonical partition boundary. Integer distance receipts
bind both marginals and compare monotone pairing cost with an independent
integral of cumulative imbalance. All calculations use BigInt.

## Run the finite study

```sh
dart run bin/integer_rank_study.dart demo > receipt.json
dart run bin/integer_rank_study.dart verify receipt.json
dart test test/mathematics
python3 tool/package_integer_rank_study.py integer-rank-study.tar
```

The portable receipt requires canonical decimal text, fixed shape, and exact
replay; it is not a signature or claim about an external dataset. The source
archive is a deterministic sorted USTAR, contains only the mathematical
modules, CLI, tests, license and a minimal SDK package description. An isolated
native build and tests run outside the original repository. No change to
Corbel's production interfaces, retrieval or approximate digest.

The portable-boundary acceptance exercises 10,000 distinct integer runs per
source, each with multiplicity 2^80, without materializing observations. It
checks exact distance, 2,500 compact buckets, sampled rank bounds and detached
round-trip, and reports elapsed time and encoded length without a brittle time
threshold.
