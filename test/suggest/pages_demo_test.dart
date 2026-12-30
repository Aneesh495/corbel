import 'dart:convert';

import 'package:corbel/src/suggest/demo_lab.dart';
import 'package:test/test.dart';

void main() {
  final lab = DemoLab();

  Map<String, dynamic> query(String text, String mode, {int limit = 5, int edits = 1, int prefix = 3, bool swaps = true}) =>
      jsonDecode(lab.queryJson(jsonEncode({'query': text, 'mode': mode, 'limit': limit, 'edits': edits, 'prefixLength': prefix, 'transpositions': swaps}))) as Map<String, dynamic>;

  test('native browser adapter calls actual weighted prefix and fuzzy engines', () {
    final exact = query('sea', 'exact', limit: 3)['rows'] as List;
    expect(exact.map((value) => value['text']), ['search engine', 'search algorithm', 'searching']);
    final fuzzy = query('databae', 'fuzzy')['rows'] as List;
    expect(fuzzy.first['text'], 'database index');
    expect(fuzzy.first['distance'], 1);
    expect(query('xyz', 'exact')['rows'], isEmpty);
  });

  test('native fuzzy controls and real bounded traversal counts', () {
    final enabled = query('databsae', 'fuzzy', limit: 2);
    final disabled = query('databsae', 'fuzzy', limit: 2, swaps: false);
    expect((enabled['rows'] as List).map((row) => row['text']), contains('database index'));
    expect((disabled['rows'] as List).map((row) => row['text']), isNot(contains('database index')));
    expect(enabled['work']['peakRetained'], lessThanOrEqualTo(2));
    expect(enabled['work']['terminalEntries'], lessThanOrEqualTo(8));
    expect(query('data', 'fuzzy', prefix: 9)['ok'], false);
    expect(query('data', 'spelling').containsKey('work'), false);
  });

  test('synthetic spelling, compound and fail-closed adapter limits', () {
    expect((query('quikc', 'spelling', edits: 2)['rows'] as List).first['text'], 'quick');
    expect((query('quikc brwon fxo', 'compound', edits: 2)['rows'] as List).first['text'], 'quick brown fox');
    expect(query('', 'compound')['rows'], isEmpty);
    expect(query(List.filled(65, 'a').join(), 'exact')['ok'], false);
    expect(query('data', 'exact', limit: 0)['ok'], false);
  });
}
