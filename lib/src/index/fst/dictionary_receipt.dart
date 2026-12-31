import 'dart:convert';
import '../../storage/index_input.dart';
import '../../storage/index_output.dart';
import 'fst.dart';

const dictionaryRequestLimit = 256 * 1024;
const _termLimit = 24000;
const _entriesLimit = 256;
const _queriesLimit = 16;
const _totalTermBytes = 112000;

Never _invalid() => throw const FormatException('Invalid dictionary request');

String _term(Object? value) {
  if (value is! String) _invalid();
  final bytes = utf8.encode(value);
  if (bytes.length > _termLimit || utf8.decode(bytes) != value) _invalid();
  return value;
}

List<dynamic> _list(Object? value, int limit) {
  if (value is! List<dynamic> || value.length > limit) _invalid();
  return value;
}

bool _sameBytes(List<int> a, List<int> b) {
  if (a.length != b.length) return false;
  for (var i = 0; i < a.length; i++) {
    if (a[i] != b[i]) return false;
  }
  return true;
}

Map<String, Object?> dictionaryReceipt(String request) {
  if (utf8.encode(request).length > dictionaryRequestLimit) _invalid();
  final json = jsonDecode(request);
  if (json is! Map<String, dynamic> || json.length != 5 ||
      json['version'] != 1 || json['version'] is! int ||
      !json.containsKey('entries') || !json.containsKey('lookups') ||
      !json.containsKey('prefixes') || !json.containsKey('fuzzy')) {
    _invalid();
  }
  final entries = <MapEntry<String, int>>[];
  final seen = <String>{};
  var termBytes = 0;
  for (final entry in _list(json['entries'], _entriesLimit)) {
    if (entry is! Map<String, dynamic> || entry.length != 2 ||
        !entry.containsKey('term') || !entry.containsKey('weight')) {
      _invalid();
    }
    final term = _term(entry['term']);
    final weight = entry['weight'];
    if (weight is! int || weight < 0 || !seen.add(term)) _invalid();
    termBytes += utf8.encode(term).length;
    if (termBytes > _totalTermBytes) _invalid();
    entries.add(MapEntry(term, weight));
  }
  final lookups = _list(json['lookups'], _queriesLimit).map(_term).toList();
  final prefixes = _list(json['prefixes'], _queriesLimit).map(_term).toList();
  final fuzzy = <({String term, int edits})>[];
  for (final query in _list(json['fuzzy'], _queriesLimit)) {
    if (query is! Map<String, dynamic> || query.length != 2 ||
        !query.containsKey('term') || !query.containsKey('edits')) {
      _invalid();
    }
    final edits = query['edits'];
    if (edits is! int || edits < 0 || edits > 2) _invalid();
    fuzzy.add((term: _term(query['term']), edits: edits));
  }

  final original = Fst.fromSortedTerms(entries);
  final out = RAMIndexOutput();
  original.serialize(out);
  final bytes = out.toByteArray();
  final input = RAMIndexInput(bytes);
  final restored = Fst.deserialize(input);
  if (input.remaining != 0) throw StateError('Dictionary trailing bytes');
  final again = RAMIndexOutput();
  restored.serialize(again);
  if (!_sameBytes(bytes, again.toByteArray())) {
    throw StateError('Dictionary wire roundtrip differs');
  }
  for (final entry in entries) {
    if (restored.getString(entry.key) != entry.value) {
      throw StateError('Dictionary weight roundtrip differs');
    }
  }
  Map<String, Object?> row(MapEntry<String, int> e) =>
      {'term': e.key, 'weight': e.value};
  return {
    'version': 1, 'entries': entries.length, 'recordBytes': bytes.length,
    'recordBase64': base64Encode(bytes),
    'lookups': [for (final q in lookups) {'term': q, 'weight': restored.getString(q)}],
    'prefixes': [for (final q in prefixes)
      {'prefix': q, 'matches': restored.prefixSearch(q).map(row).toList()}],
    'fuzzy': [for (final q in fuzzy) {'term': q.term, 'edits': q.edits,
      'matches': [for (final match in restored.fuzzySearchWithDistances(q.term, q.edits))
        {'term': match.term, 'weight': match.output,
         'distance': match.distance, 'scalarLength': match.scalarLength}]}],
  };
}
