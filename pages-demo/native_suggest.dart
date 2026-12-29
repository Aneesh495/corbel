import 'dart:js_interop';

import 'package:corbel/src/suggest/demo_lab.dart';

@JS('corbelQuery')
external set corbelQuery(JSFunction function);

void main() {
  final lab = DemoLab();
  corbelQuery = ((JSString input) => lab.queryJson(input.toDart).toJS).toJS;
}
