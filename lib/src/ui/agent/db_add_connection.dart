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

  Widget _row(String label, Widget field) {
    final p = TermulThemeData.of(context).palette;
    final name = Text(label, style: TextStyle(color: p.muted, fontSize: 11));
    return Padding(
      padding: const EdgeInsets.only(bottom: 10),
      child: widget.phone
          ? Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [name, const SizedBox(height: 4), field],
            )
          : Row(
              children: [
                SizedBox(width: 128, child: name),
                Expanded(child: field),
              ],
            ),
    );
  }

  Widget _text(
    String label,
    TextEditingController controller, {
    bool password = false,
  }) {
    final p = TermulThemeData.of(context).palette;
    return _row(
      label,
      TextField(
        key: ValueKey('db-add-$label'),
        controller: controller,
        readOnly: !password,
        autofocus: password,
        obscureText: password,
        autocorrect: false,
        enableSuggestions: false,
        onSubmitted: password ? (_) => _save() : null,
        style: TextStyle(color: p.text, fontSize: 13),
        decoration: InputDecoration(
          isDense: true,
          hintText: password ? 'Type the password' : null,
        ),
      ),
    );
  }

  List<Widget> _body() {
    final p = TermulThemeData.of(context).palette;
    final muted = TextStyle(color: p.muted, fontSize: 11, height: 1.5);
    return [
      for (final e in _fields.entries) _text(e.key, e.value),
      if (widget.through.isNotEmpty)
        _row(
          'Through',
          DropdownButton<String>(
            key: const ValueKey('db-add-through'),
            value: _through,
            isExpanded: true,
            items: [
              for (final h in widget.through)
                DropdownMenuItem(value: h.id, child: Text(h.displayName)),
            ],
            onChanged: (id) => setState(() => _through = id),
          ),
        ),
      if (_hasPassword) ...[
        _text('Password', _password, password: true),
        Text(
          widget.phone
              ? 'The password stays on this device.'
              : 'Only the password is missing. It stays on this device.',
          style: muted,
        ),
      ],
      Text(
        'The permission is saved on ${widget.host} (your server), not on a '
        '$appName server.',
        style: muted,
      ),
    ];
  }

  @override
  Widget build(BuildContext context) {
    final p = TermulThemeData.of(context).palette;
    final title = Semantics(
      header: true,
      child: Text(
        'Add connection',
        style: Theme.of(context).textTheme.titleMedium!
            .copyWith(fontWeight: FontWeight.w700, color: p.text),
      ),
    );
    final body = Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: _body(),
    );
    final save = TuiButton(
      label: 'Save & allow',
      logName: 'Database save and allow',
      onPressed: _save,
    );
    if (widget.phone) {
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
                    IconButton(
                      tooltip: 'Back',
                      icon: const Icon(Icons.chevron_left),
                      color: p.text,
                      onPressed: () => Navigator.of(context).maybePop(),
                    ),
                    Expanded(child: title),
                  ],
                ),
              ),
              Expanded(
                child: SingleChildScrollView(
                  padding: const EdgeInsets.fromLTRB(16, 8, 16, 16),
                  child: body,
                ),
              ),
              Padding(
                padding: const EdgeInsets.all(16),
                child: SizedBox(height: 48, child: save),
              ),
            ],
          ),
        ),
      );
    }
    return Dialog(
      backgroundColor: p.panel,
      shape: const RoundedRectangleBorder(),
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 560),
        child: Padding(
          padding: const EdgeInsets.all(22),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  Expanded(child: title),
                  IconButton(
                    tooltip: 'Close',
                    icon: const Icon(Icons.close, size: 18),
                    color: p.muted,
                    onPressed: () => Navigator.of(context).pop(),
                  ),
                ],
              ),
              const SizedBox(height: 12),
              Flexible(child: SingleChildScrollView(child: body)),
              const SizedBox(height: 12),
              Row(
                mainAxisAlignment: MainAxisAlignment.end,
                children: [
                  TuiButton(
                    label: 'Cancel',
                    logName: 'Cancel',
                    variant: TuiButtonVariant.secondary,
                    onPressed: () => Navigator.of(context).pop(),
                  ),
                  const SizedBox(width: 8),
                  save,
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}
