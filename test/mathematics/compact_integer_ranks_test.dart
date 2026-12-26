import 'package:corbel/src/mathematics/compact_integer_ranks.dart';
import 'package:corbel/src/mathematics/integer_multiset.dart';
import 'package:test/test.dart';

BigInt z(int n) => BigInt.from(n);

IntegerMultiset multiset(List<int> values) => IntegerMultiset.fromRuns(
    values.map((v) => IntegerRun(z(v), BigInt.one)));

bool contains(IntegerBounds bounds, BigInt value) =>
    bounds.lower <= value && value <= bounds.upper;

void main() {
  test('compact intervals cover direct expanded oracles for all 3645 cases', () {
    for (var word = 0; word < 729; word++) {
      var n = word;
      final expanded = <int>[];
      for (var label = -5; label <= 5; label += 2) {
        expanded.addAll(List<int>.filled(n % 3, label));
        n ~/= 3;
      }
      final source = multiset(expanded);
      for (var cap = 1; cap <= 5; cap++) {
        final compact = CompactIntegerRanks.build(source, z(cap));
        expect(compact.count, z(expanded.length));
        final reconstructed = CompactIntegerRanks.fromCertificate(
            source, z(cap), compact.buckets);
        expect(reconstructed.count, compact.count);
        for (var label = -6; label <= 6; label++) {
          final bound = compact.rankOf(z(label));
          final below = z(expanded.where((v) => v < label).length);
          final through = z(expanded.where((v) => v <= label).length);
          expect(contains(bound.below, below), isTrue);
          expect(contains(bound.through, through), isTrue);
          expect(bound.below.upper - bound.below.lower, lessThanOrEqualTo(z(cap)));
        }
        for (var i = 0; i < expanded.length; i++) {
          expect(contains(compact.select(z(i)), z(expanded[i])), isTrue);
        }
      }
    }
  });

  test('boundary ranks are exact and huge singleton remains exact', () {
    final huge = BigInt.one << 120;
    final source = IntegerMultiset.fromRuns([
      IntegerRun(z(-1), huge),
      IntegerRun(z(0), z(2)),
      IntegerRun(z(2), z(1)),
      IntegerRun(z(5), z(2)),
    ]);
    final compact = CompactIntegerRanks.build(source, z(5));
    expect(compact.buckets.length, 2);
    expect(compact.select(huge - BigInt.one), (lower: z(-1), upper: z(-1)));
    expect(compact.select(huge), (lower: z(0), upper: z(0)));
    expect(compact.select(huge + z(2)), (lower: z(1), upper: z(4)));
    expect(compact.select(huge + z(3)), (lower: z(5), upper: z(5)));
    expect(compact.rankOf(z(2)).below, (lower: huge + z(2), upper: huge + z(3)));
  });

  test('certificate tampering and noncanonical boundaries reject', () {
    final source = multiset([0, 0, 1, 2, 2]);
    final good = CompactIntegerRanks.build(source, z(5));
    expect(() => CompactIntegerRanks.fromCertificate(source, z(5), []),
        throwsFormatException);
    expect(() => CompactIntegerRanks.fromCertificate(source, z(5), [
          IntegerRankBucket(z(0), z(2), z(4), z(2), z(2), 3)
        ]), throwsFormatException);
    expect(() => CompactIntegerRanks.fromCertificate(source, z(5), [
          IntegerRankBucket(z(0), z(0), z(2), z(2), z(2), 1),
          IntegerRankBucket(z(1), z(2), z(3), z(1), z(2), 2)
        ]), throwsFormatException);
    expect(() => CompactIntegerRanks.fromCertificate(
        multiset([0, 0, 2, 2]), z(5), good.buckets), throwsFormatException);
    expect(() => good.select(z(5)), throwsRangeError);
    expect(() => CompactIntegerRanks.build(source, z(0)), throwsArgumentError);
  });
}
