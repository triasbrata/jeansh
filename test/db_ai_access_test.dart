import 'package:flutter_test/flutter_test.dart';
import 'package:sshbox/src/db/db_session.dart';

void main() {
  const db = DbConnection(
    id: 'a',
    kind: DbKind.postgres,
    hostId: 'h',
    port: 5432,
  );

  test('a connection asks by default and masks the usual columns', () {
    expect(db.aiAccess, DbAiAccess.ask);
    expect(db.maskedColumns, ['password', 'token', 'secret', 'email']);
    // The default is not written: a connection saved before reads the same.
    expect(db.toJson().keys, isNot(contains('ai')));
    expect(db.toJson().keys, isNot(contains('mask')));
    final read = DbConnection.fromJson(db.toJson());
    expect(read.aiAccess, DbAiAccess.ask);
    expect(read.maskedColumns, defaultMaskedColumns);
  });

  test('Never and a list of its own, an empty one too, are kept', () {
    for (final mask in [
      <String>['ssn'],
      <String>[],
    ]) {
      final saved = DbConnection(
        id: 'a',
        kind: DbKind.postgres,
        hostId: 'h',
        port: 5432,
        aiAccess: DbAiAccess.never,
        maskedColumns: mask,
      );
      final read = DbConnection.fromJson(saved.toJson());
      expect(read.aiAccess, DbAiAccess.never);
      expect(read.maskedColumns, mask);
    }
  });
}
