import 'dart:io';

import 'package:serverpod/serverpod.dart';
import 'package:serverpod_database/embedded.dart';

import 'async_fixture.dart';

/// One owned postmaster per HTTP test file. Each test still gets a fresh
/// logical database, without running initdb and stopping PostgreSQL each time.
class HttpTestPostgres {
  HttpTestPostgres() {
    Directory? directory;
    ResolvedEmbeddedPostgres? embedded;
    _lifecycle = AsyncFixture(
      start: () async {
        final root = await Directory.systemTemp.createTemp('http-tests-');
        directory = root;
        embedded = await startOrAttachEmbeddedPostgres(
          PostgresDatabaseConfig.embedded(
            dataPath: '${root.path}/pgdata',
            name: 'postgres',
          ),
        );
        config = embedded!.connectivity;
      },
      stop: () async {
        await embedded?.stop?.call();
        await directory?.delete(recursive: true);
      },
    );
  }

  late final AsyncFixture _lifecycle;

  /// Resolved connection coordinates have no dataPath, so a Serverpod pool
  /// cannot stop this postmaster when its per-test server shuts down.
  late final PostgresDatabaseConfig config;

  PostgresDatabaseConfig forDatabase(String name) => PostgresDatabaseConfig(
    host: config.host,
    port: config.port,
    name: name,
    user: config.user,
    password: config.password,
    isUnixSocket: config.isUnixSocket,
    maxConnectionCount: 10,
  );

  Future<void> get started => _lifecycle.started;
  Future<void> dispose() => _lifecycle.dispose();
}
