/// Owns one asynchronous setup and its cleanup, including partially set up
/// resources when setup fails.
class AsyncFixture {
  AsyncFixture({
    required Future<void> Function() start,
    required this.stop,
  }) : started = Future.sync(start);

  final Future<void> started;
  final Future<void> Function() stop;

  Future<void> dispose() async {
    // A test timeout does not cancel the Future doing setup. Closing its pool
    // before it settles lets a migration resume against a stopped database.
    try {
      await started;
    } finally {
      await stop();
    }
  }
}
