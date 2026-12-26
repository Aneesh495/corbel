import 'package:corbel/src/mathematics/integer_multiset.dart';
import 'package:test/test.dart';

BigInt z(int n) => BigInt.from(n);

IntegerMultiset fromValues(List<int> values) => IntegerMultiset.fromRuns(
    values.map((v) => IntegerRun(z(v), BigInt.one)));

List<List<BigInt>> signature(IntegerMultiset m) =>
    m.runs.map((r) => [r.value, r.count]).toList();

void main() {
  test('all 243 finite count vectors match independent expanded rank oracle', () {
    for (var word = 0; word < 243; word++) {
      var n = word;
      final expanded = <int>[];
      for (var value = -2; value <= 2; value++) {
        expanded.addAll(List<int>.filled(n % 3, value));
        n ~/= 3;
      }
      final multiset = fromValues(expanded.reversed.toList());
      expect(multiset.count, z(expanded.length));
      expect(multiset.sum, z(expanded.fold(0, (a, b) => a + b)));
      for (var i = 0; i < expanded.length; i++) {
        expect(multiset.select(z(i)), z(expanded[i]));
      }
      for (var x = -3; x <= 3; x++) {
        final rank = multiset.rankOf(z(x));
        expect(rank.below, z(expanded.where((v) => v < x).length));
        expect(rank.through, z(expanded.where((v) => v <= x).length));
        for (var y = x; y <= 3; y++) {
          final values = expanded.where((v) => v >= x && v <= y).toList();
          expect(multiset.range(z(x), z(y)),
              (count: z(values.length), sum: z(values.fold(0, (a, b) => a + b))));
        }
      }
      if (expanded.isNotEmpty) {
        for (var q = 0; q <= 8; q++) {
          final rank = q == 0 ? 0 : (q * expanded.length + 7) ~/ 8 - 1;
          expect(multiset.quantile(z(q), z(8)), z(expanded[rank]));
        }
      }
      final a = fromValues(expanded.where((v) => v < 0).toList());
      final b = fromValues(expanded.where((v) => v >= 0).toList());
      expect(signature(a.merge(b)), signature(multiset));
      expect(signature(b.merge(a)), signature(multiset));
      expect(signature(multiset.subtract(a)), signature(b));
      expect(signature(multiset.subtract(b)), signature(a));
    }
  });

  test('arbitrary precision counts, labels, rank boundaries and immutable runs', () {
    final huge = BigInt.one << 100;
    final a = IntegerMultiset.fromRuns([
      IntegerRun(huge, huge),
      IntegerRun(-huge, huge),
      IntegerRun(huge, BigInt.one),
    ]);
    expect(a.count, huge * z(2) + BigInt.one);
    expect(a.sum, huge);
    expect(a.select(huge - BigInt.one), -huge);
    expect(a.select(huge), huge);
    expect(a.quantile(BigInt.one, z(2)), huge);
    expect(a.rankOf(BigInt.zero), (below: huge, through: huge));
    expect(() => a.runs.clear(), throwsUnsupportedError);
    expect(signature(a.subtract(IntegerMultiset.fromRuns([IntegerRun(huge, huge)]))),
        [[-huge, huge], [huge, BigInt.one]]);
  });

  test('invalid domains and failed subtraction leave the source unchanged', () {
    final a = fromValues([1, 2, 2]);
    final before = signature(a);
    expect(() => a.subtract(fromValues([0])), throwsArgumentError);
    expect(() => a.subtract(fromValues([2, 2, 2])), throwsArgumentError);
    expect(signature(a), before);
    expect(() => a.select(z(-1)), throwsRangeError);
    expect(() => a.select(z(3)), throwsRangeError);
    expect(() => a.quantile(z(2), z(1)), throwsArgumentError);
    expect(() => a.range(z(4), z(1)), throwsArgumentError);
    expect(() => fromValues([]).quantile(z(0), z(1)), throwsStateError);
    expect(() => IntegerMultiset.fromRuns([IntegerRun(z(0), z(0))]),
        throwsArgumentError);
  });
}
