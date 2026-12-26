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
counts exceeding 2^100 without expansion. More advanced compressed interval
bounds, replay certificates and independent source packaging are planned.
