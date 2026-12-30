/// The question a connect asks for a password or a key that is not saved: see
/// `secret_ask.dart`. Drawn in the connect sheet, or in one of its own.
library;

import 'dart:async';

import 'package:dartssh2/dartssh2.dart' show SSHKeyPair;
import 'package:flutter/foundation.dart' show compute;
import 'package:flutter/material.dart';

import '../session/secret_ask.dart';
import 'host_edit_page.dart' show SecretField, pickPrivateKeyFile;
import 'tui.dart';

/// Why [pem] does not open with [passphrase], or null when it does.
String? keyProblem(String pem, String passphrase) {
  try {
    final locked = SSHKeyPair.isEncryptedPem(pem);
    if (locked && passphrase.isEmpty) {
      return 'This key is encrypted. Enter its passphrase.';
    }
    SSHKeyPair.fromPem(pem, locked ? passphrase : null);
    return null;
  } on Object {
    // What was wrong is never quoted: it is a key or a passphrase.
    return passphrase.isEmpty
        ? "Couldn't read this key. It must be an OpenSSH or PEM private key."
        : "Couldn't open the key with that passphrase.";
  }
}

/// [keyProblem] on an isolate of its own: a key with many rounds takes
/// seconds to open, which the interface's thread must not wait for. A test
/// sets its own.
Future<String?> Function(String pem, String passphrase) checkKey =
    keyProblemAside;

Future<String?> keyProblemAside(String pem, String passphrase) =>
    compute(_keyProblemOf, (pem, passphrase));

String? _keyProblemOf((String, String) key) => keyProblem(key.$1, key.$2);

/// [onAnswer] gets what was typed, or null on Cancel.
class SecretPrompt extends StatefulWidget {
  const SecretPrompt({super.key, required this.ask, required this.onAnswer});

  final SecretAsk ask;
  final void Function(SecretAnswer? answer) onAnswer;

  @override
  State<SecretPrompt> createState() => _SecretPromptState();
}

class _SecretPromptState extends State<SecretPrompt> {
  final _value = TextEditingController();
  final _passphrase = TextEditingController();
  var _save = true;
  String? _problem;

  /// The key is being opened with what was typed.
  var _checking = false;

  /// Answers once: a question cancelled, swiped or taken away is still drawn
  /// while it slides off, and nothing is waiting for it then.
  void _answer(SecretAnswer? answer) {
    if (ModalRoute.of(context)?.isActive ?? true) widget.onAnswer(answer);
  }

  SecretAsk get _ask => widget.ask;

  @override
  void dispose() {
    _value.dispose();
    _passphrase.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    final value = _value.text;
    final passphrase = _passphrase.text;
    if (value.trim().isEmpty || _checking) return;
    final key = switch (_ask.kind) {
      SecretKind.privateKey => (value, passphrase),
      SecretKind.passphrase => (_ask.pem, value),
      _ => null,
    };
    if (key != null) {
      setState(() {
        _checking = true;
        _problem = null;
      });
      final problem = await checkKey(key.$1, key.$2);
      // Cancelled, or gone, while it was being opened.
      if (!mounted) return;
      setState(() {
        _checking = false;
        _problem = problem;
      });
      if (problem != null) return;
    }
    _answer(SecretAnswer(value, passphrase: passphrase, save: _save));
  }

  Future<void> _choose() async {
    final key = await pickPrivateKeyFile(context);
    if (key != null && mounted) _value.text = key;
  }

  @override
  Widget build(BuildContext context) {
    final host = _ask.host;
    final db = _ask.db;
    final name = host?.displayName ?? db!.displayName(null);
    final where = host != null
        ? '${host.username}@${host.host}:${host.port}'
        : '${db!.user.isEmpty ? db.kind.user : db.user}@${db.address}:${db.port}';
    final key = _ask.kind == SecretKind.privateKey;
    return TuiSheet(
      flexibleChild: true,
      title: switch (_ask.kind) {
        SecretKind.privateKey => 'Private key for $name',
        SecretKind.passphrase => 'Passphrase for the key of $name',
        _ => 'Password for $name',
      },
      message: _ask.via.isNotEmpty
          ? '$where · jump host on the way to ${_ask.via}'
          : _ask.through.isNotEmpty
          ? '$where · through ${_ask.through}'
          : where,
      detail: _ask.wrong
          ? 'The server did not accept what was typed. Try again.'
          : null,
      actions: [
        TuiButton(
          label: 'Cancel',
          logName: 'Cancel',
          variant: TuiButtonVariant.secondary,
          onPressed: () => _answer(null),
        ),
        TuiButton(
          label: _checking ? 'Checking…' : 'Connect',
          logName: 'Connect',
          leading: _checking
              ? const TuiSpinner(size: 14, tone: TuiProgressTone.accent)
              : null,
          onPressed: _checking ? null : () => unawaited(_submit()),
        ),
      ],
      child: TuiDialogScroll(
        child: _fields(key),
      ),
    );
  }

  Widget _fields(bool key) => Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        spacing: 12,
        children: [
          if (key) ...[
            TuiField(
              label: 'Private key (OpenSSH or PEM)',
              controller: _value,
              maxLines: 6,
              minLines: 3,
              autocorrect: false,
              enableSuggestions: false,
              enableIMEPersonalizedLearning: false,
              errorText: _problem,
            ),
            TuiButton(
              label: 'Choose file',
              logName: 'Choose file',
              variant: TuiButtonVariant.secondary,
              onPressed: _choose,
            ),
            SecretField(
              controller: _passphrase,
              label: 'Key passphrase',
              what: 'passphrase',
              helper: 'Only when the key is encrypted.',
            ),
          ] else
            SecretField(
              controller: _value,
              label: _ask.kind == SecretKind.passphrase
                  ? 'Key passphrase'
                  : 'Password',
              what: _ask.kind == SecretKind.passphrase
                  ? 'passphrase'
                  : 'password',
              autofocus: true,
              errorText: _problem,
              onSubmitted: (_) => unawaited(_submit()),
            ),
          TuiSwitch(
            label: 'Save on this device',
            logName: 'Save secret',
            value: _save,
            onChanged: (value) => setState(() => _save = value),
          ),
        ],
      );
}
