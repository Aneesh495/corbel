import 'package:corbel/src/index/fst/fst.dart';
import 'package:corbel/src/index/fst/fst_builder.dart';
import 'package:corbel/src/utils/bytes_ref.dart';
import 'dart:typed_data';
import 'package:corbel/src/storage/directory.dart';
import 'package:corbel/src/storage/index_input.dart';
import 'package:corbel/src/storage/index_output.dart';
import 'package:test/test.dart';

void main() {
  group('Finite State Transducer (FST) Tests', () {

    test('weighted prefix extension preserves every exact output', () {
      final entries = [
        const MapEntry('', 7),
        const MapEntry('aa', 10),
        const MapEntry('ab', 20),
        const MapEntry('aba', 10),
        const MapEntry('abb', 1),
        const MapEntry('abc', 35),
      ];
      final fst = Fst.fromSortedTerms(entries);
      for (final entry in entries) {
        expect(fst.getString(entry.key), entry.value, reason: entry.key);
      }
      expect(Map.fromEntries(fst.prefixSearch('ab')),
          Map.fromEntries(entries.where((e) => e.key.startsWith('ab'))));
    });

    test('builder rejects duplicate empty keys and negative weights before mutation', () {
      final builder = FstBuilder();
      builder.add(BytesRef.empty, 7);
      expect(() => builder.add(BytesRef.empty, 11), throwsArgumentError);
      expect(() => builder.add(BytesRef.fromString('a'), -1), throwsArgumentError);
      builder.add(BytesRef.fromString('a'), 4);
      final root = builder.finish();
      expect(Fst(root).getString(''), 7);
      expect(Fst(root).getString('a'), 4);
      expect(identical(builder.finish(), root), isTrue);
      expect(() => builder.add(BytesRef.fromString('b'), 3), throwsStateError);
      expect(Fst(root).getString('b'), isNull);
    });


    test('finite weighted dictionaries match independent literal maps', () {
      const keys = ['', 'a', 'aa', 'ab', 'aba'];
      const weights = [0, 2, 17];
      var dictionaries = 0;
      for (var ordinal = 0; ordinal < 243; ordinal++) {
        var code = ordinal;
        final entries = <MapEntry<String, int>>[];
        for (final key in keys) {
          entries.add(MapEntry(key, weights[code % weights.length]));
          code ~/= weights.length;
        }
        final direct = Map<String, int>.fromEntries(entries);
        final fst = Fst.fromSortedTerms(entries.reversed.toList());
        for (final key in keys) {
          expect(fst.getString(key), direct[key], reason: '$ordinal:$key');
        }
        for (final prefix in ['', 'a', 'ab', 'aba', 'z']) {
          final expected = Map.fromEntries(entries.where((e) => e.key.startsWith(prefix)));
          expect(Map.fromEntries(fst.prefixSearch(prefix)), expected);
        }
        final dir = RAMDirectory();
        final out = dir.createOutput('weights.fst');
        fst.serialize(out);
        out.close();
        final inp = dir.openInput('weights.fst');
        final reloaded = Fst.deserialize(inp);
        inp.close();
        expect(Map.fromEntries(reloaded.prefixSearch('')), direct);
        dictionaries++;
      }
      expect(dictionaries, 243);
    });

    test('exact lookups across shared prefixes and suffixes', () {
      final terms = [
        const MapEntry('cat', 10),
        const MapEntry('cats', 20),
        const MapEntry('dog', 30),
        const MapEntry('dogs', 40),
        const MapEntry('stop', 50),
        const MapEntry('tap', 60),
        const MapEntry('taps', 70),
        const MapEntry('top', 80),
      ];

      final fst = Fst.fromSortedTerms(terms);

      for (final entry in terms) {
        expect(fst.getString(entry.key), equals(entry.value),
            reason: 'Failed lookup for ${entry.key}');
      }

      // Non-existent terms return null
      expect(fst.getString('ca'), isNull);
      expect(fst.getString('category'), isNull);
      expect(fst.getString('wolf'), isNull);
      expect(fst.getString('to'), isNull);
    });

    test('prefix search returns all matching descendants', () {
      final terms = [
        const MapEntry('database', 1),
        const MapEntry('datagram', 2),
        const MapEntry('dataset', 3),
        const MapEntry('date', 4),
        const MapEntry('document', 5),
      ];

      final fst = Fst.fromSortedTerms(terms);
      final matches = fst.prefixSearch('data');

      expect(matches.map((m) => m.key).toList(),
          equals(['database', 'datagram', 'dataset']));
      expect(matches.map((m) => m.value).toList(), equals([1, 2, 3]));

      final emptyMatches = fst.prefixSearch('query');
      expect(emptyMatches, isEmpty);
    });

    test('fuzzy search with Levenshtein edit distance', () {
      final terms = [
        const MapEntry('corbel', 100),
        const MapEntry('core', 200),
        const MapEntry('cortex', 300),
        const MapEntry('sorbel', 400),
      ];

      final fst = Fst.fromSortedTerms(terms);

      // Distance 1 search for 'corbel'
      final d1Matches = fst.fuzzySearch('corbel', 1);
      final d1Keys = d1Matches.map((m) => m.key).toList();
      expect(d1Keys, contains('corbel'));
      expect(d1Keys, contains('sorbel')); // substitution s -> c

      // Distance 2 search for 'corbel'
      final d2Matches = fst.fuzzySearch('corbel', 2);
      final d2Keys = d2Matches.map((m) => m.key).toList();
      expect(d2Keys, containsAll(['corbel', 'sorbel', 'core']));
    });

    test('FST fuzzy traversal agrees with literal Unicode scalar edit oracle', () {
      final alphabet = ['a', 'é', '中', '😀'];
      final words = <String>[''];
      var level = <String>[''];
      for (var length = 1; length <= 3; length++) {
        level = [for (final prefix in level) for (final c in alphabet) '$prefix$c'];
        words.addAll(level);
      }
      final terms = [for (var i = 1; i < words.length; i++) MapEntry(words[i], i)];
      final fst = Fst.fromSortedTerms(terms);
      int distance(String a, String b) {
        final x = a.runes.toList(), y = b.runes.toList();
        final matrix = List.generate(x.length + 1,
            (i) => List<int>.filled(y.length + 1, 0));
        for (var i = 0; i <= x.length; i++) { matrix[i][0] = i; }
        for (var j = 0; j <= y.length; j++) { matrix[0][j] = j; }
        for (var i = 1; i <= x.length; i++) {
          for (var j = 1; j <= y.length; j++) {
            final options = [
              matrix[i - 1][j] + 1, matrix[i][j - 1] + 1,
              matrix[i - 1][j - 1] + (x[i - 1] == y[j - 1] ? 0 : 1)
            ]..sort();
            matrix[i][j] = options.first;
          }
        }
        return matrix.last.last;
      }
      for (final target in words) {
        for (var k = 0; k <= 2; k++) {
          final expected = Map.fromEntries(terms.where((e) => distance(e.key, target) <= k));
          final matches = fst.fuzzySearchWithDistances(target, k);
          final actual = Map.fromEntries(matches.map((m) => MapEntry(m.term, m.output)));
          expect(actual, expected, reason: 'Unicode target $target, threshold $k');
          final ordered = expected.keys.toList()..sort((a,b) =>
              BytesRef.fromString(a).compareTo(BytesRef.fromString(b)));
          expect(matches.map((m) => m.term).toList(), ordered);
          for (final match in matches) {
            expect(match.distance, distance(match.term,target));
            expect(match.scalarLength, match.term.runes.length);
          }
        }
      }
      final long = List.filled(256, 'a').join();
      final altered = '${long.substring(0, 140)}b${long.substring(141)}';
      final longFst = Fst.fromSortedTerms([MapEntry(long, 1), MapEntry(altered, 2)]);
      expect(longFst.fuzzySearch(long, 1).map((x) => x.key), containsAll([long, altered]));
    });


    // Tiny local format controls: reject each independently so one early
    // failure does not hide the remaining structural cases.
    final invalidRecords = <String, List<int>>{
      'zero states': [0],
      'invalid marker': [1, 2, 0, 0],
      'nonfinal weight': [1, 0, 1, 0],
      'self-cycle': [1, 0, 0, 1, 97, 0, 0],
      'duplicate labels': [2, 0, 0, 2, 97, 0, 1, 97, 1, 1, 1, 0, 0],
      'unordered labels': [2, 0, 0, 2, 98, 0, 1, 97, 0, 1, 1, 0, 0],
      'invalid target': [2, 0, 0, 1, 97, 0, 2, 1, 0, 0],
      'unreachable state': [2, 1, 0, 0, 1, 0, 0],
      'truncated record': [1, 0, 0, 1, 97, 0],
      'noncanonical count': [0x81, 0, 1, 0, 0],
      'impossible count': [3, 1, 0, 0],
    };
    for (final entry in invalidRecords.entries) {
      test('persisted dictionary rejects ${entry.key}', () {
        final input = RAMIndexInput(Uint8List.fromList(entry.value));
        expect(() => Fst.deserialize(input), throwsFormatException);
      });
    }

    test('persisted dictionary rejects nonrepresentable accumulated weights', () {
      final out = RAMIndexOutput();
      out.writeVInt(2);
      out.writeByte(0);
      out.writeVLong(0);
      out.writeVInt(1);
      out.writeByte(97);
      out.writeVLong(int.parse('9223372036854775807'));
      out.writeVInt(1);
      out.writeByte(1);
      out.writeVLong(1);
      out.writeVInt(0);
      final input = RAMIndexInput(out.toByteArray());
      expect(() => Fst.deserialize(input), throwsFormatException);
      out.close();
    });

    test('shared successor remains valid and reading preserves the next record', () {
      const bytes = [2, 0, 0, 2, 97, 3, 1, 98, 4, 1, 1, 0, 0];
      final input = RAMIndexInput(Uint8List.fromList([...bytes, 42]));
      final fst = Fst.deserialize(input);
      expect(input.readByte(), 42);
      expect(fst.getString('a'), 3);
      expect(fst.getString('b'), 4);
      expect(identical(fst.root.arcs.first.target, fst.root.arcs.last.target), isTrue);
      final output = RAMIndexOutput();
      fst.serialize(output);
      expect(output.toByteArray(), bytes);
      output.close();
    });


    group('deep dictionary traversal', () {
      final long = List.filled(20000, 'a').join();
      Fst dictionary() => Fst.fromSortedTerms([
        MapEntry(long, 71),
        MapEntry('${long}b', 3),
        const MapEntry('z', 9),
      ]);

      test('serializes a long valid path without using the call stack', () {
        final fst = dictionary();
        final output = RAMIndexOutput();
        fst.serialize(output);
        final restored = Fst.deserialize(RAMIndexInput(output.toByteArray()));
        expect(restored.getString(long), 71);
        expect(restored.getString('${long}b'), 3);
        expect(restored.getString('z'), 9);
        final again = RAMIndexOutput();
        restored.serialize(again);
        expect(again.toByteArray(), output.toByteArray());
      });

      test('enumerates a long valid prefix and predicate in lexical order', () {
        final fst = dictionary();
        expect(fst.prefixSearch('').map((e) => e.key).toList(), [long, '${long}b', 'z']);
        expect(fst.prefixSearch(long).map((e) => e.value).toList(), [71, 3]);
        expect(fst.searchMatching((term) => term.startsWith('a')).map((e) => e.value).toList(), [71, 3]);
      });
    });

    test('fuzzy traversal handles deep Unicode paths and exact edit distances', () {
      final prefix = List.filled(20000, 'a').join();
      final target = '$prefix\u00e9中😀z';
      final variants = <String, int>{
        target: 0,
        '$prefix\u00e9中😀x': 1,
        '$prefix\u00e9中😀zz': 1,
        '$prefix\u00e9中😀': 1,
        '$prefix\u00e9中😁z': 1,
      };
      final entries = <MapEntry<String, int>>[];
      var weight = 13;
      for (final term in variants.keys) {
        entries.add(MapEntry(term, weight++));
      }
      entries.add(MapEntry('${prefix}o中😁x', 99));
      final fst = Fst.fromSortedTerms(entries);
      final actual = fst.fuzzySearchWithDistances(target, 1);
      expect(Map.fromEntries(actual.map((m) => MapEntry(m.term, m.distance))), variants);
      expect(Map.fromEntries(actual.map((m) => MapEntry(m.term, m.output))),
          Map.fromEntries(entries.where((e) => variants.containsKey(e.key))));
      for (final match in actual) {
        expect(match.scalarLength, match.term.runes.length);
      }
      final out = RAMIndexOutput();
      fst.serialize(out);
      final restored = Fst.deserialize(RAMIndexInput(out.toByteArray()));
      expect(restored.fuzzySearchWithDistances(target, 1), actual);
      expect(restored.fuzzySearchWithDistances(target, 0).single.term, target);
    });

    test('FST serialization and deserialization round-trip', () {
      final terms = [
        const MapEntry('boolean', 11),
        const MapEntry('btree', 22),
        const MapEntry('inverted', 33),
        const MapEntry('index', 44),
        const MapEntry('vector', 55),
      ];

      final originalFst = Fst.fromSortedTerms(terms);

      final dir = RAMDirectory();
      final out = dir.createOutput('terms.fst');
      originalFst.serialize(out);
      out.close();

      final inp = dir.openInput('terms.fst');
      final restoredFst = Fst.deserialize(inp);
      inp.close();

      for (final entry in terms) {
        expect(restoredFst.getString(entry.key), equals(entry.value));
      }
      expect(restoredFst.getString('missing'), isNull);
    });
  });
}
