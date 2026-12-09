import 'dart:io';

import 'package:balmatchum_server/src/dev/harness_listener_io.dart';
import 'package:test/test.dart';

void main() {
  late ServerSocket server;

  setUp(() async {
    // This is the listener constructor used by HttpServer.bind through the
    // harness's IOOverrides, including Serverpod's wildcard bind request.
    server = await HarnessListenerIO().serverSocketBind(
      InternetAddress.anyIPv6,
      0,
    );
  });
  tearDown(() => server.close());

  test('harness listener binds a loopback address', () {
    expect(server.address.isLoopback, isTrue, reason: '${server.address}');
  });

  test(
    'harness accepts loopback and refuses a local network interface',
    () async {
      final local = await Socket.connect(
        InternetAddress.loopbackIPv4,
        server.port,
        timeout: const Duration(seconds: 5),
      );
      local.destroy();

      final interfaces = await NetworkInterface.list(
        type: InternetAddressType.IPv4,
      );
      final addresses = interfaces
          .expand((interface) => interface.addresses)
          .where((address) => !address.isLoopback);
      if (addresses.isEmpty) {
        expect(server.address.isLoopback, isTrue);
        return;
      }
      final address = addresses.first;
      stdout.writeln(
        'Checking refused connection to ${address.address}:${server.port}',
      );
      await expectLater(
        () async {
          final socket = await Socket.connect(
            address,
            server.port,
            timeout: const Duration(seconds: 5),
          );
          socket.destroy();
        },
        throwsA(
          isA<SocketException>().having(
            (error) => error.osError?.errorCode,
            'connection refused',
            anyOf(61, 111, 10061),
          ),
        ),
      );
    },
  );
}
