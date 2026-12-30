import 'dart:convert';

import 'completion_suggester.dart';
import 'suggest_models.dart';
import 'symspell.dart';

/// Bounded synthetic vocabulary for the public browser-only lab.
class DemoLab {
  final CompletionSuggester completion = CompletionSuggester();
  final SymSpell spelling = SymSpell(maxDictionaryEditDistance: 2);

  DemoLab() {
    completion.add('search engine', 10, {'kind': 'system'});
    completion.add('search algorithm', 5, {'kind': 'algorithm'});
    completion.add('searching', 2, {'kind': 'term'});
    completion.add('sorting algorithm', 8, {'kind': 'algorithm'});
    completion.add('scalable database', 12, {'kind': 'system'});
    completion.add('distributed systems', 20, {'kind': 'system'});
    completion.add('database index', 15, {'kind': 'system'});
    completion.add('data compression', 10, {'kind': 'algorithm'});
    for (final e in {
      'database': 1000,
      'data': 2000,
      'algorithm': 800,
      'quick': 500,
      'brown': 400,
      'fox': 600,
      'jumps': 300,
    }.entries) {
      spelling.createDictionaryEntry(e.key, e.value);
    }
  }

  String queryJson(String input) {
    try {
      final data = jsonDecode(input);
      if (data is! Map || data['query'] is! String || data['mode'] is! String) {
        throw const FormatException('Invalid query');
      }
      final query = data['query'] as String;
      final mode = data['mode'] as String;
      if (query.length > 64) throw const FormatException('Query exceeds 64 characters');
      if (data['limit'] is! int || data['edits'] is! int) {
        throw const FormatException('Invalid controls');
      }
      final limit = data['limit'] as int;
      final edits = data['edits'] as int;
      if (limit < 1 || limit > 8 || edits < 0 || edits > 2) {
        throw const FormatException('Controls out of range');
      }
      final prefix = data['prefixLength'] ?? 3;
      final swaps = data['transpositions'] ?? true;
      if (prefix is! int || prefix < 0 || prefix > 8 || swaps is! bool) {
        throw const FormatException('Invalid fuzzy controls');
      }
      final List<Suggestion> rows;
      CompletionReport? report;
      switch (mode) {
        case 'exact':
        case 'fuzzy':
          report = completion.suggestWithStats(
            query,
            CompletionOptions(maxResults: limit, fuzzy: mode == 'fuzzy',
                maxEdits: edits, prefixLength: prefix, transpositions: swaps),
          );
          rows = report.suggestions;
          break;
        case 'spelling':
          rows = spelling.lookup(query, verbosity: SuggestVerbosity.all,
              maxEditDistance: edits).take(limit).toList();
          break;
        case 'compound':
          rows = query.trim().isEmpty ? <Suggestion>[] :
              spelling.lookupCompound(query, maxEditDistance: edits).take(limit).toList();
          break;
        default:
          throw const FormatException('Unknown mode');
      }
      return jsonEncode({
        'ok': true,
        'query': query,
        'mode': mode,
        if (mode == 'fuzzy') 'fuzzyControls': {
          'prefixLength': prefix, 'transpositions': swaps,
        },
        if (report != null) 'work': {
          'visitedNodes': report.visitedNodes,
          'terminalEntries': report.terminalEntries,
          'distanceRows': report.distanceRows,
          'peakRetained': report.peakRetained,
        },
        'rows': rows.map((value) => {
          'text': value.text, 'score': value.score, 'distance': value.distance,
          'frequency': value.frequency, 'payload': value.payload,
        }).toList(),
      });
    } on FormatException catch (error) {
      return jsonEncode({'ok': false, 'error': error.message});
    }
  }
}
