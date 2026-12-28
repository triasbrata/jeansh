// A profile is a separate world on this device: its own hosts, SSH keys,
// known hosts and workspaces. Settings are shared by all of them.

import 'profile_look.dart';

export 'profile_look.dart';

/// The profile every install starts with, and the one everything saved before
/// profiles belongs to: a saved item with no profile id is in it.
const defaultProfileId = 'personal';

class Profile {
  const Profile({
    required this.id,
    required this.name,
    this._colour = ProfileColour.blue,
    this._look,
  });

  static const personal = Profile(id: defaultProfileId, name: 'Personal');

  final String id;
  final String name;
  final ProfileColour _colour;
  final ProfileLook? _look;

  /// A profile saved before looks, or made with a colour alone, is one dot on
  /// that colour.
  ProfileLook get look => _look ?? ProfileLook(preset: _colour);

  /// The main colour: what its dot and accents are drawn in.
  ProfileColour get colour => look.main;

  Profile copyWith({String? name, ProfileLook? look}) =>
      Profile(id: id, name: name ?? this.name, look: look ?? this.look);

  Map<String, dynamic> toJson() => {
    'id': id,
    'name': name,
    'colour': look.preset.name,
    'look': look.toJson(),
  };

  factory Profile.fromJson(Map<String, dynamic> json) => Profile(
    id: json['id'] as String,
    name: json['name'] as String? ?? '',
    look: ProfileLook.fromJson(
      ProfileColour.presets.firstWhere(
        (colour) => colour.name == json['colour'],
        orElse: () => ProfileColour.blue,
      ),
      json['look'],
    ),
  );
}
