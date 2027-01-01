import 'dart:math';

import 'package:serverpod/serverpod.dart';

import '../generated/protocol.dart';
import 'billing_service.dart';
import 'billing_verifier.dart';

/// Accounts asked about per store and run; the rest follow an hour later.
const renewalBatch = 100;

/// A subscription the store keeps without access (failed payment, hold,
/// pause) is asked about this often until it recovers or ends.
const renewalPause = Duration(hours: 6);

/// A store can still report the old period just after it ended, so an expired
/// answer is asked again for this long. Later returns come through the app.
const renewalSettling = Duration(days: 3);

/// After this many failures in a row the store rests until the next run.
const renewalStoreFailures = 3;

typedef _Rest = ({int failures, DateTime until});

/// Failed checks by purchase id, per service. Losing them in a restart only
/// asks once more.
final _resting = Expando<Map<int, _Rest>>();

/// Maintenance job: a renewal happens in the store without the app, so ask the
/// store again once a subscription's known end has passed. What it answers is
/// stored exactly as when the member opens the app; [grantMonthlyGifts] runs
/// after this job and gives the running month's gift to those found active.
Future<void> refreshLapsedSubscriptions(
  Session session, {
  int batch = renewalBatch,
}) async {
  final service = BillingService.instances[session.serverpod];
  if (service == null) return;
  final stores = {
    if (service.config.apple case final apple?) 'apple': apple.environment,
    if (service.config.google case final google?) 'google': google.environment,
  };
  for (final MapEntry(key: store, value: environment) in stores.entries) {
    await _refreshStore(session, service, store, environment, batch);
  }
}

Future<void> _refreshStore(
  Session session,
  BillingService service,
  String store,
  BillingEnvironment environment,
  int batch,
) async {
  final now = service.clock.now().toUtc();
  final resting = _resting[service] ??= {};
  // A purchase gone with its account never clears itself.
  resting.removeWhere(
    (_, rest) => rest.until.add(const Duration(days: 1)).isBefore(now),
  );
  final skipped = {
    for (final MapEntry(key: id, value: rest) in resting.entries)
      if (now.isBefore(rest.until)) id,
  };
  final asked = now.subtract(renewalPause);
  final rows = await StoredPurchase.db.find(
    session,
    where: (t) =>
        t.store.equals(store) &
        t.environment.equals(environment.name) &
        t.kind.equals('subscription') &
        ((t.state.equals('active') & (t.expiresAt <= now)) |
            (t.state.equals('grace') & (t.graceExpiresAt <= now)) |
            (t.state.inSet({'billingRetry', 'onHold', 'paused'}) &
                (t.observedAt <= asked)) |
            (t.state.equals('expired') &
                (t.expiresAt > now.subtract(renewalSettling)) &
                (t.observedAt <= asked))) &
        (skipped.isEmpty ? Constant.bool(true) : t.id.notInSet(skipped)),
    orderBy: (t) => t.observedAt,
    limit: batch,
  );
  final owners = <UuidValue>{};
  var failures = 0;
  for (final row in rows) {
    // One check covers every purchase of the account.
    if (!owners.add(row.authUserId)) continue;
    final unavailable = await _ask(session, row.authUserId);
    final current = await StoredPurchase.db.findById(session, row.id!);
    if (current == null || current.observedAt.isAfter(row.observedAt)) {
      resting.remove(row.id);
      failures = 0;
      continue;
    }
    final count = (resting[row.id]?.failures ?? 0) + 1;
    resting[row.id!] = (
      failures: count,
      until: now.add(Duration(hours: min(24, 1 << min(count, 5)))),
    );
    if (unavailable && ++failures >= renewalStoreFailures) return;
  }
}

/// True when the store could not be reached; other refusals concern only this
/// account, and the caller sees from its purchase whether anything was learned.
Future<bool> _ask(Session session, UuidValue owner) async {
  final member = await session.serverpod.createSession(enableLogging: false);
  member.updateAuthenticated(
    AuthenticationInfo(owner.uuid, {}, authId: 'subscription-renewal'),
  );
  try {
    await BillingService.run(
      member,
      (service, db) => service.revalidateBenefit(db),
    );
    return false;
  } on BillingException catch (error) {
    return error.code == 'temporarilyUnavailable';
  } on NotAuthorizedException {
    // The account was deleted after its purchase was read.
    return false;
  } finally {
    await member.close();
  }
}
