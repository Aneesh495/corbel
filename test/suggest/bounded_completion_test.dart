import 'dart:math' as math;

import 'package:corbel/corbel.dart';
import 'package:test/test.dart';

// Independent full matrix for one fixed suffix prefix, rather than sharing
// rows of the actual trie or calling the engine's spelling helper.
int literalDistance(String a, String b, bool transpositions) {
  final table = List.generate(a.length + 1,
      (_) => List<int>.filled(b.length + 1, 0));
  for (var i = 0; i <= a.length; i++) {
    table[i][0] = i;
  }
  for (var j = 0; j <= b.length; j++) {
    table[0][j] = j;
  }
  for (var i = 1; i <= a.length; i++) {
    for (var j = 1; j <= b.length; j++) {
      final equal = a[i - 1] == b[j - 1];
      table[i][j] = math.min(
        table[i - 1][j] + 1,
        math.min(table[i][j - 1] + 1, table[i - 1][j - 1] + (equal ? 0 : 1)),
      );
      if (transpositions && i > 1 && j > 1 &&
          a[i - 1] == b[j - 2] && a[i - 2] == b[j - 1]) {
        table[i][j] = math.min(table[i][j], table[i - 2][j - 2] + 1);
      }
    }
  }
  return table.last.last;
}

List<String> words(int length) {
  if (length == 0) return [''];
  return [for (final prefix in words(length - 1))
    for (final c in ['a', 'b', 'c']) '$prefix$c'];
}

List<Suggestion> literalCompletion(Map<String, double> entries, String query,
    CompletionOptions options) {
  final fixed = math.min(options.prefixLength, query.length);
  final prefix = query.substring(0, fixed);
  final suffix = query.substring(fixed);
  final result = <Suggestion>[];
  for (final entry in entries.entries) {
    if (!entry.key.startsWith(prefix)) continue;
    final matching = <int>[];
    for (var stop = fixed; stop <= entry.key.length; stop++) {
      final distance = literalDistance(suffix,
          entry.key.substring(fixed, stop), options.transpositions);
      if (distance <= options.maxEdits) matching.add(distance);
    }
    if (matching.isEmpty) continue;
    matching.sort();
    final distance = entry.value < 0 ? matching.last : matching.first;
    result.add(Suggestion(text: entry.key, distance: distance,
        score: entry.value * (1.0 / (1.0 + distance))));
  }
  result.sort();
  return result.take(options.maxResults).toList();
}

List<List<Object>> rows(List<Suggestion> values) =>
    values.map((s) => <Object>[s.text, s.distance, s.score]).toList();

void main() {
  test('bounded fuzzy traversal agrees with independent full prefix enumeration', () {
    final vocabulary = [for (var length = 1; length <= 4; length++) ...words(length)];
    final entries = <String, double>{
      for (var i = 0; i < vocabulary.length; i++)
        vocabulary[i]: (i % 13 - 2).toDouble(),
    };
    final suggester = CompletionSuggester();
    for (final e in entries.entries) {
      suggester.add(e.key, e.value);
    }
    var cases = 0;
    for (final q in [...words(2), ...words(3), 'acbd', 'zz']) {
      for (final prefix in [0, 1, 2]) {
        for (final edits in [0, 1, 2]) {
          for (final swaps in [false, true]) {
            final options = CompletionOptions(maxResults: 5, fuzzy: true,
                prefixLength: prefix, maxEdits: edits, transpositions: swaps);
            final result = suggester.suggestWithStats(q, options);
            expect(rows(result.suggestions),
                rows(literalCompletion(entries, q, options)),
                reason: '$q / $prefix / $edits / $swaps');
            expect(result.peakRetained, lessThanOrEqualTo(5));
            expect(result.terminalEntries, lessThanOrEqualTo(entries.length));
            cases++;
          }
        }
      }
    }
    expect(cases, 684);
  });

  test('exact traversal retains at most k and ranks equal scores deterministically', () {
    final suggester = CompletionSuggester();
    for (final text in words(6).reversed) {
      suggester.add('a$text', 10.0);
    }
    final result = suggester.suggestWithStats('a', const CompletionOptions(maxResults: 3));
    expect(result.suggestions.map((s) => s.text), ['aaaaaaa', 'aaaaaab', 'aaaaaac']);
    expect(result.peakRetained, 3);
    expect(result.terminalEntries, lessThanOrEqualTo(729));
    expect(result.distanceRows, 0);
  });

  test('duplicate surfaces keep best fuzzy payload and inspect each record once', () {
    final suggester = CompletionSuggester();
    suggester.add('abca', 1.0, {'id': 'low'});
    suggester.add('abca', 10.0, {'id': 'high'});
    suggester.add('abcb', 2.0);
    final result = suggester.suggestWithStats('abc',
        const CompletionOptions(fuzzy: true, prefixLength: 0, maxEdits: 2));
    expect(result.suggestions.map((s) => s.text), ['abca', 'abcb']);
    expect(result.suggestions.first.payload, {'id': 'high'});
    expect(result.terminalEntries, 3);
    expect(result.peakRetained, 2);
    expect(() => suggester.add('bad', double.nan), throwsArgumentError);
    expect(() => suggester.add('bad', double.infinity), throwsArgumentError);
  });
}
