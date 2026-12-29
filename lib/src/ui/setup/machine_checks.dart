import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../agent/agent_sign_in.dart';
import '../../agent/machine_checks.dart';
import '../../app_name.dart';
import '../../session/session_manager.dart' show ResumeObserver;
import '../agent/agent_tab_view.dart' show confirmClaudeInstall;
import '../agent/sign_in_flow.dart';
import '../settings_page.dart' show localTmux;
import '../toast.dart';
import '../tui.dart';

/// Whether this machine is ready for agents, and what fixes what is not: see
/// [MachineCheckModel]. The checks run when this is first shown and again
/// when the window takes focus back.
class MachineChecks extends StatefulWidget {
  const MachineChecks({super.key, this.model});

  /// Given by a surface that wants to know [MachineCheckModel.installing], and
  /// then its to dispose. This machine's own where left out.
  final MachineCheckModel? model;

  @override
  State<MachineChecks> createState() => _MachineChecksState();
}

class _MachineChecksState extends State<MachineChecks> {
  late final _model =
      widget.model ??
      MachineCheckModel.local(
        tmux: localTmux.value.path.isEmpty ? null : localTmux.value.path,
      );
  late final _focus = ResumeObserver(() => _model.refresh());

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(_focus);
    _model.refresh();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(_focus);
    if (widget.model == null) _model.dispose();
    super.dispose();
  }

  String get _here => switch (_model.platform) {
    TargetPlatform.macOS => 'this Mac',
    TargetPlatform.windows => 'this PC',
    _ => 'this computer',
  };

  Future<void> _install() async {
    final ok = await confirmClaudeInstall(
      context,
      host: _here,
      windows: _model.windows,
      where: 'It runs in the background; this row says when it is done.',
    );
    if (ok && mounted) unawaited(_model.install());
  }

  void _copy() {
    unawaited(Clipboard.setData(ClipboardData(text: _model.tmuxInstall)));
    showToast(context, 'Command copied');
  }

  Widget _button(String label, String logName, VoidCallback onPressed) =>
      TuiButton(
        label: label,
        logName: logName,
        variant: TuiButtonVariant.secondary,
        size: TuiButtonSize.small,
        focusable: true,
        onPressed: onPressed,
      );

  Widget _claudeRow() {
    final install = _button('Install', 'Setup install claude', _install);
    return switch (_model.claude) {
      CheckState.checking => const TuiCheckRow(
        mark: TuiCheckMark.busy,
        label: 'Looking for Claude Code…',
      ),
      CheckState.installing => const TuiCheckRow(
        mark: TuiCheckMark.busy,
        label: 'Installing Claude Code…',
      ),
      CheckState.found => TuiCheckRow(
        mark: TuiCheckMark.ok,
        label: 'Claude Code ${_model.claudeVersion}',
        note: 'found',
      ),
      CheckState.missing => TuiCheckRow(
        mark: _model.installFailed ? TuiCheckMark.failed : TuiCheckMark.missing,
        label: _model.installFailed
            ? 'Claude Code did not install'
            : 'Claude Code: Not installed',
        action: install,
      ),
      CheckState.failed => const TuiCheckRow(
        mark: TuiCheckMark.failed,
        label: 'Could not check Claude Code',
      ),
    };
  }

  List<Widget> _authRows() {
    final login = _model.login;
    if (login.phase == SignInPhase.running) {
      return [
        const TuiCheckRow(
          mark: TuiCheckMark.busy,
          label: 'Signing in to Claude…',
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(34, 4, 8, 8),
          child: SignInFlow(signIn: login),
        ),
      ];
    }
    return [
      switch (_model.auth) {
        CheckState.found => const TuiCheckRow(
          mark: TuiCheckMark.ok,
          label: 'Signed in to Claude',
        ),
        CheckState.missing => TuiCheckRow(
          mark: login.phase == SignInPhase.failed
              ? TuiCheckMark.failed
              : TuiCheckMark.missing,
          label: 'Not signed in to Claude',
          action: _button(
            'Sign in',
            'Setup sign in',
            () => unawaited(_model.signIn()),
          ),
        ),
        CheckState.failed => const TuiCheckRow(
          mark: TuiCheckMark.failed,
          label: 'Could not check sign-in',
        ),
        _ => const TuiCheckRow(
          mark: TuiCheckMark.busy,
          label: 'Checking sign-in…',
        ),
      },
      if (login.phase == SignInPhase.failed && _model.auth != CheckState.found)
        Padding(
          padding: const EdgeInsets.fromLTRB(34, 0, 8, 4),
          child: TuiText(login.reason ?? '', tone: TuiTextTone.muted, size: 12),
        ),
    ];
  }

  Widget _tmuxRow() => switch (_model.tmux) {
    CheckState.found => TuiCheckRow(
      mark: TuiCheckMark.ok,
      label: 'tmux ${_model.tmuxVersion}',
      note: 'found',
    ),
    CheckState.missing => TuiCheckRow(
      mark: TuiCheckMark.missing,
      label: 'tmux not installed: terminals end when $appName closes',
      action: _button('Copy command', 'Setup copy tmux command', _copy),
    ),
    CheckState.failed => const TuiCheckRow(
      mark: TuiCheckMark.failed,
      label: 'Could not check tmux',
    ),
    _ => const TuiCheckRow(mark: TuiCheckMark.busy, label: 'Looking for tmux…'),
  };

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: Listenable.merge([_model, _model.login]),
    builder: (context, _) => Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        TuiSectionLabel(
          _model.checking ? 'Checking $_here…' : 'Found on $_here',
          caps: true,
        ),
        const SizedBox(height: 6),
        _claudeRow(),
        if (_model.showAuth) ..._authRows(),
        if (_model.showTmux) _tmuxRow(),
      ],
    ),
  );
}
