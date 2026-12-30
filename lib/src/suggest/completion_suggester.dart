import 'dart:math' as math;
import 'suggest_models.dart';

class _Entry {
  final String text;
  final double weight;
  final Map<String, dynamic>? payload;
  _Entry(this.text, this.weight, this.payload);
}

class _TrieNode {
  final Map<int, _TrieNode> children = {};
  final List<_Entry> terminals = [];
  double maxWeight = 0.0;

  void updateMaxWeight(double weight) {
    if (weight > maxWeight) maxWeight = weight;
  }
}

/// Actual operation counts for one completion query, not latency estimates.
class CompletionReport {
  final List<Suggestion> suggestions;
  final int visitedNodes;
  final int terminalEntries;
  final int distanceRows;
  final int peakRetained;

  CompletionReport({
    required List<Suggestion> suggestions,
    required this.visitedNodes,
    required this.terminalEntries,
    required this.distanceRows,
    required this.peakRetained,
  }) : suggestions = List.unmodifiable(suggestions);
}

/// Keeps only the best k rows under the existing score/distance/text order.
class _RankedResults {
  final int limit;
  final List<Suggestion> rows = [];
  int visitedNodes = 0;
  int terminalEntries = 0;
  int distanceRows = 0;
  int peakRetained = 0;

  _RankedResults(this.limit);

  bool cannotBeat(double upperScore) =>
      rows.length == limit && upperScore < rows.last.score;

  void offer(Suggestion value) {
    if (rows.length == limit && value.compareTo(rows.last) >= 0) return;
    var lo = 0;
    var hi = rows.length;
    while (lo < hi) {
      final mid = (lo + hi) ~/ 2;
      if (rows[mid].compareTo(value) <= 0) {
        lo = mid + 1;
      } else {
        hi = mid;
      }
    }
    if (rows.length == limit) rows.removeLast();
    rows.insert(lo, value);
    peakRetained = math.max(peakRetained, rows.length);
  }

  CompletionReport report() => CompletionReport(
        suggestions: rows,
        visitedNodes: visitedNodes,
        terminalEntries: terminalEntries,
        distanceRows: distanceRows,
        peakRetained: peakRetained,
      );
}

/// In-memory completion suggester for prefix autocomplete and fuzzy suggestions.
class CompletionSuggester {
  final _TrieNode _root = _TrieNode();
  int _entryCount = 0;

  int get entryCount => _entryCount;

  /// Inserts a surface form with an associated finite weight and payload.
  void add(String text, double weight, [Map<String, dynamic>? payload]) {
    final clean = text.trim();
    if (clean.isEmpty) return;
    if (!weight.isFinite) throw ArgumentError('Completion weight must be finite.');

    var current = _root;
    current.updateMaxWeight(weight);
    for (var i = 0; i < clean.length; i++) {
      final codeUnit = clean.codeUnitAt(i);
      current = current.children.putIfAbsent(codeUnit, () => _TrieNode());
      current.updateMaxWeight(weight);
    }
    current.terminals.add(_Entry(clean, weight, payload));
    _entryCount++;
  }

  List<Suggestion> suggest(
    String prefix, [
    CompletionOptions options = const CompletionOptions(),
  ]) => suggestWithStats(prefix, options).suggestions.toList();

  /// Bounded ranked traversal with real visit/retention counts.
  CompletionReport suggestWithStats(
    String prefix, [
    CompletionOptions options = const CompletionOptions(),
  ]) {
    if (options.maxResults < 0 || options.maxEdits < 0 || options.prefixLength < 0) {
      throw ArgumentError('Completion controls must be nonnegative.');
    }
    final ranked = _RankedResults(options.maxResults);
    final clean = prefix.trim();
    if (clean.isEmpty || options.maxResults == 0) return ranked.report();

    final fixedLength = options.fuzzy
        ? math.min(options.prefixLength, clean.length)
        : clean.length;
    var node = _root;
    for (var i = 0; i < fixedLength; i++) {
      final next = node.children[clean.codeUnitAt(i)];
      if (next == null) return ranked.report();
      node = next;
    }

    if (!options.fuzzy) {
      _walkSubtree(node, ranked, 0, 0, false);
    } else {
      final suffix = clean.substring(fixedLength);
      final initial = List<int>.generate(suffix.length + 1, (i) => i);
      _fuzzySearchNode(
        node: node,
        suffix: suffix,
        previousRow: initial,
        precedingRow: null,
        previousCode: null,
        maxEdits: options.maxEdits,
        transpositions: options.transpositions,
        bestDistance: null,
        worstDistance: null,
        ranked: ranked,
      );
    }
    return ranked.report();
  }

  void _offerTerminals(_TrieNode node, _RankedResults ranked,
      int best, int worst, bool unique) {
    Suggestion? bestDuplicate;
    for (final entry in node.terminals) {
      ranked.terminalEntries++;
      // Preserve the historical score ordering for negative relevance values:
      // the largest accepted distance has the highest (least negative) score.
      final distance = entry.weight < 0 ? worst : best;
      final row = Suggestion(
        text: entry.text,
        score: entry.weight * (1.0 / (1.0 + distance)),
        payload: entry.payload,
        distance: distance,
      );
      if (!unique) {
        ranked.offer(row);
      } else if (bestDuplicate == null || row.compareTo(bestDuplicate) < 0) {
        bestDuplicate = row;
      }
    }
    if (bestDuplicate != null) ranked.offer(bestDuplicate);
  }

  // Once no descendant can improve the edit row, a previously accepted
  // prefix still qualifies all its descendants. Visit each terminal once.
  void _walkSubtree(_TrieNode root, _RankedResults ranked,
      int best, int worst, bool unique, {bool rootCounted = false}) {
    final stack = <_TrieNode>[root];
    while (stack.isNotEmpty) {
      final node = stack.removeLast();
      if (!rootCounted || !identical(node, root)) ranked.visitedNodes++;
      // Nonnegative scores cannot exceed the maximum raw weight, and zero
      // is a conservative upper bound even if every weight is negative.
      if (ranked.cannotBeat(node.maxWeight)) continue;
      _offerTerminals(node, ranked, best, worst, unique);
      stack.addAll(node.children.values);
    }
  }

  void _fuzzySearchNode({
    required _TrieNode node,
    required String suffix,
    required List<int> previousRow,
    required List<int>? precedingRow,
    required int? previousCode,
    required int maxEdits,
    required bool transpositions,
    required int? bestDistance,
    required int? worstDistance,
    required _RankedResults ranked,
  }) {
    ranked.visitedNodes++;
    if (ranked.cannotBeat(node.maxWeight)) return;
    var best = bestDistance;
    var worst = worstDistance;
    final distance = previousRow.last;
    if (distance <= maxEdits) {
      best = best == null ? distance : math.min(best, distance);
      worst = worst == null ? distance : math.max(worst, distance);
    }
    if (previousRow.reduce((a, b) => math.min(a, b)) > maxEdits) {
      if (best != null) {
        _walkSubtree(node, ranked, best, worst!, true, rootCounted: true);
      }
      return;
    }
    if (best != null) _offerTerminals(node, ranked, best, worst!, true);

    for (final entry in node.children.entries) {
      final charCode = entry.key;
      final child = entry.value;
      if (ranked.cannotBeat(child.maxWeight)) continue;
      final currentRow = List<int>.filled(suffix.length + 1, 0);
      ranked.distanceRows++;
      currentRow[0] = previousRow[0] + 1;
      for (var col = 1; col <= suffix.length; col++) {
        final insertCost = currentRow[col - 1] + 1;
        final deleteCost = previousRow[col] + 1;
        final replaceCost =
            previousRow[col - 1] + (suffix.codeUnitAt(col - 1) == charCode ? 0 : 1);
        var cost = math.min(insertCost, math.min(deleteCost, replaceCost));
        if (transpositions && precedingRow != null && col > 1 &&
            previousCode == suffix.codeUnitAt(col - 1) &&
            charCode == suffix.codeUnitAt(col - 2)) {
          cost = math.min(cost, precedingRow[col - 2] + 1);
        }
        currentRow[col] = cost;
      }
      _fuzzySearchNode(
        node: child,
        suffix: suffix,
        previousRow: currentRow,
        precedingRow: previousRow,
        previousCode: charCode,
        maxEdits: maxEdits,
        transpositions: transpositions,
        bestDistance: best,
        worstDistance: worst,
        ranked: ranked,
      );
    }
  }
}
