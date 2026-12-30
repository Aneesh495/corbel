import 'dart:math' as math;
import 'dart:typed_data';

// Exact interpolation in subnormal quanta. The bounded endpoints have
// integer binary64-unit coefficients; decode the represented fraction
// as an integer multiple of 2^-1074, then round the full affine value.
double _subnormalBlend(double a, double b, double fraction) {
  final data = ByteData(8)..setFloat64(0, fraction, Endian.big);
  final high = data.getUint32(0, Endian.big);
  final low = data.getUint32(4, Endian.big);
  final exponent = (high >> 20) & 0x7ff;
  var coefficient = (BigInt.from(high & 0xfffff) << 32) | BigInt.from(low);
  if (exponent != 0) coefficient |= BigInt.one << 52;
  final weight = coefficient << math.max(0, exponent - 1);
  final denominator = BigInt.one << 1074;
  final left = BigInt.from((a / double.minPositive).toInt());
  final right = BigInt.from((b / double.minPositive).toInt());
  final numerator = left * denominator + (right - left) * weight;
  final magnitude = numerator.abs();
  var quotient = magnitude ~/ denominator;
  final remainder = magnitude % denominator;
  final twice = remainder << 1;
  if (twice > denominator || (twice == denominator && quotient.isOdd)) {
    quotient += BigInt.one;
  }
  final result = quotient.toDouble() * double.minPositive;
  return numerator.isNegative ? -result : result;
}

// Interpolate finite endpoints without overflowing the difference when they
// straddle zero. Preserve exact endpoints even if a finite span rounds.
double _blend(double a, double b, double fraction) {
  if (fraction == 0.0) return a;
  if (fraction == 1.0) return b;
  const minNormal = 2.2250738585072014e-308;
  if (a.abs() <= minNormal && b.abs() <= minNormal &&
      fraction >= 0.0 && fraction <= 1.0) {
    return _subnormalBlend(a, b, fraction);
  }
  if (fraction == 0.5 && a.isFinite && b.isFinite) {
    // Round the full midpoint rather than a subnormal half-increment.
    final sum = a + b;
    return sum.isFinite ? sum * 0.5 : a * 0.5 + b * 0.5;
  }
  if ((a < 0 && b > 0) || (a > 0 && b < 0)) {
    return (1.0 - fraction) * a + fraction * b;
  }
  return a + fraction * (b - a);
}

// A tiny represented weight ratio may underflow although its contribution
// to an extreme finite endpoint remains representable. Multiply by the
// smaller weight first when possible; otherwise divide the endpoint first.
double _weightedTerm(double x, double w, double total) {
  final product = x * w;
  return product.isFinite && product != 0.0
      ? product / total
      : (x / total) * w;
}

/// Single centroid in a T-Digest cluster holding mean value and cumulative weight.
class Centroid implements Comparable<Centroid> {
  double mean;
  double weight;

  Centroid(this.mean, this.weight);

  void add(double x, double w) {
    final previousWeight = weight;
    weight += w;
    const minNormal = 2.2250738585072014e-308;
    if (mean.isFinite && x.isFinite && weight.isFinite &&
        previousWeight > 0.0 && w > 0.0) {
      // Use the dominant endpoint as the base. Do not form the
      // subnormal fraction before applying it to the finite value.
      if (w <= previousWeight && w / weight < minNormal) {
        mean += _weightedTerm(x, w, weight) - _weightedTerm(mean, w, weight);
        return;
      }
      if (previousWeight < w && previousWeight / weight < minNormal) {
        mean = x + (_weightedTerm(mean, previousWeight, weight) -
            _weightedTerm(x, previousWeight, weight));
        return;
      }
    }
    mean = _blend(mean, x, w / weight);
  }

  @override
  int compareTo(Centroid other) => mean.compareTo(other.mean);
}

/// T-Digest data structure for highly accurate online streaming quantile estimation.
/// Reference: Ted Dunning, Otmar Ertl, "Computing Extremely Accurate Quantiles Using t-Digests", 2019.
class TDigest {
  /// Compression parameter controlling accuracy versus memory overhead.
  final double delta;

  final List<Centroid> _centroids = [];
  double _totalWeight = 0.0;
  double _min = double.infinity;
  double _max = -double.infinity;

  TDigest({this.delta = 100.0}) {
    if (!delta.isFinite || delta <= 0.0) {
      throw ArgumentError.value(delta, 'delta', 'must be finite and positive');
    }
  }

  /// Total count/weight of observations added.
  double get totalWeight => _totalWeight;

  /// Minimum value observed.
  double get min => _min;

  /// Maximum value observed.
  double get max => _max;

  /// Number of centroids currently stored.
  int get centroidCount => _centroids.length;

  /// Adds an observation [x] with optional weight [w].
  void add(double x, [double w = 1.0]) {
    if (!w.isFinite || w < 0.0) {
      throw ArgumentError.value(w, 'weight', 'must be finite and nonnegative');
    }
    // Zero mass is not an observation and must not change the support.
    if (x.isNaN || w == 0.0) return;
    final nextWeight = _totalWeight + w;
    if (!nextWeight.isFinite) throw ArgumentError('Total weight overflow');
    if (x < _min) _min = x;
    if (x > _max) _max = x;

    _centroids.add(Centroid(x, w));
    _totalWeight = nextWeight;

    if (_centroids.length > delta * 10) {
      compress();
    }
  }

  /// Merges another T-Digest into this one.
  void merge(TDigest other) {
    if (other._centroids.isEmpty) return;
    final nextWeight = _totalWeight + other._totalWeight;
    if (!nextWeight.isFinite) throw ArgumentError('Total weight overflow');
    if (other._min < _min) _min = other._min;
    if (other._max > _max) _max = other._max;

    // Compression mutates centroid objects, so a merge must own snapshots.
    final incoming = other._centroids
        .map((c) => Centroid(c.mean, c.weight))
        .toList(growable: false);
    _centroids.addAll(incoming);
    _totalWeight = nextWeight;
    compress();
  }

  /// Compresses centroids by merging adjacent clusters within size thresholds.
  void compress() {
    if (_centroids.length <= 1) return;

    _centroids.sort();
    final merged = <Centroid>[_centroids.first];
    var weightSoFar = _centroids.first.weight;

    for (var i = 1; i < _centroids.length; i++) {
      final curr = _centroids[i];
      final last = merged.last;

      final q = weightSoFar / _totalWeight;
      // Scale function limit k1: clusters near tails (q ~ 0 or 1) have small maximum sizes
      // The dimensionless factor is at most one; scale before division
      // so finite total mass does not overflow at the factor of four.
      final maxSize = _totalWeight * (4.0 * q * (1.0 - q)) / delta;
      final proposedWeight = last.weight + curr.weight;

      if (proposedWeight <= math.max(1.0, maxSize)) {
        last.add(curr.mean, curr.weight);
      } else {
        merged.add(curr);
      }
      weightSoFar += curr.weight;
    }

    _centroids
      ..clear()
      ..addAll(merged);
  }

  /// Computes the value at the given percentile fraction [q] (between 0.0 and 1.0).
  double quantile(double q) {
    if (_centroids.isEmpty || q.isNaN) return double.nan;
    if (q <= 0.0) return _min;
    if (q >= 1.0) return _max;

    compress();

    // Interpolate between centroid centers, not their bin boundaries.
    final target = q * _totalWeight;
    var previousCenter = 0.0;
    var previousMean = _min;
    var cumulative = 0.0;
    for (final c in _centroids) {
      final center = cumulative + c.weight / 2.0;
      if (target <= center && center > previousCenter) {
        final frac = (target - previousCenter) / (center - previousCenter);
        return _blend(previousMean, c.mean, frac);
      }
      previousCenter = center;
      previousMean = c.mean;
      cumulative += c.weight;
    }
    final span = _totalWeight - previousCenter;
    if (span <= 0.0) return _max;
    final frac = ((target - previousCenter) / span).clamp(0.0, 1.0).toDouble();
    return _blend(previousMean, _max, frac);
  }

  /// Evaluate a requested set against one frozen compression of the current
  /// sketch. Query order and duplicates cannot change the underlying digest.
  /// A single sorted target sweep shares centroid traversal.
  List<double> quantiles(List<double> probabilities) {
    final result = List<double>.filled(probabilities.length, double.nan);
    if (_centroids.isEmpty) return result;
    final pending = <int>[];
    for (var i = 0; i < probabilities.length; i++) {
      final q = probabilities[i];
      if (q.isNaN) continue;
      if (q <= 0) {
        result[i] = _min;
      } else if (q >= 1) {
        result[i] = _max;
      } else {
        pending.add(i);
      }
    }
    if (pending.isEmpty) return result;
    final frozen = TDigest(delta: delta);
    frozen._totalWeight = _totalWeight;
    frozen._min = _min;
    frozen._max = _max;
    frozen._centroids.addAll(_centroids.map((c) => Centroid(c.mean, c.weight)));
    frozen.compress();
    pending.sort((a, b) => probabilities[a].compareTo(probabilities[b]));
    var index = 0;
    var previousCenter = 0.0;
    var previousMean = _min;
    var cumulative = 0.0;
    for (final c in frozen._centroids) {
      final center = cumulative + c.weight / 2.0;
      if (center > previousCenter) {
        while (index < pending.length) {
          final i = pending[index];
          final target = probabilities[i] * _totalWeight;
          if (target > center) break;
          result[i] = _blend(previousMean, c.mean,
              (target - previousCenter) / (center - previousCenter));
          index++;
        }
      }
      previousCenter = center;
      previousMean = c.mean;
      cumulative += c.weight;
      if (index == pending.length) break;
    }
    final span = _totalWeight - previousCenter;
    while (index < pending.length) {
      final i = pending[index++];
      final target = probabilities[i] * _totalWeight;
      result[i] = span <= 0.0 ? _max : _blend(previousMean, _max,
          ((target - previousCenter) / span).clamp(0.0, 1.0).toDouble());
    }
    return result;
  }
}
