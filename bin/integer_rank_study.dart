import 'dart:io';

import 'package:corbel/src/mathematics/integer_multiset.dart';
import 'package:corbel/src/mathematics/integer_rank_receipt.dart';

IntegerMultiset _synthetic(List<int> labels) => IntegerMultiset.fromRuns(
    labels.map((v) => IntegerRun(BigInt.from(v), BigInt.one)));

void main(List<String> args) {
  try {
    if (args.length == 1 && args[0] == 'demo') {
      final proof = IntegerRankReceipt.create(
          _synthetic([-3, -3, 0, 2, 5]),
          _synthetic([-4, 0, 0, 4, 6]), BigInt.from(3));
      // Emit the canonical document with no trailing newline.
      stdout.write(proof.encode());
      return;
    }
    if (args.length == 2 && args[0] == 'verify') {
      final file = File(args[1]);
      if (file.lengthSync() > 2000000) {
        throw const FormatException('receipt file budget exceeded');
      }
      final proof = IntegerRankReceipt.decode(file.readAsStringSync());
      stdout.writeln('verified count=${proof.source.count} '
          'buckets=${proof.compact.buckets.length} cost=${proof.distance.cost}');
      return;
    }
    stderr.writeln('usage: integer_rank_study demo | verify FILE');
    exitCode = 2;
  } on Exception catch (error) {
    stderr.writeln('invalid finite receipt: $error');
    exitCode = 2;
  }
}
