// A profile is a separate world on this device: its own hosts, SSH keys,
// known hosts and workspaces. Settings are shared by all of them.

/// The profile every install starts with, and the one everything saved before
/// profiles belongs to: a saved item with no profile id is in it.
const defaultProfileId = 'personal';

/// The colours a profile's dot can be. What each looks like is the UI's.
enum ProfileColour {
  blue,
  green,
  orange,
  pink,
  purple,
  teal,
  amber,
  magenta,
  slate,
  cyan,
}

class Profile {
  const Profile({
    required this.id,
    required this.name,
    this.colour = ProfileColour.blue,
  });

  static const personal = Profile(id: defaultProfileId, name: 'Personal');

  final String id;
  final String name;
  final ProfileColour colour;

  Profile copyWith({String? name, ProfileColour? colour}) =>
      Profile(id: id, name: name ?? this.name, colour: colour ?? this.colour);

  Map<String, dynamic> toJson() => {
    'id': id,
    'name': name,
    'colour': colour.name,
  };

  factory Profile.fromJson(Map<String, dynamic> json) => Profile(
    id: json['id'] as String,
    name: json['name'] as String? ?? '',
    colour: ProfileColour.values.firstWhere(
      (colour) => colour.name == json['colour'],
      orElse: () => ProfileColour.blue,
    ),
  );
}
