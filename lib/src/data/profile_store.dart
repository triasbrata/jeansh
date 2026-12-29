import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../models/profile.dart';

export '../models/profile.dart';

/// The profiles, and which one is showing. The choice is the app's, not a
/// window's.
///
/// Nothing saved before profiles is rewritten for them: a host, database or
/// port forward with no profile id is Personal's, and Personal's known hosts
/// stay where they were.
class ProfileStore extends ChangeNotifier {
  static const storageKey = 'sshbox.profiles.v1';

  List<Profile> _profiles = const [Profile.personal];
  String _activeId = defaultProfileId;
  final _drags = ValueNotifier(0);

  /// The store's changes and a look as it is dragged: what draws the look or
  /// its colour listens to this, so a drag builds nothing else again.
  late final Listenable live = Listenable.merge([this, _drags]);

  List<Profile> get profiles => List.unmodifiable(_profiles);

  String get activeId => _activeId;

  Profile get active =>
      _profiles.firstWhere((profile) => profile.id == _activeId);

  /// Whether something saved under [profileId] belongs on screen now.
  bool shows(String? profileId) => (profileId ?? defaultProfileId) == _activeId;

  /// The profile id a new saved item is given: none for Personal, as
  /// everything before profiles has none.
  String? get stamp => _activeId == defaultProfileId ? null : _activeId;

  Future<void> load() async {
    final prefs = await SharedPreferences.getInstance();
    _profiles = const [Profile.personal];
    _activeId = defaultProfileId;
    try {
      final saved = jsonDecode(
        prefs.getString(storageKey) ?? '{}',
      ) as Map<String, dynamic>;
      final profiles = [
        for (final json in saved['profiles'] as List? ?? const [])
          Profile.fromJson(json as Map<String, dynamic>),
      ];
      if (profiles.isNotEmpty) {
        _profiles = profiles;
        _activeId = profiles.any((p) => p.id == saved['active'])
            ? saved['active'] as String
            : profiles.first.id;
      }
    } on FormatException {
      // A corrupt blob costs the other profiles their names, not the app.
    } on TypeError {
      // The same.
    }
    notifyListeners();
  }

  Future<void> _changed() async {
    notifyListeners();
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(
      storageKey,
      jsonEncode({
        'active': _activeId,
        'profiles': [for (final profile in _profiles) profile.toJson()],
      }),
    );
  }

  /// Adds a profile and shows it.
  /// [look] in place of [colour] alone, where one was made.
  Future<Profile> create(
    String name,
    ProfileColour colour, {
    ProfileLook? look,
  }) async {
    final profile = Profile(
      id: 'p${DateTime.now().microsecondsSinceEpoch}',
      name: name.trim(),
      colour: colour,
      look: look,
    );
    _profiles = [..._profiles, profile];
    _activeId = profile.id;
    await _changed();
    return profile;
  }

  Future<void> _replace(
    String id,
    Profile Function(Profile) change, {
    bool save = true,
  }) async {
    _profiles = [
      for (final profile in _profiles)
        profile.id == id ? change(profile) : profile,
    ];
    if (!save) {
      _drags.value++;
      return;
    }
    await _changed();
  }

  /// Whether a profile other than [except] is called [name] already, however
  /// it is cased.
  bool nameTaken(String name, {String? except}) => _profiles.any(
    (p) => p.id != except && p.name.toLowerCase() == name.trim().toLowerCase(),
  );

  /// A blank name keeps the old one.
  Future<void> rename(String id, String name) async {
    if (name.trim().isEmpty) return;
    await _replace(id, (p) => p.copyWith(name: name.trim()));
  }

  /// One dot of [colour], as the profile menu and a new profile pick one:
  /// the strength and the grain stay.
  Future<void> setColour(String id, ProfileColour colour) => _replace(
    id,
    (p) => p.copyWith(
      look: ProfileLook(
        preset: colour,
        strength: p.look.strength,
        grain: p.look.grain,
      ),
    ),
  );

  /// [save] false while a drag goes on: it shows at once through [live] alone,
  /// and is written when the drag ends.
  Future<void> setLook(String id, ProfileLook look, {bool save = true}) =>
      _replace(id, (p) => p.copyWith(look: look), save: save);

  Future<void> select(String id) async {
    if (id == _activeId || !_profiles.any((p) => p.id == id)) return;
    _activeId = id;
    await _changed();
  }

  /// Takes [id] off the list, never the last one. What it held is
  /// `deleteProfile`'s to remove.
  Future<void> remove(String id) async {
    if (_profiles.length < 2) return;
    _profiles = [
      for (final profile in _profiles)
        if (profile.id != id) profile,
    ];
    if (_activeId == id) _activeId = _profiles.first.id;
    await _changed();
  }

  @visibleForTesting
  void reset() {
    _profiles = const [Profile.personal];
    _activeId = defaultProfileId;
    notifyListeners();
  }
}

final profileStore = ProfileStore();
