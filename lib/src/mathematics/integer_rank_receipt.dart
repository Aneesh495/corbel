import 'dart:convert';

import 'compact_integer_ranks.dart';
import 'integer_multiset.dart';
import 'integer_transport.dart';

/// Canonical portable receipt for a bounded, synthetic finite integer study.
/// All integer labels/masses are decimal text to preserve exactness.
/// Replaying a receipt verifies the supplied finite source and witnesses; it
/// does not attest any external data or real-world event.
class IntegerRankReceipt {
  final IntegerMultiset source;
  final IntegerMultiset target;
  final CompactIntegerRanks compact;
  final IntegerTransport distance;

  IntegerRankReceipt._(this.source, this.target, this.compact, this.distance);

  factory IntegerRankReceipt.create(
      IntegerMultiset source, IntegerMultiset target, BigInt capacity) =>
      IntegerRankReceipt._(source, target,
          CompactIntegerRanks.build(source, capacity),
          IntegerTransport.optimal(source, target));

  static List<List<String>> _runs(IntegerMultiset xs) => xs.runs
      .map((r) => [r.value.toString(), r.count.toString()]).toList();

  String encode() => jsonEncode(<Object>[
        1,
        _runs(source),
        _runs(target),
        compact.capacity.toString(),
        compact.buckets.map((b) => <Object>[
          b.lower.toString(), b.upper.toString(), b.mass.toString(),
          b.firstCount.toString(), b.lastCount.toString(), b.runCount
        ]).toList(),
        distance.pairs.map((p) => [
          p.from.toString(), p.to.toString(), p.count.toString()
        ]).toList(),
        distance.cost.toString(),
      ]);

  static List<Object?> _row(Object? value, int length) {
    if (value is! List<Object?> || value.length != length) {
      throw const FormatException('unexpected receipt row');
    }
    return value;
  }

  static List<Object?> _rows(Object? value, int limit) {
    if (value is! List<Object?> || value.length > limit) {
      throw const FormatException('receipt row budget exceeded');
    }
    return value;
  }

  static BigInt _integer(Object? value) {
    if (value is! String ||
        value.length > 512 ||
        !RegExp(r'^-?(0|[1-9][0-9]*)$').hasMatch(value)) {
      throw const FormatException('invalid decimal integer');
    }
    return BigInt.parse(value);
  }

  static IntegerMultiset _decodeRuns(Object? value) {
    final runs = <IntegerRun>[];
    for (final item in _rows(value, 10000)) {
      final row = _row(item, 2);
      runs.add(IntegerRun(_integer(row[0]), _integer(row[1])));
    }
    return IntegerMultiset.fromRuns(runs);
  }

  /// Limits are for the portable format only, not the in-memory algebra.
  /// Canonical re-encoding excludes alternate whitespace, order, duplicated
  /// labels, leading zeros or ambiguous encodings after semantic replay.
  factory IntegerRankReceipt.decode(String text) {
    if (text.length > 2000000) {
      throw const FormatException('receipt text budget exceeded');
    }
    final Object? decoded = jsonDecode(text);
    final row = _row(decoded, 7);
    if (row[0] != 1) throw const FormatException('unsupported receipt version');
    final source = _decodeRuns(row[1]);
    final target = _decodeRuns(row[2]);
    final capacity = _integer(row[3]);
    final buckets = <IntegerRankBucket>[];
    for (final item in _rows(row[4], 10000)) {
      final b = _row(item, 6);
      final count = b[5];
      if (count is! int || count <= 0 || count > 10000) {
        throw const FormatException('invalid run count');
      }
      buckets.add(IntegerRankBucket(
          _integer(b[0]), _integer(b[1]), _integer(b[2]),
          _integer(b[3]), _integer(b[4]), count));
    }
    final pairs = <IntegerTransportPair>[];
    for (final item in _rows(row[5], 20000)) {
      final p = _row(item, 3);
      pairs.add(IntegerTransportPair(
          _integer(p[0]), _integer(p[1]), _integer(p[2])));
    }
    final compact = CompactIntegerRanks.fromCertificate(source, capacity, buckets);
    final distance = IntegerTransport.fromCertificate(source, target, pairs);
    if (distance.cost != _integer(row[6])) {
      throw const FormatException('incorrect total distance');
    }
    final result = IntegerRankReceipt._(source, target, compact, distance);
    if (result.encode() != text) {
      throw const FormatException('noncanonical receipt');
    }
    return result;
  }
}
