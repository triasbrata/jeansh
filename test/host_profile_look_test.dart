import 'package:flutter_test/flutter_test.dart';
import 'package:sshbox/src/models/host_profile.dart';
import 'package:sshbox/src/models/profile.dart';

const _host = HostProfile(id: '1', label: 'box', host: 'h', username: 'u');

void main() {
  test("a host's environment and colour are saved, read and copied", () {
    final host = _host.copyWith(
      environment: HostEnvironment.staging,
      spaceColour: ProfileColour.green,
    );
    final read = HostProfile.fromJson(host.toJson());
    expect(read.environment, HostEnvironment.staging);
    expect(read.spaceColour, ProfileColour.green);
    final copy = read.copyWith(id: '2');
    expect(copy.environment, HostEnvironment.staging);
    expect(copy.spaceColour, ProfileColour.green);
  });

  test('a host saved before them, or with a value this build does not '
      'know, has none', () {
    expect(_host.toJson().containsKey('environment'), isFalse);
    expect(_host.toJson().containsKey('spaceColour'), isFalse);
    final read = HostProfile.fromJson({
      ..._host.toJson(),
      'environment': 'moon',
      'spaceColour': 'ultraviolet',
    });
    expect(read.environment, isNull);
    expect(read.spaceColour, isNull);
  });
}
