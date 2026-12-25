import 'dart:async';

import 'package:flutter/material.dart';

import '../../agent/workspace.dart';
import '../../db/ai/ade_databases.dart';
import '../../db/ai/db_identity.dart';
import '../composer_chips.dart' show composerSheetBelow;
import '../toast.dart';
import '../tui.dart';
import 'ade_db_card.dart';
import 'db_access_cards.dart';

/// A workspace's "Database access…": a dialog, a page on a phone.
Future<void> showDbAccess(
  BuildContext context,
  AdeDatabases databases,
  Workspace workspace,
) {
  final phone = MediaQuery.sizeOf(context).width < composerSheetBelow;
  Widget view(BuildContext _) =>
      _DbAccess(databases: databases, workspace: workspace, phone: phone);
  return phone
      ? Navigator.of(
          context,
          rootNavigator: true,
        ).push<void>(MaterialPageRoute(builder: view))
      : showDialog<void>(context: context, builder: view);
}

class _DbAccess extends StatefulWidget {
  const _DbAccess({
    required this.databases,
    required this.workspace,
    required this.phone,
  });

  final AdeDatabases databases;
  final Workspace workspace;
  final bool phone;

  @override
  State<_DbAccess> createState() => _DbAccessState();
}

class _DbAccessState extends State<_DbAccess> {
  DbGrants? _grants;
  String? _error;

  @override
  void initState() {
    super.initState();
    unawaited(_load());
  }

  Future<void> _load() async {
    try {
      // Connections saved since the bridge last looked.
      await widget.databases.bridge?.refresh();
      final grants = await widget.databases.cli.dbGrants(widget.workspace.id);
      if (mounted) {
        setState(() {
          _grants = grants;
          _error = null;
        });
      }
    } catch (e) {
      if (mounted) setState(() => _error = '$e');
    }
  }

  /// Does [change] on the host, then reads the list as it now is.
  Future<void> _change(Future<void> Function() change) async {
    try {
      await change();
    } catch (e) {
      if (mounted) showToast(context, '$e', type: TuiToastType.error);
    }
    if (mounted) await _load();
  }

  Widget _list() {
    final p = TermulThemeData.of(context).palette;
    final databases = widget.databases;
    final grants = _grants;
    if (_error case final error?) {
      return Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(error, style: TextStyle(color: p.red, fontSize: 13)),
          const SizedBox(height: 10),
          TuiButton(
            label: 'Try again',
            logName: 'Database access retry',
            variant: TuiButtonVariant.secondary,
            onPressed: () {
              setState(() => _error = null);
              unawaited(_load());
            },
          ),
        ],
      );
    }
    if (grants == null) {
      return const Padding(
        padding: EdgeInsets.all(16),
        child: Center(child: CircularProgressIndicator()),
      );
    }
    final names = {for (final t in widget.workspace.allTabs) t.id: t.name};
    return DbAccessList(
      host: databases.host.displayName,
      grants: grants,
      choices: dbChoices(databases),
      agentName: (tab) => names[tab] ?? 'A closed agent',
      onAllow: (fps) =>
          unawaited(_change(() => databases.allow(widget.workspace.id, fps))),
      onRevoke: (fp, tab) => unawaited(
        _change(() => databases.revoke(widget.workspace.id, tab, fp)),
      ),
      phone: widget.phone,
    );
  }

  @override
  Widget build(BuildContext context) {
    final p = TermulThemeData.of(context).palette;
    final title = Semantics(
      header: true,
      child: Text(
        'Database access · ${widget.workspace.name}',
        overflow: TextOverflow.ellipsis,
        style: Theme.of(context).textTheme.titleMedium!
            .copyWith(fontWeight: FontWeight.w700, color: p.text),
      ),
    );
    IconButton leave(String tooltip, IconData icon) => IconButton(
      tooltip: tooltip,
      icon: Icon(icon),
      color: p.muted,
      onPressed: () => Navigator.of(context).maybePop(),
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
                    leave('Back', Icons.chevron_left),
                    Expanded(child: title),
                  ],
                ),
              ),
              Expanded(
                child: SingleChildScrollView(
                  padding: const EdgeInsets.fromLTRB(16, 8, 16, 24),
                  child: _list(),
                ),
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
                  leave('Close', Icons.close),
                ],
              ),
              const SizedBox(height: 12),
              Flexible(child: SingleChildScrollView(child: _list())),
            ],
          ),
        ),
      ),
    );
  }
}
