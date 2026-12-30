import 'dart:convert';

import 'completion_suggester.dart';
import 'suggest_models.dart';

const completionQueryByteLimit = 512 * 1024;

Never _invalid(String location) =>
    throw FormatException('Invalid completion request: $location');

Map<String, dynamic> _object(Object? value, Set<String> keys, String location) {
  if (value is! Map<String, dynamic> ||
      value.length != keys.length ||
      !value.keys.every(keys.contains)) {
    _invalid(location);
  }
  return value;
}

int _integer(Object? value, int minimum, int maximum, String location) {
  if (value is! int || value < minimum || value > maximum) {
    _invalid(location);
  }
  return value;
}

bool _boolean(Object? value, String location) {
  if (value is! bool) _invalid(location);
  return value;
}

String _string(Object? value, int maximum, String location) {
  if (value is! String || value.length > maximum) _invalid(location);
  return value;
}

/// Evaluate a bounded, versioned offline request with the native trie.
/// This adapter has no network, file or process access.
Map<String, dynamic> completionQuery(String source) {
  if (utf8.encode(source).length > completionQueryByteLimit) {
    _invalid('request exceeds byte limit');
  }
  final request = _object(
    jsonDecode(source),
    {'version', 'entries', 'query', 'limit', 'fuzzy', 'maxEdits',
      'prefixLength', 'transpositions'},
    'request fields',
  );
  _integer(request['version'], 1, 1, 'version');
  final query = _string(request['query'], 64, 'query');
  final options = CompletionOptions(
    maxResults: _integer(request['limit'], 0, 64, 'limit'),
    fuzzy: _boolean(request['fuzzy'], 'fuzzy'),
    maxEdits: _integer(request['maxEdits'], 0, 4, 'maxEdits'),
    prefixLength: _integer(request['prefixLength'], 0, 64, 'prefixLength'),
    transpositions: _boolean(request['transpositions'], 'transpositions'),
  );
  final entries = request['entries'];
  if (entries is! List || entries.length > 1000) _invalid('entries');
  final suggester = CompletionSuggester();
  for (var index = 0; index < entries.length; index++) {
    final row = _object(entries[index], {'text', 'weight'}, 'entries[$index]');
    final value = _string(row['text'], 128, 'entries[$index].text');
    if (value.trim().isEmpty) _invalid('entries[$index].text');
    final weight = row['weight'];
    if (weight is! num || !weight.isFinite || weight.abs() > 1000000000) {
      _invalid('entries[$index].weight');
    }
    suggester.add(value, weight.toDouble());
  }
  final report = suggester.suggestWithStats(query, options);
  return {
    'version': 1,
    'suggestions': [
      for (final row in report.suggestions)
        {'text': row.text, 'score': row.score, 'distance': row.distance},
    ],
    'stats': {
      'visitedNodes': report.visitedNodes,
      'terminalEntries': report.terminalEntries,
      'distanceRows': report.distanceRows,
      'peakRetained': report.peakRetained,
    },
  };
}
