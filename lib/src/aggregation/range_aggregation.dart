import '../index/segment_reader.dart';
import 'terms_aggregation.dart';

/// Specification for a numeric range bucket [from, to).
class RangeBucketSpec {
  final String? key;
  final num? from;
  final num? to;

  const RangeBucketSpec({
    this.key,
    this.from,
    this.to,
  });

  String get effectiveKey => key ?? '${from ?? "*"}-${to ?? "*"}';

  bool contains(num val) {
    if (val.isNaN || from?.isNaN == true || to?.isNaN == true) return false;
    if (from != null && val < from!) return false;
    if (to != null && val >= to!) return false;
    return true;
  }
}

/// Selects a single candidate by lower-bound search only when definitions
/// are provably disjoint, retaining literal multi-match semantics otherwise.
class RangeBucketMatcher {
  final List<RangeBucketSpec> ranges;
  late final List<int>? _ordered;

  RangeBucketMatcher(List<RangeBucketSpec> source)
      : ranges = List<RangeBucketSpec>.unmodifiable(source) {
    _ordered = _disjointOrder();
  }

  bool get usesBinarySearch => _ordered != null;

  List<int>? _disjointOrder() {
    for (final r in ranges) {
      if (r.from?.isFinite == false || r.to?.isFinite == false ||
          (r.from != null && r.to != null && r.from! >= r.to!)) {
        return null;
      }
    }
    final indices = List<int>.generate(ranges.length, (i) => i);
    indices.sort((i, j) {
      final a = ranges[i].from, b = ranges[j].from;
      if (a == null) return b == null ? i.compareTo(j) : -1;
      if (b == null) return 1;
      final cmp = a.compareTo(b);
      return cmp == 0 ? i.compareTo(j) : cmp;
    });
    for (var i = 1; i < indices.length; i++) {
      final previous = ranges[indices[i - 1]].to;
      final next = ranges[indices[i]].from;
      if (previous == null || next == null || previous > next) return null;
    }
    return indices;
  }

  /// Emits original definition indices and returns the number of bucket
  /// probes for independent operation-count checks.
  int visitMatches(num val, void Function(int) emit) {
    if (val.isNaN) return 0;
    final ordered = _ordered;
    if (ordered == null) {
      for (var i = 0; i < ranges.length; i++) {
        if (ranges[i].contains(val)) emit(i);
      }
      return ranges.length;
    }
    var low = 0, high = ordered.length, probes = 0;
    while (low < high) {
      final mid = low + ((high - low) ~/ 2);
      final from = ranges[ordered[mid]].from;
      probes++;
      if (from == null || from <= val) {
        low = mid + 1;
      } else {
        high = mid;
      }
    }
    if (low > 0) {
      final i = ordered[low - 1];
      probes++;
      if (ranges[i].contains(val)) emit(i);
    }
    return probes;
  }
}

/// Aggregation dividing numeric columnar data into defined intervals.
class RangeAggregation extends Aggregation {
  final String field;
  final List<RangeBucketSpec> ranges;

  const RangeAggregation({
    required super.name,
    required this.field,
    required this.ranges,
  });

  @override
  AggregationCollector newCollector(SegmentReader segmentReader) {
    return _RangeCollector(
      name: name,
      field: field,
      ranges: ranges,
      segmentReader: segmentReader,
    );
  }
}

class _RangeCollector extends AggregationCollector {
  final String field;
  final List<RangeBucketSpec> ranges;
  final SegmentReader segmentReader;

  final List<int> _counts;
  final RangeBucketMatcher _matcher;
  dynamic _ndv;

  _RangeCollector({
    required super.name,
    required this.field,
    required List<RangeBucketSpec> ranges,
    required this.segmentReader,
  }) : ranges = List<RangeBucketSpec>.unmodifiable(ranges),
       _matcher = RangeBucketMatcher(ranges),
       _counts = List<int>.filled(ranges.length, 0) {
    _ndv = segmentReader.getNumericDocValues(field);
  }

  @override
  void collect(int docId) {
    if (_ndv == null) return;
    final val = _ndv.get(docId) as num;

    _matcher.visitMatches(val, (i) => _counts[i]++);
  }

  @override
  AggregationResult buildResult() {
    return RangeAggregationResult(
      name: name,
      ranges: ranges,
      counts: _counts,
    );
  }
}

/// Result of numeric range aggregation.
class RangeAggregationResult extends AggregationResult {
  final List<RangeBucketSpec> ranges;
  final List<int> counts;

  const RangeAggregationResult({
    required super.name,
    required this.ranges,
    required this.counts,
  });

  @override
  AggregationResult mergeWith(AggregationResult other) {
    if (other is! RangeAggregationResult) return this;

    if (name != other.name || ranges.length != other.ranges.length ||
        counts.length != ranges.length || other.counts.length != ranges.length) {
      throw ArgumentError('Cannot merge incompatible range aggregation results');
    }
    for (var i = 0; i < ranges.length; i++) {
      final left = ranges[i];
      final right = other.ranges[i];
      if (left.effectiveKey != right.effectiveKey ||
          left.from != right.from || left.to != right.to) {
        throw ArgumentError('Cannot merge different range bucket definitions');
      }
    }
    final mergedCounts = List<int>.filled(ranges.length, 0);
    for (var i = 0; i < ranges.length; i++) {
      mergedCounts[i] = counts[i] + other.counts[i];
    }

    return RangeAggregationResult(
      name: name,
      ranges: ranges,
      counts: mergedCounts,
    );
  }

  @override
  Map<String, dynamic> toJson() {
    final bucketList = <Map<String, dynamic>>[];
    for (var i = 0; i < ranges.length; i++) {
      final r = ranges[i];
      bucketList.add({
        'key': r.effectiveKey,
        if (r.from != null) 'from': r.from,
        if (r.to != null) 'to': r.to,
        'doc_count': counts[i],
      });
    }
    return {'buckets': bucketList};
  }
}
