import 'dart:async';

import 'package:test/test.dart';

import 'test_utils/async_fixture.dart';

void main() {
  test(
    'disposal cannot stop resources while setup is still using them',
    () async {
      final release = Completer<void>();
      var stopped = false;
      final fixture = AsyncFixture(
        start: () async {
          await release.future;
          if (stopped) throw StateError('Database stopped during setup');
        },
        stop: () async => stopped = true,
      );

      final disposal = fixture.dispose();
      // Release even when the assertion fails, so RED leaves no pending setup.
      try {
        expect(stopped, isFalse);
      } finally {
        release.complete();
        await expectLater(fixture.started, completes);
        await disposal;
      }
      expect(stopped, isTrue);
    },
  );

  test('failed setup still releases partially created resources', () async {
    final failure = StateError('setup failed');
    var stopped = false;
    final fixture = AsyncFixture(
      start: () async => throw failure,
      stop: () async => stopped = true,
    );
    await expectLater(fixture.started, throwsA(same(failure)));

    await expectLater(fixture.dispose(), throwsA(same(failure)));

    expect(stopped, isTrue);
  });
}
