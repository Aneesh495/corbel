import 'dart:convert';
import 'dart:io';

import 'package:corbel/src/suggest/demo_lab.dart';

void main() {
  final lab = DemoLab();
  final cases = [
    {'query': 'sea', 'mode': 'exact', 'limit': 3, 'edits': 1},
    {'query': 'databae', 'mode': 'fuzzy', 'limit': 2, 'edits': 1},
    {'query': 'databsae', 'mode': 'fuzzy', 'limit': 2, 'edits': 1, 'prefixLength': 3, 'transpositions': true},
    {'query': 'databsae', 'mode': 'fuzzy', 'limit': 2, 'edits': 1, 'prefixLength': 3, 'transpositions': false},
    {'query': 'databsae', 'mode': 'fuzzy', 'limit': 2, 'edits': 1, 'prefixLength': 0, 'transpositions': true},
    {'query': 'quikc', 'mode': 'spelling', 'limit': 5, 'edits': 2},
    {'query': 'quikc brwon fxo', 'mode': 'compound', 'limit': 4, 'edits': 2},
    {'query': 'xyz', 'mode': 'exact', 'limit': 5, 'edits': 0},
    {'query': '', 'mode': 'compound', 'limit': 5, 'edits': 2},
    {'query': 'data', 'mode': 'exact', 'limit': 1, 'edits': 0},
  ];
  stdout.write(jsonEncode(cases.map((request) => {
    'request': request, 'result': jsonDecode(lab.queryJson(jsonEncode(request))),
  }).toList()));
}
