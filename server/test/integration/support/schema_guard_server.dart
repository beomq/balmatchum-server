import 'dart:io';

import 'package:balmatchum_server/server.dart' as server;
import 'package:balmatchum_server/src/dev/harness_listener_io.dart';

/// Runs the production startup path with test-only listener construction.
void main(List<String> args) => IOOverrides.runWithIOOverrides(
  () => server.run(args),
  HarnessListenerIO(),
);
