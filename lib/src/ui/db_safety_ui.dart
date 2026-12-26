import 'dart:async';

import 'package:flutter/material.dart';

import '../db/db_session.dart' show DbAiAccess;
import '../db/safety/safety_gate.dart';
import 'termul/components.dart';
import 'termul/termul_theme.dart';

String levelLabel(int level) => switch (level) {
  1 => '1 · Run without asking',
  2 => '2 · Confirm every query',
  3 => '3 · Confirm data changes',
  4 => '4 · Device check on every query',
  _ => '5 · Device check on data changes',
};

String trustLabel(TrustKind k) =>
    k == TrustKind.data ? 'data changes' : 'structure changes';

/// The connection editor's AI part (#548): whether an agent may ask for this
/// connection, and the columns whose values it never sees.
class DbAiAccessForm extends StatelessWidget {
  const DbAiAccessForm({
    super.key,
    required this.access,
    required this.masked,
    required this.production,
    required this.onAccess,
    required this.onMasked,
    required this.addColumn,
    this.phone = false,
  });

  final DbAiAccess access;
  final List<String> masked;
  final bool production;
  final ValueChanged<DbAiAccess> onAccess;
  final ValueChanged<List<String>> onMasked;

  /// Asks for one more column's name; null when given up.
  final Future<String?> Function() addColumn;
  final bool phone;

  Future<void> _add() async {
    final name = (await addColumn())?.trim() ?? '';
    final lower = name.toLowerCase();
    if (name.isEmpty || masked.any((m) => m.toLowerCase() == lower)) return;
    onMasked([...masked, name]);
  }

  @override
  Widget build(BuildContext context) {
    final p = TermulThemeData.of(context).palette;
    final note = TextStyle(color: p.muted, fontSize: 12, height: 1.4);
    final head = TextStyle(color: p.text, fontWeight: FontWeight.w700);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text('AI access', style: head),
        const SizedBox(height: 4),
        Text(
          phone
              ? 'Never hides it from agents.'
              : 'Ask: agents can request it. Never: hidden from them.',
          style: note,
        ),
        const SizedBox(height: 8),
        TuiSelect<DbAiAccess>(
          options: const [(DbAiAccess.ask, 'Ask'), (DbAiAccess.never, 'Never')],
          value: access,
          onChanged: onAccess,
        ),
        if (production && access == DbAiAccess.ask) ...[
          const SizedBox(height: 12),
          Container(
            key: const ValueKey('ai-production-warning'),
            padding: const EdgeInsets.all(12),
            color: p.red.withValues(alpha: 0.14),
            child: Text(
              phone
                  ? 'Production database. If you allow it, query results are '
                        'sent to Claude.'
                  : 'Production database. If an agent may use it, query '
                        'results are sent to Claude.',
              style: TextStyle(
                color: p.red,
                fontSize: 12,
                fontWeight: FontWeight.w700,
                height: 1.4,
              ),
            ),
          ),
        ],
        if (access == DbAiAccess.ask) ...[
          const SizedBox(height: 16),
          Text('Masked columns', style: head),
          const SizedBox(height: 4),
          Text(
            phone
                ? 'Replaced with •••••• before Claude sees them.'
                : 'Values in these columns are replaced with •••••• before '
                      'Claude sees them.',
            style: note,
          ),
          // Masking goes by column name, and the owner must not read it as
          // more than that.
          Text(
            'An alias or an expression can get past name masking.',
            style: note,
          ),
          const SizedBox(height: 8),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              for (final column in masked)
                _MaskChip(
                  column,
                  touch: phone,
                  onRemove: () => onMasked([
                    for (final m in masked)
                      if (m != column) m,
                  ]),
                ),
              TuiButton(
                label: '+ Add column',
                logName: 'Add masked column',
                variant: TuiButtonVariant.secondary,
                onPressed: () => unawaited(_add()),
              ),
            ],
          ),
        ],
        const SizedBox(height: 12),
        Row(
          children: [
            Icon(Icons.shield_outlined, size: 14, color: p.muted),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                'Results are sent to Anthropic with this conversation.',
                style: note,
              ),
            ),
          ],
        ),
      ],
    );
  }
}

/// One masked column, with its way off the list.
class _MaskChip extends StatelessWidget {
  const _MaskChip(this.column, {required this.onRemove, required this.touch});

  final String column;
  final VoidCallback onRemove;
  final bool touch;

  @override
  Widget build(BuildContext context) {
    final p = TermulThemeData.of(context).palette;
    return Semantics(
      button: true,
      label: 'Remove masked column $column',
      excludeSemantics: true,
      onTap: onRemove,
      child: InkWell(
        key: ValueKey('mask-$column'),
        onTap: onRemove,
        child: Container(
          // A finger's height on a phone.
          constraints: BoxConstraints(minHeight: touch ? 44 : 28),
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
          decoration: BoxDecoration(border: Border.all(color: p.border)),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(column, style: TextStyle(color: p.text, fontSize: 12)),
              const SizedBox(width: 8),
              Icon(Icons.close, size: 13, color: p.muted),
            ],
          ),
        ),
      ),
    );
  }
}

/// The connection editor's safety part: the environment tag, read-only, the
/// safe-mode level, and what is trusted for good (each revocable).
class DbSafetyForm extends StatelessWidget {
  const DbSafetyForm({
    super.key,
    required this.safety,
    required this.onChanged,
    this.dropdowns = false,
  });

  final DbSafety safety;
  final ValueChanged<DbSafety> onChanged;

  /// The environment and the level each in a dropdown, as v2's editor draws
  /// them, and not as a row of buttons.
  final bool dropdowns;

  /// Tagging picks that environment's defaults: Production opens read-only at
  /// level 3. Both can be changed after.
  void _tag(DbEnvironment env) {
    final d = DbSafety.defaultsFor(env);
    onChanged(
      d.copyWith(
        alwaysTrusted: env.isProduction ? const {} : safety.alwaysTrusted,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final p = TermulThemeData.of(context).palette;
    final note = TextStyle(color: p.muted, fontSize: 12, height: 1.4);
    final always = safety.effectiveAlways;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (!dropdowns) ...[
          Text('Environment', style: note),
          const SizedBox(height: 6),
        ],
        if (dropdowns)
          TuiDropdown<DbEnvironment>(
            label: 'Environment',
            options: [
              for (final e in DbEnvironment.values)
                TuiDropdownOption(value: e, label: e.label),
            ],
            value: safety.env,
            onChanged: (env) => _tag(env!),
          )
        else
          TuiSelect<DbEnvironment>(
            options: [for (final e in DbEnvironment.values) (e, e.label)],
            value: safety.env,
            onChanged: _tag,
          ),
        const SizedBox(height: 12),
        TuiSwitch(
          label: 'Read-only',
          logName: 'Read-only connection',
          value: safety.readOnly,
          onChanged: (v) => onChanged(safety.copyWith(readOnly: v)),
        ),
        Padding(
          padding: const EdgeInsets.only(top: 4),
          child: Text(
            'Refuses every command that changes data or structure before it '
            'is sent, whatever the level or trust. Allowing writes in a tab '
            'asks your device to confirm.',
            style: note,
          ),
        ),
        const SizedBox(height: 12),
        if (dropdowns)
          TuiDropdown<int>(
            label: 'Safe mode',
            options: [
              for (final l in safeLevels)
                TuiDropdownOption(value: l, label: levelLabel(l)),
            ],
            value: safety.level,
            onChanged: (l) => onChanged(safety.copyWith(level: l)),
          )
        else ...[
          Text('Safe mode', style: note),
          const SizedBox(height: 6),
          TuiSelect<int>(
            options: [for (final l in safeLevels) (l, levelLabel(l))],
            value: safety.level,
            onChanged: (l) => onChanged(safety.copyWith(level: l)),
          ),
        ],
        const SizedBox(height: 12),
        Text('Trusted for good', style: note),
        const SizedBox(height: 6),
        if (always.isEmpty)
          Text(
            safety.env.isProduction
                ? 'Production connections can be trusted for a session only.'
                : 'Nothing. "Trust" in a confirmation can add to this.',
            style: note,
          )
        else
          for (final k in always)
            Padding(
              padding: const EdgeInsets.only(bottom: 4),
              child: Row(
                children: [
                  Expanded(
                    child: Text(
                      'Trusted: ${trustLabel(k)}',
                      style: TextStyle(color: p.text, fontSize: 13),
                    ),
                  ),
                  TuiButton(
                    label: 'Revoke',
                    logName: 'Revoke trust',
                    variant: TuiButtonVariant.secondary,
                    onPressed: () => onChanged(
                      safety.copyWith(alwaysTrusted: {...always}..remove(k)),
                    ),
                  ),
                ],
              ),
            ),
      ],
    );
  }
}

/// The coloured bar a database tab wears: the environment and its name, a
/// read-only switch, the safe-mode level and a "trusted" badge. Rebuilds as
/// the [gate] changes.
class DbEnvBar extends StatelessWidget {
  const DbEnvBar({super.key, required this.gate});

  final DbSafetyGate gate;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: gate,
    builder: (context, _) {
      final p = TermulThemeData.of(context).palette;
      final env = gate.safety.env;
      final color = env.color;
      final small = TextStyle(
        color: color == null ? p.text : Colors.white,
        fontSize: 11,
        fontWeight: FontWeight.bold,
        letterSpacing: 0.4,
      );
      Widget chip(String text, {VoidCallback? onTap, String? name}) {
        final w = Container(
          padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
          decoration: BoxDecoration(
            border: Border.all(
              color: (color == null ? p.border : Colors.white70),
            ),
          ),
          child: Text(text, style: small),
        );
        return Semantics(
          button: onTap != null,
          label: text,
          excludeSemantics: true,
          onTap: onTap,
          child: onTap == null
              ? w
              : GestureDetector(
                  key: name == null ? null : ValueKey(name),
                  onTap: onTap,
                  child: w,
                ),
        );
      }

      return Container(
        key: const ValueKey('db-env-bar'),
        color: color ?? p.surface,
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
        child: Wrap(
          spacing: 8,
          runSpacing: 4,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            if (env != DbEnvironment.none)
              Text(env.label.toUpperCase(), style: small),
            chip(
              gate.readOnly ? 'READ-ONLY' : 'WRITABLE',
              name: 'db-readonly-toggle',
              onTap: () async {
                if (gate.readOnly) {
                  await gate.disableReadOnly();
                } else {
                  gate.enableReadOnly();
                }
              },
            ),
            chip(
              'SAFE ${gate.level}',
              name: 'db-level-chip',
              onTap: () => _pickLevel(context, gate),
            ),
            if (gate.trusted.isNotEmpty)
              chip(
                'TRUSTED',
                name: 'db-trusted-chip',
                onTap: () => _revokeTrust(context, gate),
              ),
          ],
        ),
      );
    },
  );
}

Future<void> _pickLevel(BuildContext context, DbSafetyGate gate) =>
    showDialog<void>(
      context: context,
      builder: (ctx) => TuiDialog(
        title: 'Safe mode',
        message: 'For this tab',
        detail:
            'The connection\'s saved level stays as it is. Lowering a level '
            'of 4 or 5 asks your device to confirm.',
        actions: [
          TuiButton(
            label: 'Close',
            variant: TuiButtonVariant.secondary,
            onPressed: () => Navigator.of(ctx).pop(),
          ),
        ],
        child: TuiSelect<int>(
          options: [for (final l in safeLevels) (l, levelLabel(l))],
          value: gate.level,
          onChanged: (l) async {
            Navigator.of(ctx).pop();
            await gate.setLevel(l);
          },
        ),
      ),
    );

/// What this tab trusts, each kind with a way to take the trust back: the
/// session's and the one saved with the connection.
Future<void> _revokeTrust(BuildContext context, DbSafetyGate gate) =>
    showDialog<void>(
      context: context,
      builder: (ctx) => ListenableBuilder(
        listenable: gate,
        builder: (ctx, _) => TuiDialog(
          title: 'Trusted',
          message: gate.trusted.isEmpty
              ? 'Nothing is trusted now.'
              : 'Changes of these kinds go without asking.',
          detail:
              'Destructive commands still ask, and read-only still refuses.',
          actions: [
            TuiButton(
              label: 'Close',
              variant: TuiButtonVariant.secondary,
              onPressed: () => Navigator.of(ctx).pop(),
            ),
          ],
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                for (final k in gate.trusted)
                  Padding(
                    padding: const EdgeInsets.only(bottom: 6),
                    child: Row(
                      children: [
                        Expanded(child: Text(trustLabel(k))),
                        Flexible(
                          child: TuiButton(
                            label: 'Revoke ${trustLabel(k)}',
                            variant: TuiButtonVariant.secondary,
                            onPressed: () => gate.revoke(k),
                          ),
                        ),
                      ],
                    ),
                  ),
              ],
            ),
          ),
        ),
      ),
    );
