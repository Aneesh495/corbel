import 'dart:convert';
import 'dart:io';

// Relative import permits a standalone source-only compilation.
// ignore: avoid_relative_lib_imports
import '../lib/src/index/fst/dictionary_receipt.dart';

Future<void> main(List<String> args) async {
  try {
    if (args.isNotEmpty) throw const FormatException('Expected stdin');
    final bytes = <int>[];
    await for (final chunk in stdin) {
      if (bytes.length + chunk.length > dictionaryRequestLimit) {
        throw const FormatException('Request too large');
      }
      bytes.addAll(chunk);
    }
    stdout.writeln(jsonEncode(dictionaryReceipt(utf8.decode(bytes))));
  } on FormatException {
    stderr.writeln('dictionary: expected a bounded version-1 JSON request');
    exitCode = 2;
  }
}
