import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sshbox/src/db/mongo_engine.dart';
import 'package:sshbox/src/db/mongo_schema.dart';
import 'package:sshbox/src/db/wire.dart' show DbException;
import 'package:sshbox/src/ui/mongo/mongo_schema_tab.dart';
import 'package:sshbox/src/ui/mongo/mongo_workspace.dart';
import 'package:sshbox/src/ui/termul/components.dart';

import 'support/fake_mongo.dart';

Map<String, Object?> user(
  int i, {
  String? email = 'x',
  String plan = 'free',
  Object? created,
}) => {
  '_id': {r'$oid': i.toRadixString(16).padLeft(24, '0')},
  'email': ?email,
  'plan': plan,
  'createdAt': created ?? {r'$date': '2026-01-01T00:00:00Z'},
  'address': {'city': 'Bandung'},
};

FakeMongo fakeUsers(List<Map<String, Object?>> docs) => FakeMongo({
  'admin': {},
  'shop': {'users': docs},
});

void main() {
  group('analyzeSchema', () {
    test('per field: types with their share, and how often it is missing', () {
      final r = analyzeSchema([
        for (var i = 1; i <= 10; i++)
          user(
            i,
            email: i == 10 ? null : 'a$i@x.id',
            plan: i <= 7 ? 'free' : 'pro',
            created: i == 1 ? 'yesterday' : null,
          ),
      ]);
      expect(r.sampled, 10);
      final f = {for (final f in r.fields) f.path: f};
      expect(f['_id']!.types, {'ObjectId': 10});
      expect(f['email']!.present, 9);
      expect(f['email']!.missing, 1);
      expect(f['email']!.types, {'string': 9});
      expect(f['email']!.missingFilter, {
        'email': {r'$exists': false},
      });
      // created: date in 9 documents, a string in one.
      expect(f['createdAt']!.types, {'date': 9, 'string': 1});
      expect(f['createdAt']!.segments.map((s) => s.label), ['date', 'string']);
      expect(f['createdAt']!.segments.first.filter, {
        'createdAt': {r'$type': 'date'},
      });
      // plan takes two values: its slices are the values.
      expect(f['plan']!.segments.map((s) => (s.label, s.count)), [
        ('"free"', 7),
        ('"pro"', 3),
      ]);
      expect(f['plan']!.segments.first.filter, {'plan': 'free'});
      // email is nearly unique: types, not values.
      expect(f['email']!.values, isEmpty);
      // a field inside an object is listed by its path.
      expect(f['address.city']!.present, 10);
      expect(f['address']!.types, {'object': 10});
    });

    test('an empty sample has no fields; a null is a type of its own', () {
      expect(analyzeSchema([]).fields, isEmpty);
      final r = analyzeSchema([
        {'a': null},
        {'a': 1},
      ]);
      expect(r.fields.single.types, {'null': 1, 'int': 1});
      expect(r.fields.single.segments.first.filter, isNotNull);
    });

    test('every Extended JSON type has its name', () {
      expect(mongoTypeName({r'$numberLong': '5'}), 'long');
      expect(mongoTypeName({r'$numberDecimal': '5'}), 'decimal');
      expect(mongoTypeName(1.5), 'double');
      expect(mongoTypeName([1]), 'array');
      expect(mongoTypeName({'a': 1}), 'object');
      expect(mongoTypeName(true), 'bool');
    });
  });

  test('the sample is an aggregate with \$sample, a read', () async {
    final fake = fakeUsers([for (var i = 1; i <= 5; i++) user(i)]);
    final e = MongoEngine(fake.run, authSource: 'admin');
    final docs = await e.sample('shop', 'users', size: 3);
    expect(docs, hasLength(3));
    final cmd = fake.log.last.$2;
    expect(cmd['aggregate'], 'users');
    expect((cmd['pipeline'] as List).single, {
      r'$sample': {'size': 3},
    });
  });

  group('the Schema tab', () {
    Future<void> open(WidgetTester t, MongoEngine engine) async {
      SharedPreferences.setMockInitialValues({});
      await t.binding.setSurfaceSize(const Size(1200, 1000));
      addTearDown(() => t.binding.setSurfaceSize(null));
      await t.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: MongoWorkspace(engine: engine, prefsKey: 'c1'),
          ),
        ),
      );
      await t.pumpAndSettle();
      await t.tap(find.byKey(const ValueKey('mongo-coll-shop.users')));
      await t.pumpAndSettle();
      await t.tap(find.widgetWithText(TuiButton, 'SCHEMA'));
      await t.pump();
    }

    testWidgets('bars per field, then a slice fills the Documents filter', (
      t,
    ) async {
      final fake = fakeUsers([
        for (var i = 1; i <= 10; i++)
          user(i, email: i == 10 ? null : 'a$i@x.id'),
      ]);
      await open(t, MongoEngine(fake.run, authSource: 'admin'));
      await t.pumpAndSettle();
      expect(find.byKey(const ValueKey('schema-report')), findsOneWidget);
      expect(
        (t.widget<Text>(find.byKey(const ValueKey('schema-note')))).data,
        startsWith('Sample of 10 random documents'),
      );
      expect(find.text('email'), findsOneWidget);
      expect(find.textContaining('string 90%'), findsOneWidget);
      expect(find.textContaining('missing 10%'), findsOneWidget);
      expect(find.textContaining('"free" 100%'), findsOneWidget);

      await t.tap(find.byKey(const ValueKey('schema-email-missing')));
      await t.pumpAndSettle();
      // The Documents tab is back, filtered and run.
      expect(find.byKey(const ValueKey('schema-report')), findsNothing);
      final f = fake.log.lastWhere((c) => c.$2.containsKey('find')).$2;
      expect(f['filter'], {
        'email': {r'$exists': false},
      });
      expect(
        t
            .widget<TextField>(
              find.descendant(
                of: find.byWidgetPredicate(
                  (w) => w is TuiField && w.label == 'Filter',
                ),
                matching: find.byType(TextField),
              ),
            )
            .controller!
            .text,
        contains(r'$exists'),
      );
    });

    testWidgets('shows sampling while it reads', (t) async {
      final gate = Completer0();
      final e = MongoEngine((db, c) async {
        if (c.containsKey('aggregate')) await gate.future;
        return fakeUsers([user(1)]).run(db, c);
      }, authSource: 'admin');
      await open(t, e);
      expect(find.byKey(const ValueKey('schema-sampling')), findsOneWidget);
      expect(find.text('Sampling 1000 documents…'), findsOneWidget);
      gate.complete();
      await t.pumpAndSettle();
      expect(find.byKey(const ValueKey('schema-sampling')), findsNothing);
      expect(find.byKey(const ValueKey('schema-report')), findsOneWidget);
    });

    testWidgets('an empty collection says so', (t) async {
      await open(t, MongoEngine(fakeUsers([]).run, authSource: 'admin'));
      await t.pumpAndSettle();
      expect(find.byKey(const ValueKey('schema-empty')), findsOneWidget);
      expect(find.byKey(const ValueKey('schema-report')), findsNothing);
    });

    testWidgets('an error shows, and Try again reads it again', (t) async {
      var fail = true;
      final fake = fakeUsers([user(1)]);
      final e = MongoEngine((db, c) async {
        if (c.containsKey('aggregate') && fail) {
          throw const DbException('not authorized on shop');
        }
        return fake.run(db, c);
      }, authSource: 'admin');
      await open(t, e);
      await t.pumpAndSettle();
      expect(find.textContaining('not authorized on shop'), findsOneWidget);
      expect(find.byKey(const ValueKey('schema-report')), findsNothing);
      fail = false;
      await t.tap(find.byKey(const ValueKey('schema-retry')));
      await t.pumpAndSettle();
      expect(find.byKey(const ValueKey('schema-report')), findsOneWidget);
    });
  });
}

/// A future to complete by hand.
class Completer0 {
  final _c = Completer<void>();
  Future<void> get future => _c.future;
  void complete() => _c.complete();
}
