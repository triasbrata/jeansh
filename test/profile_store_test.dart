import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sshbox/src/data/host_repository.dart';
import 'package:sshbox/src/data/known_host_store.dart';
import 'package:sshbox/src/data/profile_delete.dart';
import 'package:sshbox/src/data/profile_store.dart';
import 'package:sshbox/src/data/secret_store.dart';
import 'package:sshbox/src/db/db_session.dart';
import 'package:sshbox/src/models/forward_setting.dart';
import 'package:sshbox/src/models/host_profile.dart';
import 'package:sshbox/src/session/port_forwards.dart';
import 'package:sshbox/src/session/session_log.dart';

HostProfile host(String id, {String? profileId, String address = 'box'}) =>
    HostProfile(
      id: id,
      label: id,
      host: address,
      username: 'me',
      profileId: profileId,
    );

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    profileStore.reset();
  });
  tearDown(() {
    profileStore.reset();
    sessionLog.entries.clear();
  });

  group('the profiles', () {
    test('a fresh install has Personal alone, and it cannot go', () async {
      await profileStore.load();
      expect(profileStore.profiles.single.name, 'Personal');
      expect(profileStore.activeId, defaultProfileId);
      expect(profileStore.stamp, isNull);
      await profileStore.remove(defaultProfileId);
      expect(profileStore.profiles, hasLength(1));
    });

    test('a new one shows at once, and changes are kept', () async {
      var told = 0;
      void count() => told++;
      profileStore.addListener(count);
      addTearDown(() => profileStore.removeListener(count));

      final work = await profileStore.create(' Work ', ProfileColour.green);
      expect(profileStore.activeId, work.id);
      expect(profileStore.stamp, work.id);
      expect(profileStore.shows(work.id), isTrue);
      expect(profileStore.shows(null), isFalse);

      await profileStore.rename(work.id, '  ');
      await profileStore.rename(work.id, ' Office ');
      await profileStore.setLook(
        work.id,
        const ProfileLook(preset: ProfileColour.pink),
      );
      expect(told, 3);

      await profileStore.load();
      expect(
        [for (final p in profileStore.profiles) p.name],
        ['Personal', 'Office'],
      );
      expect(profileStore.active.colour, ProfileColour.pink);

      await profileStore.select('nobody');
      expect(profileStore.activeId, work.id);
      await profileStore.select(defaultProfileId);
      expect(profileStore.shows(null), isTrue);
      await profileStore.load();
      expect(profileStore.activeId, defaultProfileId);
    });

    test('removing the one showing shows another', () async {
      final work = await profileStore.create('Work', ProfileColour.green);
      await profileStore.remove(work.id);
      expect(profileStore.activeId, defaultProfileId);
      // Personal can go once there is another.
      final other = await profileStore.create('Other', ProfileColour.blue);
      await profileStore.remove(defaultProfileId);
      await profileStore.load();
      expect(profileStore.profiles.single.id, other.id);
      expect(profileStore.activeId, other.id);
    });

    test('what cannot be read leaves Personal', () async {
      for (final blob in [
        'not json',
        '[1]',
        '{"profiles": []}',
        '{"profiles": [{"id": 3}]}',
      ]) {
        SharedPreferences.setMockInitialValues({ProfileStore.storageKey: blob});
        await profileStore.load();
        expect(profileStore.profiles.single.id, defaultProfileId, reason: blob);
        expect(profileStore.activeId, defaultProfileId, reason: blob);
      }
    });

    test('an active profile that is gone falls back to the first, and an '
        'unknown colour to blue', () async {
      SharedPreferences.setMockInitialValues({
        ProfileStore.storageKey: jsonEncode({
          'active': 'gone',
          'profiles': [
            {'id': 'a', 'name': 'A', 'colour': 'mauve'},
          ],
        }),
      });
      await profileStore.load();
      expect(profileStore.activeId, 'a');
      expect(profileStore.active.colour, ProfileColour.blue);
    });
  });

  group('what belongs to a profile', () {
    final repository = HostRepository(InMemorySecretStore());

    test('a host saved before profiles is Personal, unchanged', () async {
      SharedPreferences.setMockInitialValues({
        HostRepository.storageKey: jsonEncode([host('old').toJson()]),
      });
      final old = (await repository.load()).single;
      expect(old.profileId, isNull);
      expect(old.profile, defaultProfileId);
      expect(old.toJson(), isNot(contains('profileId')));
      expect(await repository.inProfile(), hasLength(1));
    });

    test(
      'a new host joins the profile showing, and stays there when edited',
      () async {
        await repository.upsert(host('mine'));
        final work = await profileStore.create('Work', ProfileColour.green);
        await repository.upsert(host('theirs'));

        expect(
          [for (final h in await repository.inProfile()) h.id],
          ['theirs'],
        );
        expect(
          [for (final h in await repository.inProfile(defaultProfileId)) h.id],
          ['mine'],
        );
        expect(await repository.load(), hasLength(2));

        await profileStore.select(defaultProfileId);
        // The editor builds a profile with no profile id.
        await repository.upsert(host('theirs', address: 'moved'));
        final edited = (await repository.inProfile(work.id)).single;
        expect(edited.host, 'moved');
        expect((await repository.inProfile()).single.profileId, isNull);
      },
    );

    test('databases and port forwards keep their profile through JSON', () {
      const db = DbConnection(
        id: 'd',
        kind: DbKind.redis,
        hostId: 'h',
        port: 1,
        profileId: 'w',
      );
      expect(DbConnection.fromJson(db.toJson()).profileId, 'w');
      const forward = ForwardSetting(id: 'f', hostId: 'h', profileId: 'w');
      expect(ForwardSetting.fromJson(forward.toJson()).profileId, 'w');
      expect(
        HostProfile.fromJson(host('h', profileId: 'w').toJson()).profile,
        'w',
      );
    });

    test('each profile pins keys of its own, and a host is checked against '
        "its own profile's", () async {
      SharedPreferences.setMockInitialValues({
        // Pinned by a build from before key types.
        'sshbox.knownhosts.v1': jsonEncode({'box:22': 'SHA256:old'}),
      });
      final personal = KnownHostStore();
      final work = host('w', profileId: 'work');

      // Asked again in Work, though Personal trusts that very key.
      HostKeyCheck? asked;
      expect(
        await personal.trust(work, 'box', 'SHA256:old', (check) async {
          asked = check;
          return true;
        }),
        isTrue,
      );
      expect(asked!.pinned, isNull);
      expect(await personal.pinnedFor(work, 'box'), 'SHA256:old');
      expect(await personal.pinsFor(work), hasLength(1));
      expect(await KnownHostStore('work').pins(), hasLength(1));
      // Writing Work's pins left Personal's old store to be read.
      expect(await personal.pinnedKey('box', 22), 'SHA256:old');
      expect(personal.of(host('p')), same(personal));

      await KnownHostStore('work').clear();
      expect(await KnownHostStore('work').pins(), isEmpty);
      expect(await personal.pins(), hasLength(1));
    });

    test('deleting a profile takes what it held and nothing else', () async {
      final secrets = InMemorySecretStore();
      final repository = HostRepository(secrets);
      final forwards = PortForwards(secrets: secrets);
      await forwards.load();
      final personal = host('mine');
      await repository.upsert(personal);
      final work = await profileStore.create('Work', ProfileColour.green);
      await repository.upsert(host('theirs'));
      final theirs = (await repository.inProfile()).single;
      for (final (id, profile) in [('mine', null), ('theirs', work.id)]) {
        await secrets.write(SecretKeys.password(id), 'pw');
        await secrets.write(DbConnection.passwordKey('db-$id'), 'pw');
        await forwards.save(
          ForwardSetting(id: 'f-$id', hostId: id, profileId: profile),
        );
      }
      await saveDatabases([
        for (final (id, profile) in [('mine', null), ('theirs', work.id)])
          DbConnection(
            id: 'db-$id',
            kind: DbKind.redis,
            hostId: id,
            port: 1,
            profileId: profile,
          ),
      ]);
      await KnownHostStore().trust(personal, 'box', 'a', (_) async => true);
      await KnownHostStore().trust(theirs, 'box', 'b', (_) async => true);
      sessionLog.start(personal);
      sessionLog.toggleSaved(sessionLog.start(theirs));

      final closedHosts = <String>[];
      final closedDbs = <String>[];
      Future<void> delete(String id) => deleteProfile(
        id,
        repository: repository,
        secrets: secrets,
        forwards: forwards,
        onHost: (h) async => closedHosts.add(h.id),
        onDatabase: (db) => closedDbs.add(db.id),
      );
      await delete(work.id);

      expect(closedHosts, ['theirs']);
      expect(closedDbs, ['db-theirs']);
      expect([for (final h in await repository.load()) h.id], ['mine']);
      expect(await secrets.read(SecretKeys.password('theirs')), isNull);
      expect(await secrets.read(DbConnection.passwordKey('db-theirs')), isNull);
      expect([for (final d in await loadDatabases()) d.id], ['db-mine']);
      expect([for (final r in forwards.runs) r.setting.id], ['f-mine']);
      expect(await KnownHostStore(work.id).pins(), isEmpty);
      expect(await KnownHostStore().pins(), hasLength(1));
      expect([for (final e in sessionLog.entries) e.host.id], ['mine']);
      expect(profileStore.profiles.single.id, defaultProfileId);
      expect(await secrets.read(SecretKeys.password('mine')), 'pw');

      // The last one is not to be deleted: nothing of it goes.
      await delete(defaultProfileId);
      expect(await repository.load(), hasLength(1));
      expect(await loadDatabases(), hasLength(1));
      expect(forwards.runs, hasLength(1));
    });
  });
}
