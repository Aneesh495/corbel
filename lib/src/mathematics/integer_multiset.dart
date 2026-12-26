/// One entire run of equal labels in a finite, synthetic integer multiset.
/// Counts and labels are unbounded integers; no floating-point conversion.
class IntegerRun {
  final BigInt value;
  final BigInt count;
  const IntegerRun(this.value, this.count);
}

/// Exact half-open rank interval [below, through) for a label.
/// For an absent label the endpoints are equal.
typedef IntegerRank = ({BigInt below, BigInt through});

/// Immutable canonical finite integer multiset, independent of insertion order.
/// This mathematical study is not used by Corbel's retrieval engine.
class IntegerMultiset {
  final List<IntegerRun> runs;
  final List<BigInt> _prefix;
  final List<BigInt> _weightedPrefix;

  IntegerMultiset._(this.runs, this._prefix, this._weightedPrefix);

  factory IntegerMultiset.fromRuns(Iterable<IntegerRun> input) {
    final counts = <BigInt, BigInt>{};
    for (final run in input) {
      if (run.count <= BigInt.zero) {
        throw ArgumentError.value(run.count, 'count', 'must be positive');
      }
      counts.update(run.value, (n) => n + run.count,
          ifAbsent: () => run.count);
    }
    final keys = counts.keys.toList()..sort();
    return IntegerMultiset._canonical(
        keys.map((key) => IntegerRun(key, counts[key]!)).toList());
  }

  factory IntegerMultiset._canonical(List<IntegerRun> sorted) {
    final prefix = <BigInt>[BigInt.zero];
    final weighted = <BigInt>[BigInt.zero];
    for (final run in sorted) {
      prefix.add(prefix.last + run.count);
      weighted.add(weighted.last + run.count * run.value);
    }
    return IntegerMultiset._(
        List<IntegerRun>.unmodifiable(sorted),
        List<BigInt>.unmodifiable(prefix),
        List<BigInt>.unmodifiable(weighted));
  }

  BigInt get count => _prefix.last;
  BigInt get sum => _weightedPrefix.last;

  int _bound(BigInt value, {required bool inclusive}) {
    var lo = 0;
    var hi = runs.length;
    while (lo < hi) {
      final mid = lo + ((hi - lo) ~/ 2);
      final cmp = runs[mid].value.compareTo(value);
      if (cmp < 0 || (inclusive && cmp == 0)) {
        lo = mid + 1;
      } else {
        hi = mid;
      }
    }
    return lo;
  }

  IntegerRank rankOf(BigInt value) => (
        below: _prefix[_bound(value, inclusive: false)],
        through: _prefix[_bound(value, inclusive: true)],
      );

  BigInt select(BigInt rank) {
    if (rank < BigInt.zero || rank >= count) {
      throw RangeError('zero-based rank outside finite multiset');
    }
    var lo = 0;
    var hi = runs.length;
    while (lo < hi) {
      final mid = lo + ((hi - lo) ~/ 2);
      if (_prefix[mid + 1] <= rank) {
        lo = mid + 1;
      } else {
        hi = mid;
      }
    }
    return runs[lo].value;
  }

  /// Nearest-rank definition with endpoints: q=0 selects minimum,
  /// q=1 selects maximum, otherwise rank=ceil(q*N)-1.
  BigInt quantile(BigInt numerator, BigInt denominator) {
    if (denominator <= BigInt.zero ||
        numerator < BigInt.zero ||
        numerator > denominator) {
      throw ArgumentError('expected an exact rational fraction in [0,1]');
    }
    if (count == BigInt.zero) {
      throw StateError('empty multiset has no quantile');
    }
    final rank = numerator == BigInt.zero
        ? BigInt.zero
        : (numerator * count + denominator - BigInt.one) ~/ denominator -
            BigInt.one;
    return select(rank);
  }

  /// Exact inclusive range count and weighted sum.
  ({BigInt count, BigInt sum}) range(BigInt lower, BigInt upper) {
    if (lower > upper) throw ArgumentError('reversed interval');
    final lo = _bound(lower, inclusive: false);
    final hi = _bound(upper, inclusive: true);
    return (
      count: _prefix[hi] - _prefix[lo],
      sum: _weightedPrefix[hi] - _weightedPrefix[lo]
    );
  }

  /// Linear ordered merge, independent of source partition or merge direction.
  IntegerMultiset merge(IntegerMultiset other) {
    final result = <IntegerRun>[];
    var i = 0;
    var j = 0;
    while (i < runs.length || j < other.runs.length) {
      if (j == other.runs.length ||
          (i < runs.length && runs[i].value < other.runs[j].value)) {
        result.add(runs[i++]);
      } else if (i == runs.length || other.runs[j].value < runs[i].value) {
        result.add(other.runs[j++]);
      } else {
        final a = runs[i++];
        final b = other.runs[j++];
        result.add(IntegerRun(a.value, a.count + b.count));
      }
    }
    return IntegerMultiset._canonical(result);
  }

  /// Exact partial inverse of merge. Rejects missing or excessive counts
  /// before returning any result; both operands remain unchanged.
  IntegerMultiset subtract(IntegerMultiset other) {
    final result = <IntegerRun>[];
    var j = 0;
    for (final run in runs) {
      if (j < other.runs.length && other.runs[j].value < run.value) {
        throw ArgumentError('subtrahend is not contained');
      }
      var remaining = run.count;
      if (j < other.runs.length && other.runs[j].value == run.value) {
        remaining -= other.runs[j++].count;
      }
      if (remaining < BigInt.zero) {
        throw ArgumentError('subtrahend is not contained');
      }
      if (remaining > BigInt.zero) {
        result.add(IntegerRun(run.value, remaining));
      }
    }
    if (j != other.runs.length) {
      throw ArgumentError('subtrahend is not contained');
    }
    return IntegerMultiset._canonical(result);
  }
}
