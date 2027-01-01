import 'package:serverpod/serverpod.dart';
import 'package:serverpod_auth_core_server/serverpod_auth_core_server.dart';

/// Fixtures record steps on fixed days from mid-September 2026. Their accounts
/// are older than those days, as a real recorder's account always is.
Future<void> backdateAccount(Session session, UuidValue id) =>
    AuthUser.db.updateWhere(
      session,
      columnValues: (t) => [t.createdAt(DateTime.utc(2026, 9))],
      where: (t) => t.id.equals(id),
    );
