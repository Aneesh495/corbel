import 'package:corbel/src/mathematics/integer_multiset.dart';
import 'package:corbel/src/mathematics/integer_transport.dart';
import 'package:test/test.dart';

BigInt z(int n) => BigInt.from(n);
IntegerMultiset multiset(List<int> xs) =>
    IntegerMultiset.fromRuns(xs.map((x) => IntegerRun(z(x), BigInt.one)));
List<List<BigInt>> signature(IntegerMultiset xs) =>
    xs.runs.map((r) => [r.value, r.count]).toList();

List<int> expanded(int word) {
  final xs = <int>[];
  for (var label = -3; label <= 3; label += 2) {
    xs.addAll(List<int>.filled(word % 3, label));
    word ~/= 3;
  }
  return xs;
}

void main() {
  test('all 6561 finite pairs reconcile and equal-mass transport matches ranks',
      () {
    for (var a = 0; a < 81; a++) {
      final xs = expanded(a);
      final source = multiset(xs);
      for (var b = 0; b < 81; b++) {
        final ys = expanded(b);
        final target = multiset(ys);
        final delta = IntegerMultisetDelta.between(source, target);
        expect(signature(delta.apply(source)), signature(target));
        for (var label = -3; label <= 3; label += 2) {
          final difference = ys.where((x) => x == label).length -
              xs.where((x) => x == label).length;
          final added = delta.added.rankOf(z(label));
          final removed = delta.removed.rankOf(z(label));
          expect(added.through - added.below, z(difference > 0 ? difference : 0));
          expect(removed.through - removed.below,
              z(difference < 0 ? -difference : 0));
        }
        if (xs.length == ys.length) {
          var direct = 0;
          for (var i = 0; i < xs.length; i++) {
            direct += (xs[i] - ys[i]).abs();
          }
          final witness = IntegerTransport.optimal(source, target);
          expect(witness.cost, z(direct));
          expect(IntegerTransport.cumulativeCost(source, target), z(direct));
          expect(IntegerTransport.fromCertificate(source, target, witness.pairs).cost,
              z(direct));
        }
      }
    }
  });

  test('extreme counts and labels never expand and exact cost is symmetric', () {
    final huge = BigInt.one << 100;
    final a = IntegerMultiset.fromRuns([IntegerRun(-huge, huge)]);
    final b = IntegerMultiset.fromRuns([IntegerRun(huge, huge)]);
    final witness = IntegerTransport.optimal(a, b);
    expect(witness.pairs, hasLength(1));
    expect(witness.cost, z(2) * huge * huge);
    expect(IntegerTransport.optimal(b, a).cost, witness.cost);
  });

  test('missing, crossing or split duplicate witnesses reject', () {
    final a = multiset([0, 0, 2]);
    final b = multiset([1, 1, 3]);
    expect(() => IntegerTransport.fromCertificate(a, b, []), throwsFormatException);
    expect(() => IntegerTransport.fromCertificate(a, b, [
          IntegerTransportPair(z(0), z(3), z(1)),
          IntegerTransportPair(z(0), z(1), z(1)),
          IntegerTransportPair(z(2), z(1), z(1))
        ]), throwsFormatException);
    expect(() => IntegerTransport.fromCertificate(a, b, [
          IntegerTransportPair(z(0), z(1), z(1)),
          IntegerTransportPair(z(0), z(1), z(1)),
          IntegerTransportPair(z(2), z(3), z(1))
        ]), throwsFormatException);
    expect(() => IntegerTransport.optimal(a, multiset([])), throwsArgumentError);
  });
}
