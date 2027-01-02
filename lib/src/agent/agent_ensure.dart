// ignore_for_file: sort_child_properties_last

import 'dart:async';
import 'dart:convert';
import 'dart:io' show Platform;
import 'dart:typed_data';

import 'package:flutter/material.dart';

import '../app_name.dart';
import '../data/known_host_store.dart';
import '../files/file_browser.dart' show formatBytes;
import '../models/host_profile.dart';
import '../session/local_transport.dart';
import '../session/session_manager.dart';
import '../telemetry/app_log.dart';
import '../ui/termul/components.dart';
import '../ui/toast.dart';
import 'agent_install.dart';
import 'agent_windows.dart';

/// [AgentRemote] over a live session: commands on an exec channel beside the
/// shell, files over the session's SFTP.
class LiveAgentRemote implements AgentRemote, RemoteFiles {
  LiveAgentRemote(this.session);
  final LiveSession session;

  @override
  Future<String> exec(
    String command, {
    String stdin = '',
    Duration timeout = const Duration(seconds: 150),
    // Closes the channel of a command nobody waits for any more.
    Future<void>? end,
  }) async {
    final channel = await session.openChannel(command);
    final output = StringBuffer();
    // One decoder for the whole answer: a letter of more than one byte may be
    // cut between two pieces.
    final decoder = const Utf8Decoder(allowMalformed: true)
        .startChunkedConversion(StringConversionSink.fromStringSink(output));
    final done = Completer<void>();
    void finish([Object? _]) {
      if (!done.isCompleted) done.complete();
    }

    final sub = channel.output.listen(
      decoder.add,
      onDone: finish,
      onError: finish,
    );
    try {
      if (stdin.isNotEmpty) {
        channel.write(Uint8List.fromList(utf8.encode(stdin)));
      }
      await Future.any([done.future, ?end]).timeout(timeout);
    } on TimeoutException {
      throw const AgentInstallException('The host did not answer in time.');
    } finally {
      unawaited(sub.cancel());
      channel.close();
    }
    // What a letter cut off at the very end leaves.
    decoder.close();
    return output.toString();
  }

  @override
  Future<String> home() => session.fileBrowser.resolveHome();

  @override
  Future<void> upload(String localPath, String remotePath) =>
      session.fileBrowser.upload(localPath, remotePath);

  @override
  Future<bool> exists(String path) async =>
      await session.fileBrowser.stat(path) != null;

  @override
  Future<void> mkdir(String path) => session.fileBrowser.makeDirectory(path);

  @override
  Future<void> remove(String path) => session.fileBrowser.delete(path);

  @override
  Future<void> rename(String from, String to) =>
      session.fileBrowser.rename(from, to);
}

/// Replaced by tests, which have no known-hosts store.
@visibleForTesting
Future<List<KnownHost>> Function(HostProfile host)? agentPinsFor;

/// What a yes to the install on this machine is kept under: the login alone,
/// there being no address to reach and no host key to pin.
@visibleForTesting
String localAgentTrustKey(String username) => '$username@this-machine';

Future<String?> _trustKey(HostProfile host) async {
  if (host.id == localHostId) return localAgentTrustKey(host.username);
  final pins = await (agentPinsFor ?? KnownHostStore().pinsFor)(host);
  return agentTrustKey(
    username: host.username,
    address: host.host,
    port: host.port,
    fingerprints: [for (final p in pins) p.fingerprint],
  );
}

/// Makes sure jeansh-agent is on [session]'s host, for Chat and Agent mode:
/// finds what is there, asks once before the first install, installs, and
/// updates a stale one with only a notice. Never throws; says why in
/// [AgentInstall.message].
///
/// [ui] is a card of the app that asks the question and shows the install,
/// in place of the dialog; with it, a no is not remembered, and stopping the
/// install takes its temp files off the host and its yes back. [release],
/// [installer] and [consent] are only for tests.
Future<AgentInstall> ensureAgent(
  LiveSession session, {
  required BuildContext ctx,
  @visibleForTesting AgentRelease? release,
  @visibleForTesting AgentInstaller? installer,
  @visibleForTesting AgentConsent? consent,
  @visibleForTesting bool? windows,
  @visibleForTesting WindowsAgentInstaller? winInstaller,
  @visibleForTesting WindowsSshAgentInstaller? winSshInstaller,
  AgentInstallUi? ui,
}) async {
  final store = consent ?? agentConsent;
  final host = session.host;
  if (wslDistroOf(host.id) != null) {
    return const AgentInstall.failed(
      'jeansh-agent is not installed inside a WSL distro from here. Add the '
      'distro as an SSH host with Agent mode instead.',
    );
  }
  final rel = release ?? currentAgentRelease();
  if (rel == null) {
    return const AgentInstall.failed(
      'This build has no release version to match jeansh-agent to.',
    );
  }
  if (host.id == localHostId && (windows ?? Platform.isWindows)) {
    return _ensureWindows(
      session,
      ctx: ctx,
      release: rel,
      installer:
          winInstaller ??
          WindowsAgentInstaller(place: WindowsAgentPlace(), release: rel),
      consent: store,
      ui: ui,
    );
  }
  // A Windows machine over SSH has no sh and no uname: told apart by the
  // way its SFTP names the home folder, `/C:/Users/me`.
  final windowsSsh =
      winSshInstaller ??
      (installer == null && !isLocalHostId(host.id)
          ? await _probeWindowsSsh(session, rel)
          : null);
  if (windowsSsh != null) {
    if (!ctx.mounted) return const AgentInstall.declined();
    return _ensureWindowsSsh(
      session,
      ctx: ctx,
      release: rel,
      installer: windowsSsh,
      consent: store,
      ui: ui,
    );
  }
  final worker =
      installer ??
      AgentInstaller(remote: LiveAgentRemote(session), release: rel);
  String? accepted;
  try {
    final seen = await worker.inspect();
    final key = await _trustKey(host);
    final action = decideAgentAction(
      installed: seen.installed,
      wanted: rel.version,
      consented: key != null && store.accepted(key),
    );
    appLog.add('agent install: ${action.name}');
    switch (action) {
      case AgentAction.none:
        await store.record(host.id, seen.installed);
        return AgentInstall.installed(
          path: await _path(worker),
          version: seen.installed!,
        );
      case AgentAction.ask:
        if (ui == null && key != null && store.declinedThisRun(key)) {
          return const AgentInstall.declined();
        }
        if (!ctx.mounted) return const AgentInstall.declined();
        final size = await worker.sizeOf(seen.target);
        if (!ctx.mounted) return const AgentInstall.declined();
        final yes = ui != null
            ? await ui.ask(
                hostName: host.displayName,
                target: seen.target,
                size: size,
                local: host.id == localHostId,
              )
            : await askAgentInstall(
                ctx,
                hostName: host.displayName,
                target: seen.target,
                size: size,
                local: host.id == localHostId,
              );
        if (yes != true) {
          if (key != null && ui == null) store.decline(key);
          return const AgentInstall.declined();
        }
        if (key != null) {
          await store.accept(key);
          accepted = key;
        }
        await worker.install(seen.target, ui: ui);
      case AgentAction.install:
        await worker.install(seen.target, ui: ui);
      case AgentAction.update:
        await worker.install(seen.target, ui: ui);
    }
    ui?.step(AgentStep.start);
    final now = await worker.installedVersion();
    if (now == null) {
      return const AgentInstall.failed(
        'It was installed, but the host will not run it.',
      );
    }
    await store.record(host.id, now);
    if (action == AgentAction.update && ctx.mounted) {
      showToast(
        ctx,
        'jeansh-agent updated to $now on ${host.displayName}',
        logAs: 'agent updated',
      );
    }
    return AgentInstall.installed(
      path: await _path(worker),
      version: now,
      updated: action == AgentAction.update,
    );
  } on AgentInstallCancelled {
    appLog.add('agent install: stopped');
    await worker.clean();
    if (accepted != null) await store.forget(accepted);
    return const AgentInstall.declined();
  } on AgentInstallException catch (error) {
    appLog.add('agent install: failed');
    return AgentInstall.failed(error.message);
  } catch (_) {
    appLog.add('agent install: failed');
    return const AgentInstall.failed('Could not reach the host to install it.');
  }
}

Future<WindowsSshAgentInstaller?> _probeWindowsSsh(
  LiveSession session,
  AgentRelease release,
) async {
  if (!session.canBrowseFiles) return null;
  try {
    final remote = LiveAgentRemote(session);
    if (!isWindowsSftpHome(await remote.home())) return null;
    final seen = await WindowsSshAgentInstaller.archOf(remote);
    return WindowsSshAgentInstaller(
      remote: remote,
      files: remote,
      release: release,
      arch: seen.arch,
      archSaid: seen.said,
    );
  } catch (_) {
    return null;
  }
}

/// A Windows machine over SSH: the same question, once, and the same update
/// without one; the install goes over SFTP and is moved into place by
/// `cmd /c`. Its agent is run by a relative path, arguments on stdin.
Future<AgentInstall> _ensureWindowsSsh(
  LiveSession session, {
  required BuildContext ctx,
  required AgentRelease release,
  required WindowsSshAgentInstaller installer,
  required AgentConsent consent,
  AgentInstallUi? ui,
}) async {
  final target = installer.target;
  if (target == null) {
    final said = installer.archSaid.replaceAll(RegExp(r'[^\w =.:,-]'), '?');
    return AgentInstall.failed(
      'jeansh-agent is built for 64-bit Windows, Intel or ARM, only'
      '${said.isEmpty ? '' : ' (the host said "$said")'}.',
    );
  }
  final host = session.host;
  try {
    session.agentWindowsSsh = true;
    final installed = await installer.installedVersion();
    final key = await _trustKey(host);
    final action = decideAgentAction(
      installed: installed,
      wanted: release.version,
      consented: key != null && consent.accepted(key),
    );
    appLog.add('agent install: ${action.name}');
    switch (action) {
      case AgentAction.none:
        break;
      case AgentAction.ask:
        if (ui == null && key != null && consent.declinedThisRun(key)) {
          session.agentWindowsSsh = false;
          return const AgentInstall.declined();
        }
        final size = await installer.sizeOf(target);
        if (!ctx.mounted) return const AgentInstall.declined();
        const where = r'AppData\Local\jeansh in your profile folder';
        final yes = ui != null
            ? await ui.ask(
                hostName: host.displayName,
                target: target,
                size: size,
                windowsDir: where,
              )
            : await askAgentInstall(
                ctx,
                hostName: host.displayName,
                target: target,
                size: size,
                windowsDir: where,
              );
        if (yes != true) {
          if (key != null && ui == null) consent.decline(key);
          session.agentWindowsSsh = false;
          return const AgentInstall.declined();
        }
        if (key != null) await consent.accept(key);
        await installer.install(target);
      case AgentAction.install || AgentAction.update:
        await installer.install(target);
    }
    final now = await installer.installedVersion();
    if (now == null) {
      session.agentWindowsSsh = false;
      return const AgentInstall.failed(
        'It was installed, but the host will not run it.',
      );
    }
    await consent.record(host.id, now);
    if (action == AgentAction.update && ctx.mounted) {
      showToast(
        ctx,
        'jeansh-agent updated to $now on ${host.displayName}',
        logAs: 'agent updated',
      );
    }
    return AgentInstall.installed(
      path: WindowsSshAgentInstaller.exe,
      version: now,
      updated: action == AgentAction.update,
    );
  } on AgentInstallException catch (error) {
    session.agentWindowsSsh = false;
    appLog.add('agent install: failed');
    return AgentInstall.failed(error.message);
  } catch (_) {
    session.agentWindowsSsh = false;
    appLog.add('agent install: failed');
    return const AgentInstall.failed('Could not reach the host to install it.');
  }
}

/// This Windows machine: the app downloads, checks and places the binary
/// itself, asks the same question once, updates without asking.
Future<AgentInstall> _ensureWindows(
  LiveSession session, {
  required BuildContext ctx,
  required AgentRelease release,
  required WindowsAgentInstaller installer,
  required AgentConsent consent,
  AgentInstallUi? ui,
}) async {
  final target = installer.place.target;
  if (target == null) {
    return const AgentInstall.failed(
      'jeansh-agent is built for 64-bit Windows, Intel or ARM, only.',
    );
  }
  try {
    final installed = await installer.installedVersion();
    final key = localAgentTrustKey(session.host.username);
    final action = decideAgentAction(
      installed: installed,
      wanted: release.version,
      consented: consent.accepted(key),
    );
    appLog.add('agent install: ${action.name}');
    switch (action) {
      case AgentAction.none:
        break;
      case AgentAction.ask:
        if (ui == null && consent.declinedThisRun(key)) {
          return const AgentInstall.declined();
        }
        final size = await installer.sizeOf(target);
        if (!ctx.mounted) return const AgentInstall.declined();
        final yes = ui != null
            ? await ui.ask(
                hostName: session.host.displayName,
                target: target,
                size: size,
                local: true,
                windowsDir: installer.place.dir,
              )
            : await askAgentInstall(
                ctx,
                hostName: session.host.displayName,
                target: target,
                size: size,
                local: true,
                windowsDir: installer.place.dir,
              );
        if (yes != true) {
          if (ui == null) consent.decline(key);
          return const AgentInstall.declined();
        }
        await consent.accept(key);
        await installer.install(target);
      case AgentAction.install || AgentAction.update:
        await installer.install(target);
    }
    final now = await installer.installedVersion();
    if (now == null) {
      return const AgentInstall.failed(
        'It was installed, but this machine will not run it.',
      );
    }
    await consent.record(session.host.id, now);
    session.agentExe = installer.place.exe;
    if (action == AgentAction.update && ctx.mounted) {
      showToast(
        ctx,
        'jeansh-agent updated to $now on ${session.host.displayName}',
        logAs: 'agent updated',
      );
    }
    return AgentInstall.installed(
      path: installer.place.exe,
      version: now,
      updated: action == AgentAction.update,
    );
  } on AgentInstallException catch (error) {
    appLog.add('agent install: failed');
    return AgentInstall.failed(error.message);
  } catch (_) {
    appLog.add('agent install: failed');
    return const AgentInstall.failed('Could not set up jeansh-agent here.');
  }
}

Future<String> _path(AgentInstaller worker) async =>
    '${await worker.remote.home()}/.local/share/jeansh/jeansh-agent';

/// The question before the first install on a host: true to install.
Future<bool?> askAgentInstall(
  BuildContext context, {
  required String hostName,
  required AgentTarget target,
  required int? size,
  bool local = false,
  String? windowsDir,
}) => showDialog<bool>(
  context: context,
  barrierDismissible: false,
  builder: (ctx) => TuiDialog(
    title: 'Install jeansh-agent on ${local ? 'this machine' : hostName}?',
    maxWidth: 440,
    child: Text(
      'Chat and Agent mode keep Claude Code running on '
      '${local ? 'this machine, even when $appName is closed,' : 'the server'} '
      'with a small helper, jeansh-agent.\n\n'
      '• Download: ${target.asset}, '
      '${size == null ? 'a few MB' : formatBytes(size)}, from '
      'github.com/triasbrata/sshbox/releases, checked against its SHA-256.\n'
      '${windowsDir != null ? '• Where: $windowsDir, with its state, workspaces and search/history indexes of your conversations beside it.\n' : '• Where: ~/.local/share/jeansh/ in your home folder, only you can run it. No sudo.\n• It stores agent state, conversation indexes and pictures in ~/.local/state/jeansh/ (agents, search, index, pictures) and workspaces in ~/.local/share/jeansh/workspaces.\n'}'
      '• Newer versions install themselves later, with a notice.\n'
      '${local ? '• To remove it, delete ${windowsDir != null ? 'that folder' : '~/.local/share/jeansh/ and ~/.local/state/jeansh/ (agents, search, index, pictures)'}; nothing else is touched.' : '• You can remove it from this host\'s settings.'}',
      style: Theme.of(ctx).textTheme.bodyMedium,
    ),
    actions: [
      TuiButton(
        label: 'Not now',
        variant: TuiButtonVariant.secondary,
        logName: 'Agent install not now',
        onPressed: () => Navigator.pop(ctx, false),
      ),
      TuiButton(
        label: 'Install',
        logName: 'Agent install',
        onPressed: () => Navigator.pop(ctx, true),
      ),
    ],
  ),
);

/// "Remove from server": confirms, with a second box for the workspaces,
/// then removes. True when it did.
Future<bool> removeAgentFromServer(
  BuildContext context,
  LiveSession session, {
  @visibleForTesting AgentInstaller? installer,
  @visibleForTesting AgentConsent? consent,
}) async {
  final store = consent ?? agentConsent;
  var workspaces = false;
  final go = await showDialog<bool>(
    context: context,
    builder: (ctx) => StatefulBuilder(
      builder: (ctx, set) => TuiDialog(
        title: 'Remove jeansh-agent?',
        maxWidth: 480,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                'Removed from ${session.host.displayName}:\n'
                '• Running agents, background daemon and its launchd/systemd service unit\n'
                '• Program and helpers in ~/.local/share/jeansh/ (jeansh-agent, claude-hooks.json, claude-shell.sh, db/bridges)\n'
                '• State, search & history indexes, caches, daemon and provider files in ~/.local/state/jeansh/ (agents, search, index, locks, pictures, signin, daemon.*, providers*)\n'
                '• jeansh-agent hooks in ~/.claude/settings.json\n\n'
                'Kept:\n'
                '• Saved workspaces, prefs, closed tabs and DB grants in ~/.local/share/jeansh/ (workspaces, prefs.json, closed.json, db) — so re-installing restores them unless checked below\n'
                '• Host settings and saved sign-in in ~/.config/jeansh/ (agent.json, claude.env) — so re-installing keeps your host config\n'
                '• Claude Code\'s own files (~/.claude/) and your project folders — never touched',
                style: Theme.of(ctx).textTheme.bodyMedium,
              ),
              const SizedBox(height: 12),
              TuiCheckboxRow(
                value: workspaces,
                onChanged: (v) => set(() => workspaces = v ?? false),
                child: Text(
                  'Also delete saved workspaces, prefs, closed tabs and DB grants (~/.local/share/jeansh/)',
                  style: Theme.of(ctx).textTheme.bodyMedium,
                ),
              ),
            ],
          ),
        ),
        actions: [
          TuiButton(
            label: 'Cancel',
            variant: TuiButtonVariant.secondary,
            logName: 'Agent remove cancel',
            onPressed: () => Navigator.pop(ctx, false),
          ),
          TuiButton(
            label: 'Remove',
            variant: TuiButtonVariant.danger,
            logName: 'Agent remove',
            onPressed: () => Navigator.pop(ctx, true),
          ),
        ],
      ),
    ),
  );
  if (go != true) return false;
  final worker =
      installer ??
      AgentInstaller(
        remote: LiveAgentRemote(session),
        release:
            currentAgentRelease() ??
            const AgentRelease(version: '0.0.0', baseUrl: 'https://invalid/'),
      );
  try {
    await worker.remove(deleteWorkspaces: workspaces);
  } on AgentInstallException catch (error) {
    if (context.mounted) {
      showToast(context, error.message, type: TuiToastType.warning);
    }
    return false;
  } catch (_) {
    if (context.mounted) {
      showToast(
        context,
        'Could not reach the host to remove it.',
        type: TuiToastType.warning,
      );
    }
    return false;
  }
  await store.record(session.host.id, null);
  final key = await _trustKey(session.host);
  if (key != null) await store.forget(key);
  if (context.mounted) {
    showToast(context, 'jeansh-agent removed from ${session.host.displayName}');
  }
  return true;
}

/// The host settings' line: "jeansh-agent: installed, version X" and Remove
/// from server. Nothing at all while no agent is known to be installed there.
class AgentHostRow extends StatelessWidget {
  const AgentHostRow({
    super.key,
    required this.hostId,
    required this.session,
    @visibleForTesting this.consent,
  });

  final String hostId;

  /// The connection Remove goes over; null when there is none, which then
  /// asks the user to connect first.
  final LiveSession? session;
  final AgentConsent? consent;

  @override
  Widget build(BuildContext context) {
    final store = consent ?? agentConsent;
    return ListenableBuilder(
      listenable: store,
      builder: (context, _) {
        final version = store.installedVersion(hostId);
        if (version == null) return const SizedBox.shrink();
        return Padding(
          padding: const EdgeInsets.only(top: 12),
          child: Row(
            children: [
              Expanded(
                child: Text(
                  'jeansh-agent: installed, version $version',
                  style: Theme.of(context).textTheme.bodyMedium,
                ),
              ),
              TuiButton(
                label: 'Remove from server',
                variant: TuiButtonVariant.secondary,
                logName: 'Agent remove from server',
                onPressed: () {
                  final live = session;
                  if (live == null || !live.isConnected) {
                    showToast(
                      context,
                      'Connect to the host first, then remove jeansh-agent.',
                      type: TuiToastType.warning,
                    );
                    return;
                  }
                  unawaited(
                    removeAgentFromServer(context, live, consent: store),
                  );
                },
              ),
            ],
          ),
        );
      },
    );
  }
}
