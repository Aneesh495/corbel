import 'dart:convert';
import 'dart:io';

// Relative import keeps this entry point compilable without a pubspec or
// downloaded package configuration in the isolated source kit.
// ignore: avoid_relative_lib_imports
import '../lib/src/suggest/query_receipt.dart';

Future<void> main(List<String> arguments) async {
  try {
    if (arguments.isNotEmpty) {
      throw const FormatException('Pass one version-1 JSON request on stdin.');
    }
    final bytes = <int>[];
    await for (final chunk in stdin) {
      if (bytes.length + chunk.length > completionQueryByteLimit) {
        throw const FormatException('Request exceeds byte limit.');
      }
      bytes.addAll(chunk);
    }
    final result = completionQuery(utf8.decode(bytes));
    stdout.writeln(jsonEncode(result));
  } on FormatException {
    // Do not echo untrusted request content in a diagnostic.
    stderr.writeln('completion query: expected a bounded version-1 JSON request');
    exitCode = 2;
  }
}
