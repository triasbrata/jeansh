import 'package:flutter/material.dart';

import '../../app_name.dart';
import '../../db/ai/db_identity.dart';
import '../../models/host_profile.dart';
import '../tui.dart';

/// What "Save & allow" hands back: the password, and the SSH host picked
/// where the grant's own is not known here.
typedef DbAdded = ({String password, String? through});

/// "Add connection": the grant's fields as they are, so what is saved is the
/// database that was allowed; only the password is typed, and it stays here.
class DbAddConnection extends StatefulWidget {
  const DbAddConnection({
    super.key,
    required this.grant,
    required this.kind,
    required this.host,
    required this.phone,
    this.through = const [],
    this.initialThrough,
  });

  final DbGrant grant;

  /// The engine's name, `PostgreSQL`.
  final String kind;

  /// The host the permission is saved on.
  final String host;
  final bool phone;

  /// The SSH hosts to choose from; empty where the grant says which.
  final List<HostProfile> through;
  final String? initialThrough;

  @override
  State<DbAddConnection> createState() => _DbAddConnectionState();
}

class _DbAddConnectionState extends State<DbAddConnection> {
  final _password = TextEditingController();
  late var _through = widget.initialThrough;
  late final _fields = {
    'Type': widget.kind,
    if (widget.grant.host.isNotEmpty) 'Host': widget.grant.host,
    if (widget.grant.port case final port?) 'Port': '$port',
    'Database': widget.grant.database,
    if (widget.grant.user.isNotEmpty) 'User': widget.grant.user,
  }.map((label, value) => MapEntry(label, TextEditingController(text: value)));

  /// A SQLite file has none.
  bool get _hasPassword => widget.grant.host.isNotEmpty;

  @override
  void dispose() {
    _password.dispose();
    for (final field in _fields.values) {
      field.dispose();
    }
    super.dispose();
  }

  void _save() =>
      Navigator.of(context)
          .pop<DbAdded>((password: _password.text, through: _through));

  List<Widget> _body() => [
    for (final e in _fields.entries) ...[
      TuiField(
        key: ValueKey('db-add-${e.key}'),
        label: e.key,
        controller: e.value,
        readOnly: true,
        autocorrect: false,
        enableSuggestions: false,
      ),
      const SizedBox(height: 12),
    ],
    if (widget.through.isNotEmpty) ...[
      TuiDropdown<String>(
        key: const ValueKey('db-add-through'),
        label: 'Through',
        value: _through,
        options: [
          for (final h in widget.through)
            TuiDropdownOption(
              value: h.id,
              label: h.displayName,
              subtitle: h.host != h.displayName ? h.host : null,
            ),
        ],
        onChanged: (id) {
          if (id != null) setState(() => _through = id);
        },
      ),
      const SizedBox(height: 12),
    ],
    if (_hasPassword) ...[
      TuiField(
        key: const ValueKey('db-add-Password'),
        label: 'Password',
        controller: _password,
        hint: 'Type the password',
        obscure: true,
        autofocus: true,
        autocorrect: false,
        enableSuggestions: false,
        enableIMEPersonalizedLearning: false,
        onSubmitted: (_) => _save(),
      ),
      const SizedBox(height: 8),
      TuiText(
        widget.phone
            ? 'The password stays on this device.'
            : 'Only the password is missing. It stays on this device.',
        tone: TuiTextTone.muted,
        size: 11,
      ),
      const SizedBox(height: 6),
    ],
    TuiText(
      'The permission is saved on ${widget.host} (your server), not on a '
      '$appName server.',
      tone: TuiTextTone.muted,
      size: 11,
    ),
  ];

  @override
  Widget build(BuildContext context) {
    final body = Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: _body(),
    );
    final save = TuiButton(
      label: 'Save & allow',
      logName: 'Database save and allow',
      centered: widget.phone,
      onPressed: _save,
    );
    if (widget.phone) {
      final p = TermulThemeData.of(context).palette;
      return Scaffold(
        backgroundColor: p.bg,
        body: SafeArea(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              SizedBox(
                height: 52,
                child: Row(
                  children: [
                    TuiIconButton(
                      icon: '‹',
                      data: Icons.chevron_left,
                      tooltip: 'Back',
                      color: p.text,
                      onPressed: () => Navigator.of(context).maybePop(),
                    ),
                    Expanded(
                      child: Semantics(
                        container: true,
                        header: true,
                        label: 'Add connection',
                        excludeSemantics: true,
                        child: Text(
                          'Add connection',
                          style: TermulCards.title(p),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
              Expanded(
                child: SingleChildScrollView(
                  padding: const EdgeInsets.fromLTRB(16, 8, 16, 16),
                  child: body,
                ),
              ),
              Padding(padding: const EdgeInsets.all(16), child: save),
            ],
          ),
        ),
      );
    }
    return TuiDialog(
      title: 'Add connection',
      maxWidth: 560,
      onClose: () => Navigator.of(context).pop(),
      actions: [
        TuiButton(
          label: 'Cancel',
          logName: 'Cancel',
          variant: TuiButtonVariant.secondary,
          onPressed: () => Navigator.of(context).pop(),
        ),
        save,
      ],
      child: TuiDialogScroll(child: body),
    );
  }
}
