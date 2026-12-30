import 'package:sshbox/src/models/host_profile.dart';
import 'package:sshbox/src/session/session_manager.dart';
import 'package:sshbox/src/session/terminal_session.dart';
import 'package:sshbox/src/ui/v2/right_panel.dart';

/// The right panel stands beside a tab alone (#1138). Where the one showing
/// has none, opens [openLooseFile]'s.
void aTabBeside(SessionManager sessions, HostProfile host) {
  if (panelShowing(sessions) == PanelOffer.none) openLooseFile(sessions, host);
}

/// A tab with the panel that Files follows nowhere: a file of no project, on
/// a connection for files alone, so that no terminal's folder is followed
/// either.
void openLooseFile(SessionManager sessions, HostProfile host) {
  var files = sessions.sessions
      .where((s) => s.filesOnly && s.host.id == host.id)
      .firstOrNull;
  if (files == null) {
    files = sessions.create(
      host,
      transport: (_, _) => _NoShell(),
      filesOnly: true,
    );
    sessions.add(files);
  }
  sessions.openFile(files.id, '/outside/every/project.txt');
}

class _NoShell implements SessionTransport {
  @override
  dynamic noSuchMethod(Invocation invocation) => null;
}
