/// The question a connect asks for a password or a key that is not saved: see
/// `secret_ask.dart`. Drawn in the connect sheet, or in one of its own.
library;

import 'package:dartssh2/dartssh2.dart' show SSHKeyPair;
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

  SecretAsk get _ask => widget.ask;

  @override
  void dispose() {
    _value.dispose();
    _passphrase.dispose();
    super.dispose();
  }

  void _submit() {
    final value = _value.text;
    if (value.trim().isEmpty) return;
    final problem = switch (_ask.kind) {
      SecretKind.privateKey => keyProblem(value, _passphrase.text),
      SecretKind.passphrase => keyProblem(_ask.pem, value),
      _ => null,
    };
    if (problem != null) {
      setState(() => _problem = problem);
      return;
    }
    widget.onAnswer(
      SecretAnswer(value, passphrase: _passphrase.text, save: _save),
    );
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
      title: switch (_ask.kind) {
        SecretKind.privateKey => 'Private key for $name',
        SecretKind.passphrase => 'Passphrase for the key of $name',
        _ => 'Password for $name',
      },
      message: _ask.via.isEmpty
          ? where
          : '$where · jump host on the way to ${_ask.via}',
      detail: _ask.wrong
          ? 'The server did not accept what was typed. Try again.'
          : null,
      actions: [
        TuiButton(
          label: 'Cancel',
          logName: 'Cancel',
          variant: TuiButtonVariant.secondary,
          onPressed: () => widget.onAnswer(null),
        ),
        TuiButton(label: 'Connect', logName: 'Connect', onPressed: _submit),
      ],
      child: Column(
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
            TuiField(
              label: _ask.kind == SecretKind.passphrase
                  ? 'Key passphrase'
                  : 'Password',
              controller: _value,
              obscure: true,
              autofocus: true,
              autocorrect: false,
              enableSuggestions: false,
              enableIMEPersonalizedLearning: false,
              errorText: _problem,
              textInputAction: TextInputAction.done,
              onSubmitted: (_) => _submit(),
            ),
          TuiSwitch(
            label: 'Save on this device',
            logName: 'Save secret',
            value: _save,
            onChanged: (value) => setState(() => _save = value),
          ),
        ],
      ),
    );
  }
}
