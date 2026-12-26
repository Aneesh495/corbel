import 'integer_multiset.dart';

/// Canonical exact additions and removals between two finite multisets.
class IntegerMultisetDelta {
  final IntegerMultiset added;
  final IntegerMultiset removed;
  const IntegerMultisetDelta(this.added, this.removed);

  factory IntegerMultisetDelta.between(
      IntegerMultiset source, IntegerMultiset target) {
    final add = <IntegerRun>[];
    final remove = <IntegerRun>[];
    var i = 0;
    var j = 0;
    while (i < source.runs.length || j < target.runs.length) {
      if (j == target.runs.length ||
          (i < source.runs.length &&
              source.runs[i].value < target.runs[j].value)) {
        remove.add(source.runs[i++]);
      } else if (i == source.runs.length ||
          target.runs[j].value < source.runs[i].value) {
        add.add(target.runs[j++]);
      } else {
        final a = source.runs[i++];
        final b = target.runs[j++];
        final difference = b.count - a.count;
        if (difference > BigInt.zero) {
          add.add(IntegerRun(a.value, difference));
        } else if (difference < BigInt.zero) {
          remove.add(IntegerRun(a.value, -difference));
        }
      }
    }
    return IntegerMultisetDelta(
        IntegerMultiset.fromRuns(add), IntegerMultiset.fromRuns(remove));
  }

  /// Replays the finite multiset algebra. The delta itself is not an
  /// authentication or assertion about a real-world source.
  IntegerMultiset apply(IntegerMultiset source) =>
      source.subtract(removed).merge(added);
}

/// A monotonically paired run of abstract integer labels, not a physical move.
class IntegerTransportPair {
  final BigInt from;
  final BigInt to;
  final BigInt count;
  const IntegerTransportPair(this.from, this.to, this.count);
}

class IntegerTransport {
  final List<IntegerTransportPair> pairs;
  final BigInt cost;

  IntegerTransport._(this.pairs, this.cost);

  /// Sorted matching is optimal for sum of absolute differences on a line.
  /// Operates on runs, not individual expanded labels.
  factory IntegerTransport.optimal(
      IntegerMultiset source, IntegerMultiset target) {
    if (source.count != target.count) {
      throw ArgumentError('transport requires equal finite mass');
    }
    final pairs = <IntegerTransportPair>[];
    var i = 0;
    var j = 0;
    var a = source.runs.isEmpty ? BigInt.zero : source.runs.first.count;
    var b = target.runs.isEmpty ? BigInt.zero : target.runs.first.count;
    while (i < source.runs.length && j < target.runs.length) {
      final amount = a < b ? a : b;
      pairs.add(IntegerTransportPair(
          source.runs[i].value, target.runs[j].value, amount));
      a -= amount;
      b -= amount;
      if (a == BigInt.zero) {
        i++;
        if (i < source.runs.length) a = source.runs[i].count;
      }
      if (b == BigInt.zero) {
        j++;
        if (j < target.runs.length) b = target.runs[j].count;
      }
    }
    return IntegerTransport.fromCertificate(source, target, pairs);
  }

  /// Independent optimum cost: area under the absolute cumulative mass
  /// imbalance between successive distinct labels.
  /// Each unit crossing a label gap pays that gap, so this is a lower bound;
  /// ordered matching attains it.
  static BigInt cumulativeCost(
      IntegerMultiset source, IntegerMultiset target) {
    if (source.count != target.count) {
      throw ArgumentError('transport requires equal finite mass');
    }
    final delta = IntegerMultisetDelta.between(source, target);
    final coordinates = <BigInt>{
      for (final run in delta.added.runs) run.value,
      for (final run in delta.removed.runs) run.value,
    }.toList()..sort();
    final differences = <BigInt, BigInt>{
      for (final run in delta.removed.runs) run.value: run.count,
      for (final run in delta.added.runs) run.value: -run.count,
    };
    var balance = BigInt.zero;
    var cost = BigInt.zero;
    BigInt? previous;
    for (final value in coordinates) {
      if (previous != null) cost += balance.abs() * (value - previous);
      balance += differences[value]!;
      previous = value;
    }
    if (balance != BigInt.zero) throw StateError('unbalanced finite mass');
    return cost;
  }

  /// Verify both entire marginals and an independent cumulative lower bound.
  /// Reject noncanonical ordering even if an alternative pairing has equal cost.
  factory IntegerTransport.fromCertificate(
      IntegerMultiset source, IntegerMultiset target,
      Iterable<IntegerTransportPair> certificate) {
    if (source.count != target.count) {
      throw ArgumentError('transport requires equal finite mass');
    }
    final pairs = List<IntegerTransportPair>.unmodifiable(certificate);
    final left = <IntegerRun>[];
    final right = <IntegerRun>[];
    var cost = BigInt.zero;
    BigInt? previousFrom;
    BigInt? previousTo;
    for (final pair in pairs) {
      if (pair.count <= BigInt.zero ||
          (previousFrom != null && pair.from < previousFrom) ||
          (previousTo != null && pair.to < previousTo) ||
          (pair.from == previousFrom && pair.to == previousTo)) {
        throw const FormatException('invalid or noncanonical pairing');
      }
      left.add(IntegerRun(pair.from, pair.count));
      right.add(IntegerRun(pair.to, pair.count));
      cost += pair.count * (pair.from - pair.to).abs();
      previousFrom = pair.from;
      previousTo = pair.to;
    }
    // The marginal equality is checked in both directions, even when empty.
    bool same(IntegerMultiset a, IntegerMultiset b) {
      if (a.runs.length != b.runs.length) return false;
      for (var i = 0; i < a.runs.length; i++) {
        if (a.runs[i].value != b.runs[i].value ||
            a.runs[i].count != b.runs[i].count) {
          return false;
        }
      }
      return true;
    }
    if (!same(IntegerMultiset.fromRuns(left), source) ||
        !same(IntegerMultiset.fromRuns(right), target) ||
        cost != cumulativeCost(source, target)) {
      throw const FormatException('invalid finite transport witness');
    }
    return IntegerTransport._(pairs, cost);
  }
}
