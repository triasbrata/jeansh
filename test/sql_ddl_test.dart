import 'package:flutter_test/flutter_test.dart';
import 'package:sshbox/src/db/sql_ddl.dart';
import 'package:sshbox/src/db/sql_engine.dart';
import 'package:sshbox/src/db/wire.dart' show DbException;

SqlTableInfo _info(SqlDialect d) => SqlTableInfo(
  schema: d == SqlDialect.postgres
      ? 'public'
      : d == SqlDialect.sqlite
      ? 'main'
      : 'shop',
  name: 'invoices',
  columns: const [
    SqlColumnInfo(
      name: 'id',
      type: 'bigint',
      nullable: false,
      primaryKey: true,
      extra: 'auto_increment',
    ),
    SqlColumnInfo(name: 'customer_id', type: 'bigint', nullable: false),
    SqlColumnInfo(
      name: 'status',
      type: 'varchar(16)',
      nullable: false,
      defaultValue: "'open'",
    ),
    SqlColumnInfo(name: 'legacy_flag', type: 'int'),
  ],
  indexes: const [
    SqlIndexInfo(name: 'PRIMARY', columns: ['id'], unique: true, primary: true),
    SqlIndexInfo(name: 'idx_customer', columns: ['customer_id']),
  ],
  foreignKeys: const [
    SqlForeignKey(
      name: 'fk_c',
      columns: ['customer_id'],
      refSchema: 'main',
      refTable: 'customers',
      refColumns: ['id'],
      onDelete: 'CASCADE',
    ),
  ],
);

void main() {
  group('PostgreSQL', () {
    final d = SqlDialect.postgres;
    final info = _info(d);

    test('every change, as the exact statement', () {
      final plan = buildDdl(d, info, [
        const AddColumn('paid_at', 'timestamptz'),
        const AddColumn('note', 'text', nullable: false, defaultValue: 'none'),
        const RenameColumn('status', 'state'),
        const ChangeType('customer_id', 'integer'),
        const DropColumn('legacy_flag'),
        const AddIndex('idx_state', ['state'], unique: true),
        const DropIndex('idx_customer'),
      ]);
      expect(plan.statements, [
        'ALTER TABLE "public"."invoices" ADD COLUMN "paid_at" timestamptz NULL;',
        'ALTER TABLE "public"."invoices" ADD COLUMN "note" text NOT NULL DEFAULT E\'none\';',
        'ALTER TABLE "public"."invoices" RENAME COLUMN "status" TO "state";',
        'ALTER TABLE "public"."invoices" ALTER COLUMN "customer_id" TYPE integer USING "customer_id"::integer;',
        'ALTER TABLE "public"."invoices" DROP COLUMN "legacy_flag";',
        'CREATE UNIQUE INDEX "idx_state" ON "public"."invoices" ("state");',
        'DROP INDEX "public"."idx_customer";',
      ]);
      expect(plan.rebuild, isFalse);
      expect(plan.partial, isFalse);
      expect(plan.notes, isEmpty);
      expect(plan.preview, plan.statements.join('\n'));
    });
  });

  group('MySQL and MariaDB', () {
    for (final d in [SqlDialect.mysql, SqlDialect.mariadb]) {
      test('${d.label}: MODIFY keeps what the column has, DDL says it is '
          'permanent', () {
        final plan = buildDdl(d, _info(d), [
          const ChangeType('id', 'bigint unsigned'),
          const ChangeType('status', 'varchar(32)'),
          const RenameColumn('customer_id', 'client_id'),
          const DropIndex('idx_customer'),
          const AddIndex('idx_c', ['client_id']),
        ]);
        expect(plan.statements, [
          'ALTER TABLE `shop`.`invoices` MODIFY COLUMN `id` bigint unsigned NOT NULL AUTO_INCREMENT;',
          "ALTER TABLE `shop`.`invoices` MODIFY COLUMN `status` varchar(32) NOT NULL DEFAULT 'open';",
          'ALTER TABLE `shop`.`invoices` RENAME COLUMN `customer_id` TO `client_id`;',
          'DROP INDEX `idx_customer` ON `shop`.`invoices`;',
          'CREATE INDEX `idx_c` ON `shop`.`invoices` (`client_id`);',
        ]);
        expect(plan.partial, isTrue);
        expect(plan.notes.single, contains('cannot be rolled back'));
        expect(plan.rebuild, isFalse);
      });
    }
  });

  group('SQLite', () {
    final d = SqlDialect.sqlite;
    final info = _info(d);

    test('add, rename, drop and indexes are in place', () {
      final plan = buildDdl(d, info, [
        const AddColumn('paid_at', 'text'),
        const RenameColumn('status', 'state'),
        const DropColumn('legacy_flag'),
        const DropIndex('idx_customer'),
        const AddIndex('idx_s', ['state']),
      ]);
      expect(plan.rebuild, isFalse);
      expect(plan.statements, [
        'ALTER TABLE "main"."invoices" ADD COLUMN "paid_at" text NULL;',
        'ALTER TABLE "main"."invoices" RENAME COLUMN "status" TO "state";',
        'ALTER TABLE "main"."invoices" DROP COLUMN "legacy_flag";',
        'DROP INDEX "idx_customer";',
        'CREATE INDEX "idx_s" ON "main"."invoices" ("state");',
      ]);
      expect(plan.notes, isEmpty);
    });

    test('a type change rebuilds the table, and the preview says so', () {
      final plan = buildDdl(d, info, [
        const RenameColumn('status', 'state'),
        const ChangeType('customer_id', 'integer'),
        const DropColumn('legacy_flag'),
      ]);
      expect(plan.rebuild, isTrue);
      expect(plan.preview, startsWith('-- SQLite: the table is rebuilt'));
      expect(plan.statements, [
        'CREATE TABLE "main"."invoices__rebuild" ("id" bigint NOT NULL, '
            '"customer_id" integer NOT NULL, "state" varchar(16) NOT NULL '
            "DEFAULT 'open', PRIMARY KEY (\"id\"), "
            'FOREIGN KEY ("customer_id") REFERENCES "main"."customers" ("id") '
            'ON DELETE CASCADE);',
        'INSERT INTO "main"."invoices__rebuild" ("id", "customer_id", "state") '
            'SELECT "id", "customer_id", "status" FROM "main"."invoices";',
        'DROP TABLE "main"."invoices";',
        'ALTER TABLE "main"."invoices__rebuild" RENAME TO "invoices";',
        'CREATE INDEX "idx_customer" ON "main"."invoices" ("customer_id");',
      ]);
      expect(plan.notes.single, contains('rebuilt'));
      expect(plan.notes.single, contains('AUTOINCREMENT'));
      // The comment line is not sent.
      expect(plan.statements.any((s) => s.startsWith('--')), isFalse);
    });

    test('a column added in the same list is carried by no copy', () {
      final plan = buildDdl(d, info, [
        const AddColumn('paid_at', 'text'),
        const ChangeType('legacy_flag', 'text'),
      ]);
      expect(
        plan.statements[1],
        'INSERT INTO "main"."invoices__rebuild" '
        '("id", "customer_id", "status", "legacy_flag") '
        'SELECT "id", "customer_id", "status", "legacy_flag" '
        'FROM "main"."invoices";',
      );
      expect(plan.statements[0], contains('"paid_at" text NULL'));
    });
  });

  group('refusals, on every engine', () {
    for (final d in SqlDialect.values) {
      final info = _info(d);
      void refuses(String why, List<DdlChange> c) => test(
        '${d.label}: $why',
        () => expect(() => buildDdl(d, info, c), throwsA(isA<DbException>())),
      );
      refuses('a column that is not there', [const DropColumn('nope')]);
      refuses('a name taken', [const AddColumn('id', 'int')]);
      refuses('rename onto a name taken', [const RenameColumn('id', 'status')]);
      refuses('rename to itself', [const RenameColumn('id', 'id')]);
      refuses('an empty name', [const AddColumn(' ', 'int')]);
      refuses('an empty type', [const AddColumn('a', '')]);
      refuses('a second statement in a type', [
        const AddColumn('a', 'int; DROP TABLE x'),
      ]);
      refuses('a comment in a type', [const ChangeType('id', 'int -- x')]);
      refuses('a default with a second statement', [
        const AddColumn('a', 'int', defaultValue: "f(); drop table x; g()"),
      ]);
      refuses('the primary key', [const DropIndex('PRIMARY')]);
      refuses('an index that is not there', [const DropIndex('nope')]);
      refuses('an index on no column', [const AddIndex('i', [])]);
      refuses('an index on a column that is not there', [
        const AddIndex('i', ['nope']),
      ]);
      refuses('dropping every column', [
        const DropColumn('id'),
        const DropColumn('customer_id'),
        const DropColumn('status'),
        const DropColumn('legacy_flag'),
      ]);
    }

    test('a quote in a name stays one identifier', () {
      final plan = buildDdl(SqlDialect.postgres, _info(SqlDialect.postgres), [
        const AddColumn('a"b', 'int'),
      ]);
      expect(plan.statements.single, contains('"a""b"'));
    });
  });

  group('defaults', () {
    final d = SqlDialect.postgres;
    test('a number, a keyword, a call and a quoted string stand as typed', () {
      for (final v in [
        '0',
        '-1.5',
        'NULL',
        'CURRENT_TIMESTAMP',
        'now()',
        "'x'",
      ]) {
        expect(ddlDefault(d, v), v);
      }
    });
    test('other text is a string', () {
      expect(ddlDefault(d, "it's"), "E'it''s'");
      expect(ddlDefault(SqlDialect.mysql, 'open'), "'open'");
    });
  });

  group('applying', () {
    test('PostgreSQL: one transaction, a failure rolls back', () async {
      final e = _Engine(SqlDialect.postgres, failAt: 1);
      final plan = buildDdl(SqlDialect.postgres, _info(SqlDialect.postgres), [
        const AddColumn('a', 'int'),
        const AddColumn('b', 'int'),
      ]);
      final out = await applyDdl(e, plan);
      expect(e.transactions, hasLength(1));
      expect(out.ok, isFalse);
      expect(out.rolledBack, isTrue);
      expect(out.message, startsWith('Nothing was changed'));
    });

    test(
      'MySQL: statements one at a time, and a failure says how far',
      () async {
        final e = _Engine(SqlDialect.mysql, failAt: 1);
        final plan = buildDdl(SqlDialect.mysql, _info(SqlDialect.mysql), [
          const AddColumn('a', 'int'),
          const AddColumn('b', 'int'),
          const AddColumn('c', 'int'),
        ]);
        final out = await applyDdl(e, plan);
        expect(e.ran, hasLength(2));
        expect(e.transactions, isEmpty);
        expect(out.applied, 1);
        expect(out.total, 3);
        expect(out.rolledBack, isFalse);
        expect(out.message, contains('1 of 3 statements were made'));
        expect(out.message, contains('They stay'));
      },
    );

    test('MySQL: the first statement failing changes nothing', () async {
      final e = _Engine(SqlDialect.mysql, failAt: 0);
      final plan = buildDdl(SqlDialect.mysql, _info(SqlDialect.mysql), [
        const AddColumn('a', 'int'),
        const AddColumn('b', 'int'),
      ]);
      final out = await applyDdl(e, plan);
      expect(out.message, startsWith('Nothing was changed: statement 1'));
    });

    test('a clean run says how many', () async {
      final e = _Engine(SqlDialect.sqlite);
      final plan = buildDdl(SqlDialect.sqlite, _info(SqlDialect.sqlite), [
        const AddColumn('a', 'int'),
      ]);
      final out = await applyDdl(e, plan);
      expect(out.ok, isTrue);
      expect(out.message, 'Applied 1 statement.');
      expect(e.transactions.single, plan.statements);
    });
  });
}

class _Engine implements SqlEngine {
  _Engine(this.dialect, {this.failAt});

  @override
  final SqlDialect dialect;
  final int? failAt;
  final ran = <String>[];
  final transactions = <List<String>>[];

  @override
  Future<List<SqlResultSet>> run(String sql, {int maxRows = 1000}) async {
    if (failAt == ran.length) {
      ran.add(sql);
      throw const DbException('boom');
    }
    ran.add(sql);
    return [const SqlResultSet()];
  }

  @override
  Future<void> runInTransaction(List<String> statements) async {
    transactions.add(statements);
    if (failAt != null) throw const DbException('boom');
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}
