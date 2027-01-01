import 'dart:convert';
import 'dart:io';

import 'package:balmatchum_server/src/auth/auth_setup.dart';
import 'package:balmatchum_server/src/billing/billing_service.dart';
import 'package:balmatchum_server/src/billing/billing_verifier.dart';
import 'package:balmatchum_server/src/billing/subscription_renewal.dart';
import 'package:balmatchum_server/src/generated/protocol.dart';
import 'package:balmatchum_server/src/generated/serverpod.dart' as generated;
import 'package:balmatchum_server/src/maintenance/periodic_maintenance.dart';
import 'package:balmatchum_server/src/product/product_service.dart';
import 'package:balmatchum_server/src/wardrobe/wardrobe_catalog.dart';
import 'package:balmatchum_server/src/wardrobe/wardrobe_service.dart';
import 'package:clock/clock.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:serverpod/serverpod.dart';
import 'package:serverpod_auth_core_server/serverpod_auth_core_server.dart';
import 'package:test/test.dart';

import '../test_utils/harness_listeners.dart';
import '../unit/billing/billing_fixture.dart' as fixture;

/// One subscription as its store knows it. The app never opens again, so only
/// the hourly work can learn what the store says.
class _Subscription {
  _Subscription(this.store, this.reference, this.binding, this.expires);
  final String store;
  final String reference;
  final String binding;
  DateTime expires;

  /// The store's own word: Google's state or Apple's status number.
  Object state = 'ACTIVE';
  DateTime? grace;
  DateTime? revoked;

  Map<String, dynamic> google() => fixture.subscription(state: '$state')
    ..['externalAccountIdentifiers'] = {'obfuscatedExternalAccountId': binding}
    ..['startTime'] = kst(2027, 1, 10).toIso8601String()
    ..['lineItems'] = [
      {
        'productId': 'monthly',
        'expiryTime': expires.toIso8601String(),
        'latestSuccessfulOrderId': 'order-$reference',
      },
    ];

  Map<String, dynamic> _transaction() => fixture.transaction()
    ..['transactionId'] = reference
    ..['originalTransactionId'] = reference
    ..['appAccountToken'] = binding
    ..['purchaseDate'] = kst(2027, 1, 10).millisecondsSinceEpoch
    ..['expiresDate'] = expires.millisecondsSinceEpoch
    ..addAll({
      if (revoked != null) 'revocationDate': revoked!.millisecondsSinceEpoch,
    });

  Map<String, dynamic> apple(String path) => path.contains('/transactions/')
      ? {'signedTransactionInfo': fixture.jws(_transaction())}
      : {
          'bundleId': 'test.app',
          'environment': 'Sandbox',
          'data': [
            {
              'lastTransactions': [
                {
                  'originalTransactionId': reference,
                  'status': state == 'ACTIVE' ? 1 : state,
                  'signedTransactionInfo': fixture.jws(_transaction()),
                  'signedRenewalInfo': fixture.jws(
                    fixture.renewal()
                      ..['originalTransactionId'] = reference
                      ..['appAccountToken'] = binding
                      ..addAll({
                        if (grace != null)
                          'gracePeriodExpiresDate':
                              grace!.millisecondsSinceEpoch,
                      }),
                  ),
                },
              ],
            },
          ],
        };
}

void main() {
  useHarnessListeners();
  late Directory directory;
  late generated.Serverpod pod;
  late Session admin;
  final store = <String, _Subscription>{};

  /// References asked for, one entry per check, in order.
  final asked = <String>[];
  final down = <String>{};

  /// References the store answers 404 for.
  final gone = <String>{};
  var now = kst(2027, 1, 10);
  var sequence = 7000;

  Future<http.Response> wire(http.Request request) async {
    if (request.url.host == 'oauth2.googleapis.com') {
      return http.Response(
        jsonEncode({
          'access_token': 'test-access',
          'token_type': 'Bearer',
          'expires_in': 3600,
        }),
        200,
      );
    }
    final purchase = store[request.url.pathSegments.last]!;
    final path = request.url.path;
    if (!path.contains('/inApps/v1/subscriptions/')) {
      asked.add(purchase.reference);
    }
    if (down.contains(purchase.store) || down.contains(purchase.reference)) {
      return http.Response('unavailable', 503);
    }
    if (gone.contains(purchase.reference)) {
      return http.Response('not found', 404);
    }
    return http.Response(
      jsonEncode(
        purchase.store == 'google' ? purchase.google() : purchase.apple(path),
      ),
      200,
    );
  }

  Future<Session> as(UuidValue owner) async {
    final session = await pod.createSession(enableLogging: false);
    session.updateAuthenticated(
      AuthenticationInfo(owner.uuid, {}, authId: 'test'),
    );
    addTearDown(session.close);
    return session;
  }

  /// A member who verified once, on 10 January, for a month.
  Future<({UuidValue owner, _Subscription purchase})> member(
    String name,
  ) async {
    now = kst(2027, 1, 10, 12);
    final user = await AuthServices.instance.authUsers.create(admin);
    final session = await as(user.id);
    final binding = (await BillingService.run(
      session,
      (s, db) => s.configuration(db, name),
    )).accountBinding;
    final reference = '${++sequence}';
    final purchase = store[reference] = _Subscription(
      name,
      reference,
      binding,
      kst(2027, 2, 10),
    );
    await BillingService.run(
      session,
      (s, db) => s.verify(
        db,
        PurchaseInput(
          store: name,
          productId: 'monthly',
          purchaseReference: reference,
        ),
      ),
    );
    asked.clear();
    return (owner: user.id, purchase: purchase);
  }

  /// The hourly work at [when], as the server runs it.
  Future<void> hour(DateTime when) async {
    now = when;
    await withClock(Clock(() => now), () async {
      for (final job in retentionJobs) {
        await job(admin);
      }
    });
  }

  Future<List<String>> gifts(UuidValue owner) async => [
    for (final gift in await GiftGrant.db.find(
      admin,
      where: (t) => t.authUserId.equals(owner),
      orderBy: (t) => t.month,
    ))
      gift.month,
  ];

  Future<bool> subscriber(UuidValue owner) async {
    final session = await as(owner);
    return withClock(
      Clock(() => now),
      () => ProductService.read(
        session,
        (s) async => (await s.wardrobe()).subscriber,
      ),
    );
  }

  Future<String> stored(_Subscription purchase) async =>
      (await StoredPurchase.db.findFirstRow(
        admin,
        where: (t) => t.purchaseReference.equals(purchase.reference),
      ))!.state;

  setUpAll(() async {
    directory = await Directory.systemTemp.createTemp('renewal-');
    pod = generated.Serverpod(
      ['--mode=test', '--apply-migrations'],
      configOverride: (config) => config.copyWith(
        database: PostgresDatabaseConfig.embedded(
          dataPath: '${directory.path}/pgdata',
          name: 'renewal_test',
          maxConnectionCount: 10,
        ),
      ),
    );
    configureAuth(pod, sessionPepper: 'public-renewal-test-only');
    await pod.start(runInGuardedZone: false);
    admin = await pod.createSession(enableLogging: false);
  });

  setUp(() {
    store.clear();
    down.clear();
    gone.clear();
    final settings = fixture.config();
    final time = Clock(() => now);
    http.Client client() => MockClient(wire);
    BillingService.instances[pod] = BillingService(
      settings,
      base64Encode(List.filled(32, 42)),
      clock: time,
      apple: AppleBillingClient(
        settings.apple!,
        clock: time,
        clientFactory: client,
      ),
      google: GoogleBillingClient(
        settings.google!,
        clock: time,
        clientFactory: client,
      ),
    );
  });

  tearDown(() async {
    await StoredPurchase.db.deleteWhere(
      admin,
      where: (_) => Constant.bool(true),
    );
    asked.clear();
  });

  tearDownAll(() async {
    await admin.close();
    await pod.shutdown(exitProcess: false);
    await directory.delete(recursive: true);
  });

  for (final name in ['google', 'apple']) {
    test('$name: a subscription renewed in the store stays a member', () async {
      final m = await member(name);
      await hour(kst(2027, 2, 1, 1));
      expect(asked, isEmpty, reason: 'the known end has not passed');
      expect(await gifts(m.owner), ['2027-02']);

      // The store renews twice; the app never opens.
      m.purchase.expires = kst(2027, 3, 10);
      await hour(kst(2027, 2, 10, 1));
      expect(asked, [m.purchase.reference]);
      expect(await subscriber(m.owner), isTrue);

      await hour(kst(2027, 3, 1, 1));
      expect(await gifts(m.owner), ['2027-02', '2027-03']);

      m.purchase.expires = kst(2027, 4, 10);
      await hour(kst(2027, 3, 10, 1));
      await hour(kst(2027, 4, 1, 1));
      expect(await gifts(m.owner), ['2027-02', '2027-03', '2027-04']);
      expect(asked, hasLength(2));
    });

    test('$name: a renewal found late gives only the running month', () async {
      final m = await member(name);
      m.purchase.expires = kst(2027, 4, 10);
      await hour(kst(2027, 3, 20));
      expect(await gifts(m.owner), ['2027-03']);
      expect(await subscriber(m.owner), isTrue);
    });

    test('$name: a 404 long after the known end is asked again', () async {
      final m = await member(name);
      m.purchase.expires = kst(2027, 7, 10);
      gone.add(m.purchase.reference);
      await hour(kst(2027, 6, 20));
      expect(asked, hasLength(1));
      expect(await subscriber(m.owner), isFalse);
      await hour(kst(2027, 6, 20, 1));
      expect(asked, hasLength(1), reason: 'it rests first');

      gone.clear();
      await hour(kst(2027, 6, 20, 3));
      expect(asked, hasLength(2));
      expect(await subscriber(m.owner), isTrue);
      expect(await gifts(m.owner), ['2027-06']);
    });

    test('$name: a refund ends it and is not asked again', () async {
      final m = await member(name);
      await hour(kst(2027, 2, 1, 1));
      if (name == 'apple') {
        m.purchase
          ..state = 5
          ..revoked = kst(2027, 2, 3);
      } else {
        m.purchase.state = 'EXPIRED';
      }
      await hour(kst(2027, 2, 10, 1));
      expect(await stored(m.purchase), name == 'apple' ? 'revoked' : 'expired');
      expect(await subscriber(m.owner), isFalse);

      asked.clear();
      await hour(kst(2027, 3, 1, 1));
      expect(asked, isEmpty);
      expect(await gifts(m.owner), ['2027-02'], reason: 'kept, none added');
    });

    test('$name: grace keeps the member, its end is asked again', () async {
      final m = await member(name);
      m.purchase
        ..state = name == 'apple' ? 4 : 'IN_GRACE_PERIOD'
        ..grace = kst(2027, 3, 3);
      if (name == 'google') m.purchase.expires = kst(2027, 3, 3);
      await hour(kst(2027, 2, 27));
      expect(await stored(m.purchase), 'grace');
      await hour(kst(2027, 3, 1, 1));
      expect(asked, hasLength(1));
      expect(await gifts(m.owner), ['2027-02', '2027-03']);

      m.purchase
        ..state = name == 'apple' ? 2 : 'EXPIRED'
        ..grace = null;
      await hour(kst(2027, 3, 3, 1));
      expect(await stored(m.purchase), 'expired');
      expect(await subscriber(m.owner), isFalse);
    });

    test('$name: a failed payment that recovers is a member again', () async {
      final m = await member(name);
      m.purchase.state = name == 'apple' ? 3 : 'ON_HOLD';
      await hour(kst(2027, 2, 28));
      expect(await subscriber(m.owner), isFalse);
      expect(await gifts(m.owner), isEmpty);

      await hour(kst(2027, 2, 28, 1));
      expect(asked, hasLength(1), reason: 'not every hour');

      m.purchase
        ..state = 'ACTIVE'
        ..expires = kst(2027, 4, 2);
      await hour(kst(2027, 3, 2));
      expect(asked, hasLength(2));
      expect(await gifts(m.owner), ['2027-03']);
      expect(await subscriber(m.owner), isTrue);
    });
  }

  test('one run asks a bounded number, the next one the rest', () async {
    for (var i = 0; i < 3; i++) {
      (await member('google')).purchase.expires = kst(2027, 3, 10);
    }
    now = kst(2027, 2, 10, 1);
    await refreshLapsedSubscriptions(admin, batch: 2);
    expect(asked, hasLength(2));
    await refreshLapsedSubscriptions(admin, batch: 2);
    expect(asked, hasLength(3));
    expect(asked.toSet(), hasLength(3));
  });

  test('a store that fails is paused and the other one goes on', () async {
    final google = [for (var i = 0; i < 5; i++) await member('google')];
    final apple = await member('apple');
    for (final m in [...google, apple]) {
      m.purchase.expires = kst(2027, 3, 10);
    }
    down.add('google');
    await hour(kst(2027, 2, 10, 1));
    final first = [...asked]..remove(apple.purchase.reference);
    expect(first, hasLength(3), reason: 'it stops asking a failing store');
    expect(await subscriber(apple.owner), isTrue);

    // An hour later the failed ones still rest; the unasked ones come first.
    asked.clear();
    await hour(kst(2027, 2, 10, 2));
    expect(asked.toSet().intersection(first.toSet()), isEmpty);
    expect(asked, hasLength(2));

    asked.clear();
    down.clear();
    await hour(kst(2027, 2, 11, 2));
    expect(asked, hasLength(5));
    for (final m in google) {
      expect(await subscriber(m.owner), isTrue);
    }
  });
}
