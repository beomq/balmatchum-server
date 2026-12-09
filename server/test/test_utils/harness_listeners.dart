import 'dart:io';

import 'package:balmatchum_server/src/dev/harness_listener_io.dart';
import 'package:test/test.dart';

/// Restricts listeners even when generated test helpers start Serverpod.
/// Each test suite has its own isolate; restore after its teardown completes.
void useHarnessListeners() {
  final previous = IOOverrides.current;
  setUpAll(() => IOOverrides.global = HarnessListenerIO());
  tearDownAll(() => IOOverrides.global = previous);
}
