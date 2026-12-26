import 'dart:io';

import 'package:corbel/src/mathematics/integer_multiset.dart';
import 'package:corbel/src/mathematics/integer_rank_receipt.dart';
import 'package:test/test.dart';

BigInt z(int n) => BigInt.from(n);
IntegerMultiset ms(List<int> xs) =>
    IntegerMultiset.fromRuns(xs.map((x) => IntegerRun(z(x), BigInt.one)));

void main() {
  test('canonical receipt binds exact finite source and witnesses through replay', () {
    final a = ms([0, 0, 2, 3, 4]);
    final b = ms([-1, 1, 1, 3, 5]);
    final text = IntegerRankReceipt.create(a, b, z(3)).encode();
    expect(IntegerRankReceipt.create(ms([4, 3, 2, 0, 0]), b, z(3)).encode(), text);
    final replay = IntegerRankReceipt.decode(text);
    expect(replay.encode(), text);
    expect(replay.source.count, z(5));
    expect(replay.distance.cost, z(4));
    expect(() => IntegerRankReceipt.decode('$text '), throwsFormatException);
    expect(() => IntegerRankReceipt.decode(text.substring(0, text.length-1)),
        throwsFormatException);
    final wrongCost = '${text.substring(0, text.length - 3)}9"]';
    expect(() => IntegerRankReceipt.decode(wrongCost), throwsFormatException);
    expect(() => IntegerRankReceipt.decode(text.replaceFirst('["0","2"]', '["0","1"]')),
        throwsA(isA<Exception>()));
  });

  test('huge exact decimal strings round trip and empty receipt verifies', () {
    final huge = BigInt.one << 150;
    final a = IntegerMultiset.fromRuns([IntegerRun(huge, huge)]);
    final b = IntegerMultiset.fromRuns([IntegerRun(-huge, huge)]);
    final text = IntegerRankReceipt.create(a, b, z(1)).encode();
    expect(IntegerRankReceipt.decode(text).distance.cost, z(2) * huge * huge);
    final empty = IntegerRankReceipt.create(ms([]), ms([]), z(1)).encode();
    expect(IntegerRankReceipt.decode(empty).distance.cost, BigInt.zero);
  });

  test('portable boundary scale: 10000 runs with 2^80 multiplicity', () {
    final watch = Stopwatch()..start();
    final mass = BigInt.one << 80;
    const size = 10000;
    final a = IntegerMultiset.fromRuns(List<IntegerRun>.generate(
        size, (i) => IntegerRun(z(i * 2), mass)));
    final b = IntegerMultiset.fromRuns(List<IntegerRun>.generate(
        size, (i) => IntegerRun(z(i * 2 + 1), mass)));
    final proof = IntegerRankReceipt.create(a, b, z(4) * mass);
    final encoded = proof.encode();
    final restored = IntegerRankReceipt.decode(encoded);
    watch.stop();
    expect(restored.source.count, z(size) * mass);
    expect(restored.distance.cost, z(size) * mass);
    expect(restored.distance.pairs, hasLength(size));
    expect(restored.compact.buckets, hasLength(size ~/ 4));
    expect(restored.source.select(z(size - 1) * mass), z((size - 1) * 2));
    for (var i = 0; i < size; i += 97) {
      final exact = a.rankOf(z(i * 2));
      final bounds = restored.compact.rankOf(z(i * 2));
      expect(bounds.below.lower <= exact.below, isTrue);
      expect(bounds.below.upper >= exact.below, isTrue);
      expect(bounds.through.lower <= exact.through, isTrue);
      expect(bounds.through.upper >= exact.through, isTrue);
    }
    // Informational measurement only; no flaky wall-clock threshold.
    print('finite study 10000 runs, ${encoded.length} bytes, '
        '${watch.elapsedMilliseconds} ms for build and replay');
  });

  test('native CLI demo and detached verification reject altered receipt', () async {
    final dir = Directory.systemTemp.createTempSync('corbel-rank-');
    try {
      final demo = await Process.run(Platform.resolvedExecutable,
          ['run', 'bin/integer_rank_study.dart', 'demo']);
      expect(demo.exitCode, 0, reason: demo.stderr.toString());
      final text = demo.stdout as String;
      final file = File('${dir.path}/receipt.json')..writeAsStringSync(text);
      final roundtrip = await Process.run(Platform.resolvedExecutable,
          ['run', 'bin/integer_rank_study.dart', 'verify', file.path]);
      expect(roundtrip.exitCode, 0, reason: roundtrip.stderr.toString());
      expect(roundtrip.stdout, contains('verified count=5'));
      file.writeAsStringSync('$text ');
      final invalid = await Process.run(Platform.resolvedExecutable,
          ['run', 'bin/integer_rank_study.dart', 'verify', file.path]);
      expect(invalid.exitCode, 2);
      expect(invalid.stdout, isEmpty);
    } finally {
      dir.deleteSync(recursive: true);
    }
  });
}
