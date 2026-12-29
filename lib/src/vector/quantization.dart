import 'dart:typed_data';

/// 8-bit uniform scalar quantizer reducing vector memory footprint by 75%.
class ScalarQuantizer {
  final int dimension;
  final double minVal;
  final double maxVal;
  final double _range;

  ScalarQuantizer({
    required this.dimension,
    required this.minVal,
    required this.maxVal,
  }) : _range = maxVal - minVal {
    if (dimension <= 0) {
      throw ArgumentError.value(dimension, 'dimension', 'Must be positive');
    }
    if (!minVal.isFinite || !maxVal.isFinite || !_range.isFinite ||
        maxVal < minVal) {
      throw ArgumentError('Quantization bounds must define a finite ordered range');
    }
  }

  void _checkDimension(int length) {
    if (length != dimension) {
      throw ArgumentError('Dimension mismatch: expected $dimension, got $length');
    }
  }

  static void _checkFinite(double value) {
    if (!value.isFinite) {
      throw ArgumentError.value(value, 'value', 'Must be finite');
    }
  }

  double _decode(int code) {
    if (_range == 0.0 || code == 0) return minVal;
    if (code == 255) return maxVal;
    return minVal + (code / 255.0) * _range;
  }

  /// Trains a scalar quantizer over a representative training corpus of vectors.
  factory ScalarQuantizer.train(List<Float32List> corpus) {
    if (corpus.isEmpty) {
      throw ArgumentError('Training corpus cannot be empty');
    }
    final dim = corpus[0].length;
    if (dim == 0) {
      throw ArgumentError('Training vectors must have positive dimension');
    }
    var globalMin = corpus[0][0];
    var globalMax = corpus[0][0];

    for (final vec in corpus) {
      if (vec.length != dim) {
        throw ArgumentError('Training vectors must all have dimension $dim');
      }
      for (var i = 0; i < dim; i++) {
        final v = vec[i];
        _checkFinite(v);
        if (v < globalMin) globalMin = v;
        if (v > globalMax) globalMax = v;
      }
    }

    return ScalarQuantizer(
      dimension: dim,
      minVal: globalMin,
      maxVal: globalMax,
    );
  }

  /// Quantizes a 32-bit float vector into 8-bit bytes.
  Uint8List quantize(Float32List vector) {
    _checkDimension(vector.length);
    final bytes = Uint8List(dimension);
    for (var i = 0; i < dimension; i++) {
      final value = vector[i];
      _checkFinite(value);
      if (_range == 0.0 || value <= minVal) {
        bytes[i] = 0;
      } else if (value >= maxVal) {
        bytes[i] = 255;
      } else {
        bytes[i] = (((value - minVal) / _range) * 255.0).round();
      }
    }
    return bytes;
  }

  /// Reconstructs approximate float vector from 8-bit quantized bytes.
  Float32List dequantize(Uint8List bytes) {
    _checkDimension(bytes.length);
    final vector = Float32List(dimension);
    for (var i = 0; i < dimension; i++) {
      vector[i] = _decode(bytes[i]);
    }
    return vector;
  }

  /// High-speed asymmetric squared Euclidean distance between raw float query and quantized vector.
  double asymmetricSquaredDistance(Float32List query, Uint8List quantized) {
    _checkDimension(query.length);
    _checkDimension(quantized.length);
    var sum = 0.0;
    for (var i = 0; i < dimension; i++) {
      _checkFinite(query[i]);
      final recon = _decode(quantized[i]);
      final diff = query[i] - recon;
      sum += diff * diff;
    }
    return sum;
  }
}
