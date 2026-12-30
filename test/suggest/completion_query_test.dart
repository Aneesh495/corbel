import 'dart:convert';

import 'package:corbel/src/suggest/query_receipt.dart';
import 'package:test/test.dart';

Map<String, dynamic> request() => {
      'version': 1,
      'entries': [
        {'text': 'abcd', 'weight': 12},
        {'text': 'acbd', 'weight': 9},
        {'text': 'acbde', 'weight': 2},
      ],
      'query': 'acbd',
      'limit': 5,
      'fuzzy': true,
      'maxEdits': 1,
      'prefixLength': 1,
      'transpositions': true,
    };

Map<String, dynamic> evaluate(Map<String, dynamic> value) =>
    completionQuery(jsonEncode(value));

void main() {
  test('returns native ranked rows and explicit zero-distance values', () {
    final receipt = evaluate(request());
    expect(receipt['version'], 1);
    expect(receipt['suggestions'], [
      {'text': 'acbd', 'score': 9.0, 'distance': 0},
      {'text': 'abcd', 'score': 6.0, 'distance': 1},
      {'text': 'acbde', 'score': 2.0, 'distance': 0},
    ]);
    final stats = receipt['stats'] as Map;
    expect(stats['peakRetained'], 3);
    expect(stats['distanceRows'], greaterThan(0));
  });
  test('disabled transpositions and exact prefix are separate controls', () {
    final input = request()..['transpositions'] = false;
    expect((evaluate(input)['suggestions'] as List).map((row) => row['text']),
        ['acbd', 'acbde']);
    input['fuzzy'] = false;
    expect((evaluate(input)['stats'] as Map)['distanceRows'], 0);
  });
  test('empty and zero result requests return no work', () {
    for (final input in [request()..['limit'] = 0, request()..['query'] = ' ']) {
      final receipt = evaluate(input);
      expect(receipt['suggestions'], isEmpty);
      expect((receipt['stats'] as Map).values, everyElement(0));
    }
  });
  test('rejects malformed request fields and limits before emitting rows', () {
    for (final input in [
      request()..['version'] = 2,
      request()..['limit'] = -1,
      request()..['fuzzy'] = 1,
      request()..['maxEdits'] = 5,
      request()..['prefixLength'] = 65,
      request()..['query'] = List.filled(65, 'a').join(),
      request()..['unknown'] = 1,
      request()..remove('entries'),
      request()..['entries'] = [{'text': ' ', 'weight': 1}],
      request()..['entries'] = [{'text': 'a', 'weight': '1'}],
      request()..['entries'] = [{'text': 'a', 'weight': 1000000001}],
      request()..['entries'] = List.filled(1001, {'text': 'x', 'weight': 1}),
    ]) {
      expect(() => evaluate(input), throwsFormatException);
    }
    expect(() => completionQuery('{'), throwsFormatException);
    expect(() => completionQuery(List.filled(completionQueryByteLimit + 1, ' ').join()),
        throwsFormatException);
  });
}
