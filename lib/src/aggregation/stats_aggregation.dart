import 'dart:math' as math;
import 'dart:typed_data';
import '../core/schema.dart';
import '../index/segment_reader.dart';
import 't_digest.dart';
import 'terms_aggregation.dart';

// Neumaier's two-component accumulator keeps the low-order residual
// available when separately collected segments are merged. The guarantee
// here is improved finite arithmetic, not arbitrary-precision summation.
(double, double) _addSum(double high, double low, double value) {
  final next = high + value;
  if (!high.isFinite || !low.isFinite || !value.isFinite || !next.isFinite) {
    return (next, 0.0);
  }
  final error = high.abs() >= value.abs()
      ? (high - next) + value
      : (value - next) + high;
  return (next, low + error);
}

/// Single-pass numerically stable statistics aggregation (min, max, sum, avg, variance, stdDev).
class StatsAggregation extends Aggregation {
  final String field;

  const StatsAggregation({
    required super.name,
    required this.field,
  });

  @override
  AggregationCollector newCollector(SegmentReader segmentReader) {
    return _StatsCollector(
      name: name,
      field: field,
      segmentReader: segmentReader,
    );
  }
}

class _StatsCollector extends AggregationCollector {
  final String field;
  final SegmentReader segmentReader;

  dynamic _ndv;
  final ByteData _floatBits = ByteData(8);
  int _count = 0;
  double _min = double.infinity;
  double _max = -double.infinity;
  double _sum = 0.0;
  double _sumCorrection = 0.0;
  double _m2 = 0.0; // Welford's accumulator for variance
  double _origin = 0.0;
  double _meanOffset = 0.0;

  _StatsCollector({
    required super.name,
    required this.field,
    required this.segmentReader,
  }) {
    _ndv = segmentReader.getNumericDocValues(field);
  }

  @override
  void collect(int docId) {
    if (_ndv == null) return;
    final raw = _ndv.get(docId) as int;
    final double val;
    if (segmentReader.info.schema.fields[field]?.type == FieldType.float64) {
      _floatBits.setInt64(0, raw);
      val = _floatBits.getFloat64(0);
    } else {
      val = raw.toDouble();
    }

    if (_count == 0) _origin = val;
    _count++;
    final (sum, correction) = _addSum(_sum, _sumCorrection, val);
    _sum = sum;
    _sumCorrection = correction;
    if (val < _min) _min = val;
    if (val > _max) _max = val;

    // Keep the working mean relative to the first observation. Rebuilding
    // it from a rounded raw sum loses small variation at large offsets.
    final shifted = val - _origin;
    final delta = shifted - _meanOffset;
    final previousMean = _origin + _meanOffset;
    final nextOffset = _meanOffset + delta / _count;
    if ((!shifted.isFinite || !delta.isFinite || !nextOffset.isFinite ||
        !(_origin + nextOffset).isFinite) &&
        previousMean.isFinite && val.isFinite) {
      // Rebase on a finite convex combination when the relative
      // displacement itself is unrepresentable. Such a displacement
      // already implies that the finite-population second moment overflows.
      final rightWeight = 1.0 / _count;
      _origin = previousMean * ((_count - 1) / _count) + val * rightWeight;
      _meanOffset = 0.0;
      _m2 = double.infinity;
    } else {
      _meanOffset = nextOffset;
      _m2 += delta * (shifted - _meanOffset);
    }
  }

  @override
  AggregationResult buildResult() {
    return StatsAggregationResult(
      name: name,
      count: _count,
      min: _count > 0 ? _min : 0.0,
      max: _count > 0 ? _max : 0.0,
      sum: _sum,
      sumCorrection: _sumCorrection,
      m2: _m2,
      meanOrigin: _origin,
      meanOffset: _meanOffset,
    );
  }
}

/// Statistics aggregation result container.
class StatsAggregationResult extends AggregationResult {
  final int count;
  final double min;
  final double max;
  final double _sumPart;
  final double _sumCorrection;
  final double m2;

  double get sum => _sumPart + _sumCorrection;
  final double? _meanOrigin;
  final double? _meanOffset;

  const StatsAggregationResult({
    required super.name,
    required this.count,
    required this.min,
    required this.max,
    required double sum,
    double sumCorrection = 0.0,
    required this.m2,
    double? meanOrigin,
    double? meanOffset,
  }) : _sumPart = sum,
       _sumCorrection = sumCorrection,
       _meanOrigin = meanOrigin,
       _meanOffset = meanOffset;

  // Existing explicitly constructed results have only a sum and count.
  double get _center => _meanOrigin ?? (count > 0 ? sum / count : 0.0);
  double get _offset => _meanOffset ?? 0.0;

  double get avg => count > 0 ? _center + _offset : 0.0;

  double get variance => count > 1 ? m2 / (count - 1) : 0.0;

  double get stdDeviation => math.sqrt(variance);

  @override
  AggregationResult mergeWith(AggregationResult other) {
    if (other is! StatsAggregationResult) return this;
    if (name != other.name) {
      throw ArgumentError('Cannot merge statistics from different aggregations');
    }
    if (count == 0) return other;
    if (other.count == 0) return this;

    final newCount = count + other.count;
    // Never round either segment's residual away before the merge.
    final (high, low) = _addSum(_sumPart, _sumCorrection, other._sumPart);
    final (newSum, newCorrection) = _addSum(high, low, other._sumCorrection);
    final newMin = math.min(min, other.min);
    final newMax = math.max(max, other.max);

    // Parallel Welford variance merge
    final delta = (other._center - _center) + (other._offset - _offset);
    final rightWeight = other.count / newCount;
    var newOrigin = _center;
    var newOffset = _offset + delta * rightWeight;
    // The displacement can overflow even though a convex combination of
    // two finite segment means remains representable.
    if ((!delta.isFinite || !newOffset.isFinite || !(newOrigin + newOffset).isFinite) &&
        avg.isFinite && other.avg.isFinite) {
      newOrigin = avg * (count / newCount) + other.avg * rightWeight;
      newOffset = 0.0;
    }
    // Form the bounded count weight before the squared displacement.
    // Squaring or multiplying both counts first can overflow a finite
    // second moment, notably when each segment contains one observation.
    final crossWeight = count * rightWeight;
    final crossMoment = (delta * crossWeight) * delta;
    final newM2 = m2 + other.m2 + crossMoment;

    return StatsAggregationResult(
      name: name,
      count: newCount,
      min: newMin,
      max: newMax,
      sum: newSum,
      sumCorrection: newCorrection,
      m2: newM2,
      meanOrigin: newOrigin,
      meanOffset: newOffset,
    );
  }

  @override
  Map<String, dynamic> toJson() => {
        'count': count,
        'min': min,
        'max': max,
        'avg': avg,
        'sum': sum,
        'variance': variance,
        'std_deviation': stdDeviation,
      };
}

/// Streaming percentiles aggregation based on T-Digest sketches.
class PercentilesAggregation extends Aggregation {
  final String field;
  final List<double> percents;

  const PercentilesAggregation({
    required super.name,
    required this.field,
    this.percents = const [1.0, 5.0, 25.0, 50.0, 75.0, 95.0, 99.0],
  });

  @override
  AggregationCollector newCollector(SegmentReader segmentReader) {
    return _PercentilesCollector(
      name: name,
      field: field,
      percents: percents,
      segmentReader: segmentReader,
    );
  }
}

class _PercentilesCollector extends AggregationCollector {
  final String field;
  final List<double> percents;
  final SegmentReader segmentReader;

  final TDigest _tDigest = TDigest();
  dynamic _ndv;
  final ByteData _floatBits = ByteData(8);

  _PercentilesCollector({
    required super.name,
    required this.field,
    required this.percents,
    required this.segmentReader,
  }) {
    _ndv = segmentReader.getNumericDocValues(field);
  }

  @override
  void collect(int docId) {
    if (_ndv == null) return;
    final raw = _ndv.get(docId) as int;
    final double val;
    if (segmentReader.info.schema.fields[field]?.type == FieldType.float64) {
      _floatBits.setInt64(0, raw);
      val = _floatBits.getFloat64(0);
    } else {
      val = raw.toDouble();
    }
    _tDigest.add(val);
  }

  @override
  AggregationResult buildResult() {
    return PercentilesAggregationResult(
      name: name,
      percents: percents,
      tDigest: _tDigest,
    );
  }
}

/// Result of T-Digest percentiles sketch estimation.
class PercentilesAggregationResult extends AggregationResult {
  final List<double> percents;
  final TDigest tDigest;

  const PercentilesAggregationResult({
    required super.name,
    required this.percents,
    required this.tDigest,
  });

  @override
  AggregationResult mergeWith(AggregationResult other) {
    if (other is! PercentilesAggregationResult) return this;
    if (name != other.name || percents.length != other.percents.length) {
      throw ArgumentError('Cannot merge incompatible percentile aggregations');
    }
    for (var i = 0; i < percents.length; i++) {
      if (percents[i] != other.percents[i]) {
        throw ArgumentError('Cannot merge different percentile definitions');
      }
    }

    final mergedDigest = TDigest();
    mergedDigest.merge(tDigest);
    mergedDigest.merge(other.tDigest);

    return PercentilesAggregationResult(
      name: name,
      percents: percents,
      tDigest: mergedDigest,
    );
  }

  @override
  Map<String, dynamic> toJson() {
    final values = <String, double>{};
    final projected = tDigest.quantiles(percents.map((p) => p / 100.0).toList());
    for (var i = 0; i < percents.length; i++) {
      values[percents[i].toString()] = projected[i];
    }
    return {'values': values};
  }
}
