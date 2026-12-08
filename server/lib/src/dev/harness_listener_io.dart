import 'dart:io';

/// Loopback-only socket construction for development and test harnesses.
///
/// Serverpod 4.0.3's Server.start hardcodes anyIPv6 and exposes no bind address
/// option. Its Relic HTTP listener uses ServerSocket.bind, so the public Dart
/// IOOverrides hook keeps the normal Serverpod startup and request lifecycle.
/// Install only in a harness zone or test isolate, never the production entry.
final class HarnessListenerIO extends IOOverrides {
  @override
  Future<ServerSocket> serverSocketBind(
    dynamic address,
    int port, {
    int backlog = 0,
    bool v6Only = false,
    bool shared = false,
  }) => super.serverSocketBind(
    InternetAddress.loopbackIPv4,
    port,
    backlog: backlog,
    v6Only: false,
    shared: shared,
  );
}
