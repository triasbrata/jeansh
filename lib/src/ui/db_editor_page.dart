import 'dart:async';

import 'package:flutter/foundation.dart' show defaultTargetPlatform;
import 'package:flutter/material.dart';

import '../data/profile_store.dart';
import '../data/secret_store.dart';
import '../data/known_host_store.dart' show HostKeyCheck;
import '../db/db_session.dart';
import '../platform.dart';
import '../db/history/last_used.dart';
import '../db/safety/safety_settings.dart';
import '../session/isolate_transport.dart';
import '../session/local_transport.dart' show LocalTransport, localHost;
import '../session/terminal_session.dart' show FileBrowseCapable;
import 'connect_sheet.dart' show confirmHostKey;
import 'file_browser_page.dart';
import '../models/forward_setting.dart' show PortMapping;
import '../models/host_profile.dart';
import 'db_safety_ui.dart';
import 'os_icon.dart';
import 'toast.dart';
import '../db/wire.dart' show DbException;
import 'settings_page.dart' show nerdFontFamily;
import 'tui.dart';

/// A database's own brand mark — PostgreSQL's elephant, MongoDB's leaf,
/// Redis's stack — as termul's [TuiBrand] has it: a devicon glyph of the
/// bundled Nerd Font, the same font the host OS logos are drawn from, and
/// the brand's own colour.
typedef DbBrand = ({int glyph, Color color});

/// [kind]'s brand in termul.
TuiBrand dbTuiBrand(DbKind kind) => switch (kind) {
  DbKind.postgres => TuiBrand.postgres,
  DbKind.mysql => TuiBrand.mysql,
  DbKind.mariadb => TuiBrand.mariadb,
  DbKind.sqlite => TuiBrand.sqlite,
  DbKind.mongo => TuiBrand.mongo,
  DbKind.redis => TuiBrand.redis,
};

/// [kind]'s brand mark, or null for a brand termul draws without one.
DbBrand? dbBrand(DbKind kind) => switch (dbTuiBrand(kind)) {
  TuiBrand(:final glyph?, :final color) => (glyph: glyph, color: color),
  _ => null,
};

/// A database's brand as termul's [TuiBrandBadge], as [OsBadge] draws a
/// host's OS, so a database and a host read as one family on Home.
class DbBadge extends StatelessWidget {
  const DbBadge(this.kind, {super.key, this.size = 36});

  final DbKind kind;

  /// The badge's side. The mark scales with it.
  final double size;

  @override
  Widget build(BuildContext context) => ExcludeSemantics(
    child: TuiBrandBadge(
      brand: dbTuiBrand(kind),
      size: size,
      reserveVersion: false,
      markFontFamily: nerdFontFamily,
    ),
  );
}

/// What a SQLite file's picker looks for.
const sqliteExtensions = {'.db', '.sqlite', '.sqlite3', '.db3'};

/// Opens a connection to [host] for the editor's file picker.
typedef HostConnector = Future<dynamic> Function({
  required HostProfile host,
  required SecretStore secrets,
  required int columns,
  required int rows,
  required bool shell,
});

/// What the editor closes with: the database saved, or the one deleted.
typedef _Edit = ({DbConnection db, bool deleted});

/// How the editor is laid out: v1's [page], v2's [dialog] over a desktop
/// window with the safety part beside the fields, and v2's [phone] page with
/// its back and Save along the top.
enum DbEditorStyle { page, dialog, phone }

/// v2's editor, as Home and the sidebar both open it: the dialog over a
/// window, a page of its own on a [phone].
DbEditorStyle v2DbEditorStyle({required bool phone}) =>
    phone ? DbEditorStyle.phone : DbEditorStyle.dialog;

/// The database editor, for a new database or [existing]. What it closes
/// with is saved: the database and its password, or its deletion. True when
/// anything changed.
Future<bool> editDatabase(
  BuildContext context, {
  required List<HostProfile> hosts,
  required SecretStore secrets,
  DbConnection? existing,
  HostConnector? connect,
  DbEditorStyle style = DbEditorStyle.page,
}) async {
  Widget editor(BuildContext _) => _DbEditor(
    hosts: hosts,
    secrets: secrets,
    existing: existing,
    connect: connect,
    style: style,
  );
  final edit = style == DbEditorStyle.dialog
      ? await showDialog<_Edit>(context: context, builder: editor)
      : await Navigator.of(context)
            .push<_Edit>(MaterialPageRoute(builder: editor));
  if (edit == null) return false;
  if (edit.deleted) {
    await _forget(edit.db, secrets);
    return true;
  }
  final databases = await loadDatabases();
  final at = databases.indexWhere((db) => db.id == edit.db.id);
  if (at < 0) {
    databases.add(edit.db);
  } else {
    databases[at] = edit.db;
  }
  await saveDatabases(databases);
  return true;
}

/// Asks first, then deletes [db] and its saved password. True once deleted.
/// On a phone the question is a [sheet] from the bottom.
Future<bool> deleteDatabase(
  BuildContext context,
  DbConnection db,
  SecretStore secrets, {
  bool sheet = false,
}) async {
  if (!await _confirmDelete(context, sheet: sheet)) return false;
  await _forget(db, secrets);
  return true;
}

Future<void> _forget(DbConnection db, SecretStore secrets) async {
  await saveDatabases([
    for (final saved in await loadDatabases())
      if (saved.id != db.id) saved,
  ]);
  await secrets.write(DbConnection.passwordKey(db.id), null);
  await const DbLastUsed().forget(db.id);
}

Future<bool> _confirmDelete(BuildContext context, {bool sheet = false}) async {
  const title = 'Delete database';
  const message = 'Delete this database?';
  const detail = 'Its saved password goes too. Nothing changes on the server.';
  if (!sheet) {
    // The board's: the question is the title.
    return showTuiConfirmDialog(
      context,
      title: message,
      message: detail,
      confirmLabel: 'Delete',
      cancelLabel: 'Cancel',
    );
  }
  return await showTuiConfirmSheet(
        Navigator.of(context, rootNavigator: true).context,
        title: title,
        message: message,
        detail: detail,
        confirmLabel: 'Delete',
        cancelLabel: 'Cancel',
        confirmVariant: TuiButtonVariant.danger,
      ) ==
      true;
}

class _DbEditor extends StatefulWidget {
  const _DbEditor({
    required this.hosts,
    required this.secrets,
    this.existing,
    this.connect,
    this.style = DbEditorStyle.page,
  });

  final DbEditorStyle style;
  final List<HostProfile> hosts;
  final SecretStore secrets;

  /// A test's stand-in for the SSH connection the file picker opens.
  final HostConnector? connect;

  /// Null when adding one.
  final DbConnection? existing;

  @override
  State<_DbEditor> createState() => _DbEditorState();
}

class _DbEditorState extends State<_DbEditor> {
  final _form = GlobalKey<FormState>();
  late var _kind = widget.existing?.kind ?? DbKind.postgres;

  /// Null for none: it connects from this computer. A host deleted since
  /// stays until another is picked or it is cleared, so a save cannot turn
  /// its connection into one to this computer by itself.
  late String? _hostId = widget.existing?.direct ?? true
      ? null
      : widget.existing!.hostId;

  HostProfile? get _host =>
      widget.hosts.where((host) => host.id == _hostId).firstOrNull;

  bool get _hostGone => _hostId != null && _host == null;

  static const _hostGoneText =
      'Its host was deleted. Pick another, or clear it.';

  /// A phone gives an app no `sqlite3`, so its SQLite files are a host's.
  bool get _needsHost =>
      !isDesktop && _kind == DbKind.sqlite && _hostId == null;

  static const _needsHostText = 'SQLite on a phone needs a host.';
  late final _name = TextEditingController(text: widget.existing?.name);
  late final _address = TextEditingController(
    text: widget.existing?.address ?? 'localhost',
  );
  late final _port = TextEditingController(
    text: '${widget.existing?.port ?? _kind.port}',
  );
  late final _user = TextEditingController(text: widget.existing?.user);
  final _password = TextEditingController();
  late final _database = TextEditingController(text: widget.existing?.database);
  var _showPassword = false;
  late var _safety = widget.existing?.safety ?? const DbSafety();
  late var _createIfMissing = widget.existing?.createIfMissing ?? false;
  late var _ai = widget.existing?.aiAccess ?? DbAiAccess.ask;
  late var _masked = widget.existing?.maskedColumns ?? defaultMaskedColumns;
  var _browsing = false;

  /// Opens the files to choose the SQLite file in: the picked host's, or
  /// with none this computer's own. One connection for the picking, let go
  /// of when it closes.
  Future<void> _browse() async {
    final host = _host;
    if (_hostGone || _needsHost) {
      showToast(
        context,
        _hostGone ? _hostGoneText : _needsHostText,
        type: TuiToastType.warning,
      );
      return;
    }
    setState(() => _browsing = true);
    dynamic ssh;
    try {
      ssh =
          await (widget.connect ??
              (host == null
                  ? LocalTransport().connect
                  : IsolateTransport(
                      confirmHostKey: (HostKeyCheck check) async =>
                          mounted && await confirmHostKey(context, check),
                    ).connect))(
            host: host ?? localHost(),
            secrets: widget.secrets,
            columns: 80,
            rows: 24,
            shell: false,
          );
      if (ssh is! FileBrowseCapable) {
        throw const DbException('This host cannot list files.');
      }
      if (!mounted) return;
      final path = await Navigator.of(context).push<String>(
        MaterialPageRoute(
          builder: (_) => FileBrowserPage(
            browser: (ssh as FileBrowseCapable).openFileBrowser(),
            title: host?.label ?? thisMachineTitle,
            pickExtensions: sqliteExtensions,
          ),
        ),
      );
      if (path != null) setState(() => _database.text = path);
    } catch (error) {
      if (mounted) showToast(context, '$error', type: TuiToastType.error);
    } finally {
      try {
        await ssh?.dispose();
      } catch (_) {}
      if (mounted) setState(() => _browsing = false);
    }
  }

  @override
  void initState() {
    super.initState();
    final existing = widget.existing;
    if (existing != null) {
      unawaited(
        widget.secrets.read(DbConnection.passwordKey(existing.id)).then((
          password,
        ) {
          if (mounted && _password.text.isEmpty) {
            _password.text = password ?? '';
          }
        }),
      );
    }
  }

  @override
  void dispose() {
    for (final field in [_name, _address, _port, _user, _password, _database]) {
      field.dispose();
    }
    super.dispose();
  }

  /// A port still on the last kind's default takes the new one's.
  void _pickKind(DbKind kind) => setState(() {
    final port = _port.text.trim();
    if (port.isEmpty || port == '${_kind.port}') _port.text = '${kind.port}';
    _kind = kind;
  });

  Future<void> _save() async {
    if (!_form.currentState!.validate()) {
      // The field says it, and a form too long for a screen may have it off.
      if (widget.style != DbEditorStyle.page && (_hostGone || _needsHost)) {
        showToast(
          context,
          _hostGone ? _hostGoneText : _needsHostText,
          type: TuiToastType.warning,
        );
      }
      return;
    }
    final address = _address.text.trim();
    final db = DbConnection(
      profileId: widget.existing == null
          ? profileStore.stamp
          : widget.existing!.profileId,
      id:
          widget.existing?.id ??
          DateTime.now().microsecondsSinceEpoch.toString(),
      kind: _kind,
      hostId: _hostId ?? '',
      name: _name.text.trim(),
      address: address.isEmpty || _kind == DbKind.sqlite
          ? 'localhost'
          : address,
      port: _kind == DbKind.sqlite ? 0 : int.parse(_port.text.trim()),
      user: _kind == DbKind.sqlite ? '' : _user.text.trim(),
      database: _database.text.trim(),
      safety: _safety,
      createIfMissing: _kind == DbKind.sqlite && _createIfMissing,
      aiAccess: _ai,
      maskedColumns: _masked,
    );
    await widget.secrets.write(DbConnection.passwordKey(db.id), _password.text);
    if (mounted) Navigator.of(context).pop<_Edit>((db: db, deleted: false));
  }

  Future<void> _delete() async {
    if (!await _confirmDelete(context) || !mounted) return;
    Navigator.of(context).pop<_Edit>((db: widget.existing!, deleted: true));
  }

  /// The phone's Import URI: a sheet from the bottom, the reason a URI is
  /// refused shown under its field.
  Future<DbUri?> _importSheet() {
    final uri = TextEditingController();
    String? error;
    return showTuiSheet<DbUri>(
      Navigator.of(context, rootNavigator: true).context,
      builder: (sheet) => StatefulBuilder(
        builder: (sheet, setSheet) {
          void submit() {
            try {
              Navigator.of(sheet).pop(parseDbUri(uri.text));
            } on FormatException catch (refused) {
              setSheet(() => error = refused.message);
            }
          }

          final p = TermulThemeData.of(sheet).palette;
          return Padding(
            padding: const EdgeInsets.fromLTRB(16, 4, 16, 16),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Semantics(
                  header: true,
                  child: Text(
                    'Import URI',
                    style: TextStyle(
                      fontSize: 16,
                      fontWeight: FontWeight.w700,
                      color: p.text,
                    ),
                  ),
                ),
                const SizedBox(height: 12),
                TuiField(
                  label: 'URI',
                  controller: uri,
                  autofocus: true,
                  autocorrect: false,
                  enableSuggestions: false,
                  // It may hold a password.
                  enableIMEPersonalizedLearning: false,
                  keyboardType: TextInputType.url,
                  hint: 'postgresql://user:password@localhost:5432/app',
                  helper: _uriHelp,
                  errorText: error,
                  onSubmitted: (_) => submit(),
                ),
                const SizedBox(height: 16),
                ConstrainedBox(
                  constraints: const BoxConstraints(minHeight: 48),
                  child: TuiButton(
                    label: 'Import',
                    logName: 'Import',
                    onPressed: submit,
                  ),
                ),
              ],
            ),
          );
        },
      ),
    );
  }

  static const _uriHelp =
      'A postgresql://, mysql://, mariadb://, sqlite://, mongodb:// or '
      "redis:// URI fills in this database's fields.";

  /// Fills the fields from a connection URI the user pastes. One the app
  /// cannot read says why under it, and changes nothing. A URI with no
  /// password leaves the one typed here.
  Future<void> _importUri() async {
    final uri = TextEditingController();
    String? error;
    final parsed = widget.style == DbEditorStyle.phone
        ? await _importSheet()
        : await showDialog<DbUri>(
            context: context,
            builder: (context) => StatefulBuilder(
              builder: (context, setDialogState) {
                void submit() {
                  try {
                    Navigator.of(context).pop(parseDbUri(uri.text));
                  } on FormatException catch (refused) {
                    setDialogState(() => error = refused.message);
                  }
                }

                return TuiDialog(
                  title: 'Import URI',
                  maxWidth: 480,
                  actions: [
                    TuiButton(
                      label: 'Cancel',
                      logName: 'Cancel',
                      variant: TuiButtonVariant.secondary,
                      onPressed: () => Navigator.of(context).pop(),
                    ),
                    TuiButton(
                      label: 'Import',
                      logName: 'Import',
                      onPressed: submit,
                    ),
                  ],
                  child: TuiField(
                    label: 'URI',
                    controller: uri,
                    autofocus: true,
                    autocorrect: false,
                    enableSuggestions: false,
                    // It may hold a password.
                    enableIMEPersonalizedLearning: false,
                    keyboardType: TextInputType.url,
                    hint: 'postgresql://user:password@localhost:5432/app',
                    helper:
                        'A postgresql://, mysql://, mariadb://, sqlite://, '
                        'mongodb:// or redis:// URI fills in this database\'s '
                        'fields.',
                    errorText: error,
                    onSubmitted: (_) => submit(),
                  ),
                );
              },
            ),
          );
    // Not disposed here: the dialog is still animating out with it.
    if (parsed == null || !mounted) return;
    setState(() {
      _kind = parsed.kind;
      _address.text = parsed.address;
      _port.text = '${parsed.port}';
      _user.text = parsed.user;
      if (parsed.password case final password?) _password.text = password;
      _database.text = parsed.database;
    });
  }

  /// From the host down to the database's own field: the same fields in
  /// every layout, one under the other with a [gap] between.
  List<Widget> _fields(BuildContext context) {
    final p = TermulThemeData.of(context).palette;
    const gap = SizedBox(height: 16);
    // Where the fields below speak of: this machine, or a host still to pick.
    final direct = _hostId == null && !_needsHost;
    return [
      DropdownField<String>(
        label: 'Host',
        tag: _needsHost ? null : 'optional',
        hint: _hostGone
            ? 'Deleted host'
            : _needsHost
            ? 'Select…'
            : thisMachineTitle,
        clearLabel: 'Clear host',
        enabled: widget.hosts.isNotEmpty || !direct,
        initialValue: _hostId,
        helper: _needsHost
            ? _needsHostText
            : direct
            ? 'Leave empty to connect from $thisMachine.'
            : 'Reached through its SSH connection, and its jump host too.',
        options: [
          for (final host in widget.hosts)
            TuiDropdownOption(
              value: host.id,
              label: host.displayName,
              subtitle: host.host,
            ),
        ],
        validator: (value) => value == null
            ? (_needsHost ? _needsHostText : null)
            : widget.hosts.any((host) => host.id == value)
            ? null
            : _hostGoneText,
        onChanged: (id) => setState(() => _hostId = id),
      ),
      gap,
      TuiField(
        label: 'Name',
        controller: _name,
        helper:
            'Optional. Defaults to ${_kind.label} on '
            '${direct ? thisMachine : "the host's name"}.',
      ),
      gap,
      if (_kind != DbKind.sqlite) ...[
        Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          spacing: 12,
          children: [
            Expanded(
              flex: 3,
              child: TuiField(
                label: 'Address',
                controller: _address,
                hint: 'localhost',
                helper: direct
                    ? 'As $thisMachine reaches it: localhost is '
                          '$thisMachine.'
                    : 'As the host reaches it: localhost is the host itself.',
                autocorrect: false,
                keyboardType: TextInputType.url,
              ),
            ),
            Expanded(
              flex: 2,
              child: TuiField(
                label: 'Port',
                controller: _port,
                keyboardType: TextInputType.number,
                validator: PortMapping.portError,
              ),
            ),
          ],
        ),
        gap,
        TuiField(
          label: 'User',
          controller: _user,
          hint: _kind.user.isEmpty ? 'None' : _kind.user,
          autocorrect: false,
        ),
        gap,
        TuiField(
          label: 'Password',
          controller: _password,
          obscure: !_showPassword,
          autocorrect: false,
          enableSuggestions: false,
          enableIMEPersonalizedLearning: false,
          helper: 'Kept in the device keystore.',
          suffix: IconButton(
            tooltip: _showPassword ? 'Hide password' : 'Show password',
            color: p.dim,
            icon: Icon(_showPassword ? Icons.visibility_off : Icons.visibility),
            onPressed: () => setState(() => _showPassword = !_showPassword),
          ),
        ),
        gap,
      ],
      TuiField(
        label: switch (_kind) {
          DbKind.postgres || DbKind.mysql || DbKind.mariadb => 'Database',
          DbKind.sqlite => 'File on ${direct ? thisMachine : 'the host'}',
          DbKind.mongo => 'Authentication database',
          DbKind.redis => 'Database number',
        },
        controller: _database,
        // A Local shell on Windows has no file tree to pick in.
        suffix:
            _kind == DbKind.sqlite &&
                !(direct && defaultTargetPlatform == TargetPlatform.windows)
            ? IconButton(
                tooltip: 'Browse ${direct ? thisMachine : 'the host'}',
                icon: const Icon(Icons.folder_open),
                onPressed: _browsing ? null : _browse,
              )
            : null,
        hint: _kind == DbKind.sqlite ? '~/data/app.sqlite' : _kind.database,
        helper: _kind != DbKind.sqlite
            ? null
            : direct
            ? 'The path on $thisMachine, or ~/ for your home folder. Read '
                  'with $thisMachine\'s sqlite3. It opens read-only where the '
                  'connection is.'
            : 'The path on the host, or ~/ for its home. '
                  'Read with the host\'s sqlite3. It opens '
                  'read-only where the connection is.',
        autocorrect: false,
        keyboardType: _kind == DbKind.redis
            ? TextInputType.number
            : TextInputType.text,
        validator: (value) =>
            _kind == DbKind.sqlite && (value ?? '').trim().isEmpty
            ? 'Name the file on ${direct ? thisMachine : 'the host'}'
            : _kind == DbKind.redis &&
                  (value ?? '').trim().isNotEmpty &&
                  int.tryParse(value!.trim()) == null
            ? 'A number, like 0'
            : null,
      ),
      if (_kind == DbKind.sqlite) ...[
        const SizedBox(height: 12),
        TuiCheckboxRow(
          key: const ValueKey('create-if-missing'),
          value: _createIfMissing,
          onChanged: (v) => setState(() => _createIfMissing = v ?? false),
          child: const Text("Create the file if it doesn't exist"),
        ),
      ],
    ];
  }

  @override
  Widget build(BuildContext context) => switch (widget.style) {
    DbEditorStyle.page => _page(context),
    DbEditorStyle.dialog => _dialog(context),
    DbEditorStyle.phone => _phonePage(context),
  };

  String _reached(DbKind kind) => kind != DbKind.sqlite
      ? 'direct or via SSH host'
      : _hostId == null && isDesktop
      ? 'File on $thisMachine'
      : 'file on a host';

  static const _about = 'Reached directly or through a saved host.';

  /// What the engine tiles in v2's layouts say apart from the page's.
  Widget _engine(DbKind kind, Color accent) => TuiEngineTile(
    key: ValueKey('engine-${kind.name}'),
    name: kind.label,
    subtitle: _reached(kind),
    selected: kind == _kind,
    selectedColor: accent,
    onTap: () => _pickKind(kind),
  );

  Widget _aiPart() => DbAiAccessForm(
    access: _ai,
    masked: _masked,
    production: _safety.env.isProduction,
    phone: widget.style == DbEditorStyle.phone,
    onAccess: (a) => setState(() => _ai = a),
    onMasked: (m) => setState(() => _masked = m),
    addColumn: _askColumn,
  );

  /// The name of a column to mask: a sheet on a phone, a dialog elsewhere.
  Future<String?> _askColumn() {
    final name = TextEditingController();
    Widget field(BuildContext context) => TuiField(
      label: 'Column name',
      controller: name,
      autofocus: true,
      autocorrect: false,
      enableSuggestions: false,
      onSubmitted: (v) => Navigator.of(context).pop(v),
    );
    if (widget.style == DbEditorStyle.phone) {
      return showTuiSheet<String>(
        Navigator.of(context, rootNavigator: true).context,
        builder: (sheet) => Padding(
          padding: const EdgeInsets.fromLTRB(16, 4, 16, 16),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              field(sheet),
              const SizedBox(height: 16),
              ConstrainedBox(
                constraints: const BoxConstraints(minHeight: 48),
                child: TuiButton(
                  label: 'Add',
                  logName: 'Add column',
                  onPressed: () => Navigator.of(sheet).pop(name.text),
                ),
              ),
            ],
          ),
        ),
      );
    }
    return showDialog<String>(
      context: context,
      builder: (context) => TuiDialog(
        title: 'Mask a column',
        actions: [
          TuiButton(
            label: 'Cancel',
            logName: 'Cancel',
            variant: TuiButtonVariant.secondary,
            onPressed: () => Navigator.of(context).pop(),
          ),
          TuiButton(
            label: 'Add',
            logName: 'Add column',
            onPressed: () => Navigator.of(context).pop(name.text),
          ),
        ],
        child: field(context),
      ),
    );
  }

  Widget _safetyPart(BuildContext context) {
    final p = TermulThemeData.of(context).palette;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(
          'SAFETY',
          style: Theme.of(context).textTheme.labelSmall!
              .copyWith(color: p.muted, letterSpacing: 0.4),
        ),
        const SizedBox(height: 8),
        DbSafetyForm(
          dropdowns: true,
          safety: _safety,
          onChanged: (s) => setState(() => _safety = s),
        ),
        const SizedBox(height: 20),
        _aiPart(),
      ],
    );
  }

  Widget _deleteButton() => TuiButton(
    label: 'Delete',
    logName: 'Delete database',
    variant: TuiButtonVariant.danger,
    onPressed: _delete,
  );

  /// v2's window: one dialog over the sidebar, the fields on the left and
  /// what keeps the connection safe on the right.
  Widget _dialog(BuildContext context) {
    final p = TermulThemeData.of(context).palette;
    final text = Theme.of(context).textTheme;
    final editing = widget.existing != null;
    Widget engines() => GridView(
      key: const ValueKey('engine-picker'),
      shrinkWrap: true,
      physics: const NeverScrollableScrollPhysics(),
      gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
        crossAxisCount: 3,
        mainAxisExtent: 54,
        mainAxisSpacing: 8,
        crossAxisSpacing: 8,
      ),
      children: [for (final kind in DbKind.values) _engine(kind, p.accent)],
    );
    return Dialog(
      backgroundColor: p.panel,
      shape: const RoundedRectangleBorder(),
      insetPadding: const EdgeInsets.all(24),
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 760),
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Form(
            key: _form,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Semantics(
                            header: true,
                            child: Text(
                              editing ? 'Edit database' : 'Add database',
                              style: text.titleMedium!.copyWith(
                                fontWeight: FontWeight.w700,
                                color: p.text,
                              ),
                            ),
                          ),
                          const SizedBox(height: 4),
                          Text(
                            _about,
                            style: text.bodySmall!.copyWith(color: p.muted),
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(width: 12),
                    TuiButton(
                      label: 'Import URI',
                      logName: 'Import URI',
                      variant: TuiButtonVariant.secondary,
                      onPressed: _importUri,
                    ),
                  ],
                ),
                const SizedBox(height: 16),
                Flexible(
                  child: SingleChildScrollView(
                    child: LayoutBuilder(
                      builder: (context, box) {
                        final left = Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            engines(),
                            const SizedBox(height: 16),
                            ..._fields(context),
                          ],
                        );
                        final right = _safetyPart(context);
                        // Too narrow for two columns, the safety part follows.
                        if (box.maxWidth < 620) {
                          return Column(
                            crossAxisAlignment: CrossAxisAlignment.stretch,
                            children: [left, const SizedBox(height: 20), right],
                          );
                        }
                        return Row(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            // The board's widths: 412 and 268.
                            Expanded(flex: 103, child: left),
                            const SizedBox(width: 32),
                            Expanded(flex: 67, child: right),
                          ],
                        );
                      },
                    ),
                  ),
                ),
                const SizedBox(height: 16),
                Row(
                  children: [
                    if (editing) _deleteButton(),
                    const Spacer(),
                    TuiButton(
                      label: 'Cancel',
                      logName: 'Cancel',
                      variant: TuiButtonVariant.secondary,
                      onPressed: () => Navigator.of(context).pop(),
                    ),
                    const SizedBox(width: 8),
                    TuiButton(label: 'Save', logName: 'Save', onPressed: _save),
                  ],
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  /// v2's phone: one scrolling page, back and Save along the top.
  Widget _phonePage(BuildContext context) {
    final p = TermulThemeData.of(context).palette;
    final text = Theme.of(context).textTheme;
    final editing = widget.existing != null;
    return Scaffold(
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
                  Expanded(
                    child: Semantics(
                      header: true,
                      child: Text(
                        editing ? 'Edit database' : 'Add database',
                        style: text.titleMedium!.copyWith(
                          fontWeight: FontWeight.w700,
                          color: p.text,
                        ),
                      ),
                    ),
                  ),
                  TermulTextAction(label: 'Save', text: 'Save', onTap: _save),
                  const SizedBox(width: 16),
                ],
              ),
            ),
            Expanded(
              // Not a lazy list: a field scrolled off would be let go, and
              // Save would then check only the ones on screen.
              child: Form(
                key: _form,
                child: SingleChildScrollView(
                  padding: const EdgeInsets.fromLTRB(16, 4, 16, 24),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Text(
                        _about,
                        style: text.bodySmall!.copyWith(color: p.muted),
                      ),
                      const SizedBox(height: 12),
                      ConstrainedBox(
                        constraints: const BoxConstraints(minHeight: 48),
                        child: TuiButton(
                          label: 'Import URI',
                          logName: 'Import URI',
                          variant: TuiButtonVariant.secondary,
                          onPressed: _importUri,
                        ),
                      ),
                      const SizedBox(height: 16),
                      GridView(
                        key: const ValueKey('engine-picker'),
                        shrinkWrap: true,
                        physics: const NeverScrollableScrollPhysics(),
                        gridDelegate:
                            const SliverGridDelegateWithFixedCrossAxisCount(
                              crossAxisCount: 2,
                              mainAxisExtent: 54,
                              mainAxisSpacing: 8,
                              crossAxisSpacing: 8,
                            ),
                        children: [
                          for (final kind in DbKind.values)
                            _engine(kind, p.accent),
                        ],
                      ),
                      const SizedBox(height: 16),
                      ..._fields(context),
                      const SizedBox(height: 20),
                      _safetyPart(context),
                      if (editing) ...[
                        const SizedBox(height: 24),
                        ConstrainedBox(
                          constraints: const BoxConstraints(minHeight: 48),
                          child: _deleteButton(),
                        ),
                      ],
                    ],
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _page(BuildContext context) {
    final p = TermulThemeData.of(context).palette;
    final theme = Theme.of(context);
    const gap = SizedBox(height: 16);
    // As the host editor is: termul's add_connection_screen, back and the
    // page's own words along the top, the page's name large, then fields.
    return Scaffold(
      body: SafeArea(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(24, 16, 24, 8),
              child: Row(
                children: [
                  TermulTextAction.back(context),
                  const Spacer(),
                  if (widget.existing != null) ...[
                    TermulTextAction(
                      label: 'Delete',
                      text: 'DELETE',
                      color: p.isLight ? p.deep : p.red,
                      onTap: _delete,
                    ),
                    const SizedBox(width: 20),
                  ],
                  TermulTextAction(label: 'Save', text: 'SAVE', onTap: _save),
                ],
              ),
            ),
            Expanded(
              // Not a lazy list: a field scrolled off would be let go, and
              // Save would then check only the ones on screen.
              child: Form(
                key: _form,
                child: SingleChildScrollView(
                  padding: const EdgeInsets.fromLTRB(24, 16, 24, 24),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Semantics(
                        header: true,
                        container: true,
                        label: widget.existing == null
                            ? 'New database'
                            : 'Edit database',
                        excludeSemantics: true,
                        child: Text(
                          widget.existing == null
                              ? 'Add\ndatabase'
                              : 'Edit\ndatabase',
                          style: theme.textTheme.displayMedium!.copyWith(
                            color: p.accent,
                          ),
                        ),
                      ),
                      const SizedBox(height: 12),
                      Text(
                        _about,
                        style: theme.textTheme.bodyMedium!.copyWith(
                          color: p.muted,
                          height: 1.5,
                        ),
                      ),
                      const SizedBox(height: 20),
                      Align(
                        alignment: AlignmentDirectional.centerStart,
                        child: TuiButton(
                          label: 'Import URI',
                          logName: 'Import URI',
                          prefix: '↓',
                          variant: TuiButtonVariant.secondary,
                          onPressed: _importUri,
                        ),
                      ),
                      const SizedBox(height: 20),
                      const TuiSectionLabel('Database', caps: true),
                      const SizedBox(height: 10),
                      Wrap(
                        key: const ValueKey('engine-picker'),
                        spacing: 8,
                        runSpacing: 8,
                        children: [
                          for (final kind in DbKind.values)
                            SizedBox(
                              width: 150,
                              child: TuiEngineTile(
                                key: ValueKey('engine-${kind.name}'),
                                mark: DbBadge(kind, size: 28),
                                name: kind.label,
                                subtitle: _reached(kind),
                                selected: kind == _kind,
                                onTap: () => _pickKind(kind),
                              ),
                            ),
                        ],
                      ),
                      gap,
                      ..._fields(context),
                      const SizedBox(height: 20),
                      const TuiSectionLabel('Safety', caps: true),
                      const SizedBox(height: 10),
                      DbSafetyForm(
                        safety: _safety,
                        onChanged: (s) => setState(() => _safety = s),
                      ),
                      const SizedBox(height: 20),
                      _aiPart(),
                    ],
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
