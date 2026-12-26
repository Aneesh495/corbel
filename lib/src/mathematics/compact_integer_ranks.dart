import 'integer_multiset.dart';

/// A contiguous run group. Boundary label multiplicities are preserved exactly;
/// the labels in the interior may be absent from the compact representation.
class IntegerRankBucket {
  final BigInt lower;
  final BigInt upper;
  final BigInt mass;
  final BigInt firstCount;
  final BigInt lastCount;
  final int runCount;

  const IntegerRankBucket(
      this.lower, this.upper, this.mass, this.firstCount, this.lastCount,
      this.runCount);
}

typedef IntegerBounds = ({BigInt lower, BigInt upper});
typedef CompactRankBounds = ({IntegerBounds below, IntegerBounds through});

/// Deterministic exact-mass compression for synthetic finite integer multisets.
/// A bucket never splits an equal-label run. Heavy singletons remain exact.
/// The certificate is checked against supplied source runs, not authenticating
/// any source outside the finite mathematical input.
class CompactIntegerRanks {
  final List<IntegerRankBucket> buckets;
  final List<BigInt> _prefix;
  final BigInt capacity;

  CompactIntegerRanks._(this.buckets, this._prefix, this.capacity);

  factory CompactIntegerRanks.build(IntegerMultiset source, BigInt capacity) {
    if (capacity <= BigInt.zero) throw ArgumentError('nonpositive capacity');
    final buckets = <IntegerRankBucket>[];
    var start = 0;
    while (start < source.runs.length) {
      var end = start + 1;
      var weight = source.runs[start].count;
      while (end < source.runs.length &&
          weight + source.runs[end].count <= capacity) {
        weight += source.runs[end].count;
        end++;
      }
      final first = source.runs[start];
      final last = source.runs[end - 1];
      buckets.add(IntegerRankBucket(first.value, last.value, weight,
          first.count, last.count, end - start));
      start = end;
    }
    return CompactIntegerRanks.fromCertificate(source, capacity, buckets);
  }

  /// Checks coverage directly against the source, including no omitted runs,
  /// exact boundary counts, exact total mass and deterministic greedy boundary.
  /// Does not invoke the compression algorithm.
  factory CompactIntegerRanks.fromCertificate(
      IntegerMultiset source, BigInt capacity,
      Iterable<IntegerRankBucket> certificate) {
    if (capacity <= BigInt.zero) throw ArgumentError('nonpositive capacity');
    final buckets = List<IntegerRankBucket>.unmodifiable(certificate);
    final prefix = <BigInt>[BigInt.zero];
    var cursor = 0;
    for (final bucket in buckets) {
      if (bucket.runCount <= 0 ||
          bucket.runCount > source.runs.length - cursor) {
        throw const FormatException('invalid bucket run coverage');
      }
      final end = cursor + bucket.runCount;
      final first = source.runs[cursor];
      final last = source.runs[end - 1];
      var mass = BigInt.zero;
      for (var i = cursor; i < end; i++) {
        mass += source.runs[i].count;
      }
      if (first.value != bucket.lower || last.value != bucket.upper ||
          bucket.firstCount != first.count || bucket.lastCount != last.count ||
          bucket.mass != mass || (mass > capacity && bucket.runCount != 1)) {
        throw const FormatException('bucket does not bind source runs');
      }
      if (end < source.runs.length &&
          mass + source.runs[end].count <= capacity) {
        throw const FormatException('noncanonical greedy boundary');
      }
      prefix.add(prefix.last + mass);
      cursor = end;
    }
    if (cursor != source.runs.length || prefix.last != source.count) {
      throw const FormatException('incomplete bucket coverage');
    }
    return CompactIntegerRanks._(
        buckets, List<BigInt>.unmodifiable(prefix), capacity);
  }

  BigInt get count => _prefix.last;

  static IntegerBounds _exact(BigInt value) => (lower: value, upper: value);

  /// Bounds for the count strictly below a queried label and through it.
  /// Existing bucket endpoints are exact. For the interior the boundary
  /// multiplicities give tighter bounds than the raw bucket mass.
  CompactRankBounds rankOf(BigInt label) {
    var lo = 0;
    var hi = buckets.length;
    while (lo < hi) {
      final mid = lo + ((hi - lo) ~/ 2);
      if (buckets[mid].upper < label) {
        lo = mid + 1;
      } else {
        hi = mid;
      }
    }
    final base = _prefix[lo];
    if (lo == buckets.length || label < buckets[lo].lower) {
      return (below: _exact(base), through: _exact(base));
    }
    final b = buckets[lo];
    final end = _prefix[lo + 1];
    if (label == b.lower) {
      return (below: _exact(base), through: _exact(base + b.firstCount));
    }
    if (label == b.upper) {
      return (below: _exact(end - b.lastCount), through: _exact(end));
    }
    final interval = (lower: base + b.firstCount, upper: end - b.lastCount);
    return (below: interval, through: interval);
  }

  /// Bounds on the selected integer label, with exact first/last run ranks.
  IntegerBounds select(BigInt rank) {
    if (rank < BigInt.zero || rank >= count) {
      throw RangeError('zero-based rank outside finite multiset');
    }
    var lo = 0;
    var hi = buckets.length;
    while (lo < hi) {
      final mid = lo + ((hi - lo) ~/ 2);
      if (_prefix[mid + 1] <= rank) {
        lo = mid + 1;
      } else {
        hi = mid;
      }
    }
    final b = buckets[lo];
    if (rank < _prefix[lo] + b.firstCount) return _exact(b.lower);
    if (rank >= _prefix[lo + 1] - b.lastCount) return _exact(b.upper);
    return (lower: b.lower + BigInt.one, upper: b.upper - BigInt.one);
  }
}
