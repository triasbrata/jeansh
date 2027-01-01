/// Settings › Agents › API providers: custom Anthropic-compatible API
/// endpoints managed on each connected Agent mode host via
/// `jeansh-agent providers`. API keys are sent strictly over stdin and stored
/// only on the host (mode 0600); they are never synced or logged.
library;

import 'dart:async';

import 'package:flutter/material.dart';

import '../agent/agent_cli.dart';
import '../agent/agent_wake_hooks.dart';
import '../agent/workspace.dart' show agentIdFrom, validAgentId;
import '../models/host_profile.dart';
import 'settings_hooks.dart' show AskPerHost;
import 'settings_rows.dart';
import 'toast.dart';
import 'tui.dart';

const _title = 'API providers';
const _hostOnlyNote =
    'Configure custom Anthropic (via Claude Code) or pure-HTTP OpenAI-compatible '
    'endpoints. API keys are stored only on each host (mode 0600) and are never '
    'synced or logged.';

/// Validates a provider base URL client-side before sending to the host
/// (the host enforces the exact same rule).
String? validateProviderUrlInput(String raw) {
  final s = raw.trim();
  if (s.isEmpty) return 'Base URL is required.';
  final uri = Uri.tryParse(s);
  if (uri == null || uri.host.isEmpty) return 'Enter a valid URL.';
  final scheme = uri.scheme.toLowerCase();
  if (scheme != 'https' && scheme != 'http') {
    return 'Use https:// (or http:// for localhost / private hosts).';
  }
  if (uri.userInfo.isNotEmpty) {
    return 'Do not include credentials in the URL.';
  }
  if (scheme == 'http' && !_isLoopbackOrPrivateHost(uri.host)) {
    return 'http:// is only allowed for localhost or private RFC1918 hosts; use https://.';
  }
  return null;
}

bool _isLoopbackOrPrivateHost(String host) {
  final h = host.toLowerCase();
  if (h == 'localhost' || h.endsWith('.localhost') || h == '::1') return true;
  final parts = h.split('.');
  if (parts.length != 4) return false;
  final octets = [for (final p in parts) int.tryParse(p)];
  if (octets.any((o) => o == null || o < 0 || o > 255)) return false;
  final a = octets[0]!;
  final b = octets[1]!;
  if (a == 127 || a == 10) return true;
  if (a == 172 && b >= 16 && b <= 31) return true;
  if (a == 192 && b == 168) return true;
  return false;
}

class ProvidersPerHost extends StatefulWidget {
  const ProvidersPerHost({super.key, this.onChanged});

  /// Optional callback invoked with the host ID after a provider is added,
  /// edited, or removed so callers can refresh discovered host backends.
  final ValueChanged<String>? onChanged;

  @override
  State<ProvidersPerHost> createState() => _ProvidersPerHostState();
}

class _ProvidersPerHostState extends State<ProvidersPerHost>
    with AskPerHost<ProvidersPerHost> {
  /// Providers reported by each host; null when the host's helper is too old
  /// to support `jeansh-agent providers`.
  final _providers = <String, List<ApiProvider>?>{};

  @override
  Future<void> ask(HostProfile host, AgentCli cli) => holding(host, () async {
    String? why;
    List<ApiProvider>? list;
    try {
      list = await cli.providersList();
    } catch (e) {
      why = e is AgentCliException && !e.message.contains('\n')
          ? e.message
          : 'The host did not answer.';
    }
    if (!mounted) return;
    setState(() {
      if (why == null) _providers[host.id] = list;
    });
    if (why != null && shown) {
      showToast(
        context,
        '${host.displayName}: $why',
        type: TuiToastType.warning,
        logAs: 'api providers',
      );
    }
  });

  Future<void> _addOrEdit(
    HostProfile host,
    AgentCli cli, {
    ApiProvider? existing,
  }) async {
    final input = await showApiProviderDialog(
      context,
      hostName: host.displayName,
      existing: existing,
    );
    if (input == null || !mounted) return;
    await holding(host, () async {
      try {
        await cli.setProvider(input);
        final refreshed = await cli.providersList();
        if (!mounted) return;
        setState(() => _providers[host.id] = refreshed);
        widget.onChanged?.call(host.id);
        showToast(
          context,
          existing == null
              ? 'Saved ${input.name} on ${host.displayName}.'
              : 'Updated ${input.name} on ${host.displayName}.',
          type: TuiToastType.success,
          logAs: 'api providers',
        );
      } catch (e) {
        if (!mounted) return;
        final why = e is AgentCliException && !e.message.contains('\n')
            ? e.message
            : 'Could not save provider on ${host.displayName}.';
        showToast(
          context,
          why,
          type: TuiToastType.warning,
          logAs: 'api providers',
        );
      }
    });
  }

  Future<void> _remove(
    HostProfile host,
    AgentCli cli,
    ApiProvider provider,
  ) async {
    final confirmed = await showTuiConfirmDialog(
      context,
      title: 'Remove ${provider.name}?',
      message:
          'Removes ${provider.name} (${provider.baseUrl}) and its stored API '
          'key from ${host.displayName}.',
      confirmLabel: 'Remove',
      confirmVariant: TuiButtonVariant.danger,
      cancelDefault: true,
    );
    if (!confirmed || !mounted) return;
    await holding(host, () async {
      try {
        await cli.removeProvider(provider.id);
        final refreshed = await cli.providersList();
        if (!mounted) return;
        setState(() => _providers[host.id] = refreshed);
        widget.onChanged?.call(host.id);
        showToast(
          context,
          'Removed ${provider.name} from ${host.displayName}.',
          type: TuiToastType.info,
          logAs: 'api providers',
        );
      } catch (e) {
        if (!mounted) return;
        final why = e is AgentCliException && !e.message.contains('\n')
            ? e.message
            : 'Could not remove provider.';
        showToast(
          context,
          why,
          type: TuiToastType.warning,
          logAs: 'api providers',
        );
      }
    });
  }

  Widget _providerTile(
    HostProfile host,
    AgentCli cli,
    ApiProvider provider,
    bool asking,
  ) => TuiBox(
    expanded: false,
    child: Row(
      spacing: TermulCards.buttonGap,
      children: [
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            spacing: 2,
            children: [
              Wrap(
                spacing: 6,
                runSpacing: 4,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  TuiText(provider.name, bold: true),
                  TuiBadge(
                    label: provider.isOpenAIHttp ? 'OpenAI HTTP' : 'Anthropic',
                    tone: TuiTextTone.muted,
                  ),
                  TuiBadge(
                    label: provider.hasKey ? 'Key saved (0600)' : 'No key',
                    tone: provider.hasKey ? TuiTextTone.green : TuiTextTone.dim,
                  ),
                  if (provider.defaultModel.isNotEmpty)
                    TuiBadge(
                      label: provider.defaultModel,
                      tone: TuiTextTone.muted,
                    ),
                ],
              ),
              TuiText(
                '${provider.baseUrl} · ${provider.backendId}',
                tone: TuiTextTone.dim,
                size: 12,
              ),
            ],
          ),
        ),
        TuiButton(
          key: ValueKey('provider-edit:${host.id}:${provider.id}'),
          label: 'Edit',
          variant: TuiButtonVariant.secondary,
          size: TuiButtonSize.small,
          onPressed: asking
              ? null
              : () => unawaited(_addOrEdit(host, cli, existing: provider)),
        ),
        TuiButton(
          key: ValueKey('provider-remove:${host.id}:${provider.id}'),
          label: 'Remove',
          variant: TuiButtonVariant.danger,
          size: TuiButtonSize.small,
          onPressed: asking
              ? null
              : () => unawaited(_remove(host, cli, provider)),
        ),
      ],
    ),
  );

  Widget _hostRow(HostProfile host) {
    final cli = AgentWakeHooks.cliFor(host.id);
    final asking = busy.contains(host.id);
    final list = _providers[host.id];
    final supported = list != null;
    final subtitle = cli == null
        ? 'connect to manage'
        : asking
        ? 'checking…'
        : supported
        ? list.isEmpty
              ? 'No custom API providers configured'
              : '${list.length} ${list.length == 1 ? 'provider' : 'providers'} configured'
        : _providers.containsKey(host.id)
        ? 'needs a newer jeansh-agent'
        : 'not read';

    return SettingRow(
      key: ValueKey('providers-host:${host.id}'),
      title: host.displayName,
      subtitle: subtitle,
      control: cli == null || !supported
          ? null
          : TuiButton(
              key: ValueKey('provider-add:${host.id}'),
              label: 'Add provider',
              variant: TuiButtonVariant.secondary,
              size: TuiButtonSize.small,
              onPressed: asking ? null : () => unawaited(_addOrEdit(host, cli)),
            ),
      below: cli != null && supported && list.isNotEmpty
          ? Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              spacing: TermulCards.buttonGap,
              children: [
                for (final p in list) _providerTile(host, cli, p, asking),
              ],
            )
          : null,
    );
  }

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      const SettingRow(title: _title, subtitle: _hostOnlyNote),
      for (final host in hosts ?? const <HostProfile>[]) _hostRow(host),
    ],
  );
}

/// Shows the TuiDialog form to add or edit an Anthropic-compatible API
/// provider on a host. Returns null if cancelled.
Future<ApiProviderInput?> showApiProviderDialog(
  BuildContext context, {
  required String hostName,
  ApiProvider? existing,
}) => showDialog<ApiProviderInput>(
  context: context,
  barrierColor: TermulCards.scrim(TermulThemeData.page(context).palette),
  builder: (ctx) => _ApiProviderDialog(hostName: hostName, existing: existing),
);

class _ApiProviderDialog extends StatefulWidget {
  const _ApiProviderDialog({required this.hostName, this.existing});

  final String hostName;
  final ApiProvider? existing;

  @override
  State<_ApiProviderDialog> createState() => _ApiProviderDialogState();
}

class _ApiProviderDialogState extends State<_ApiProviderDialog> {
  final _formKey = GlobalKey<FormState>();
  late final TextEditingController _name = TextEditingController(
    text: widget.existing?.name ?? '',
  );
  late final TextEditingController _baseUrl = TextEditingController(
    text: widget.existing?.baseUrl ?? '',
  );
  late final TextEditingController _apiKey = TextEditingController();
  late final TextEditingController _defaultModel = TextEditingController(
    text: widget.existing?.defaultModel ?? '',
  );
  late String _kind = widget.existing?.kind ?? ApiProvider.kindAnthropic;
  bool _obscureKey = true;

  @override
  void dispose() {
    _name.dispose();
    _baseUrl.dispose();
    _apiKey.dispose();
    _defaultModel.dispose();
    super.dispose();
  }

  void _submit() {
    if (!(_formKey.currentState?.validate() ?? false)) return;
    final name = _name.text.trim();
    final id = widget.existing?.id ?? agentIdFrom(name, fallback: 'api');
    final safeId = validAgentId(id) ? id : 'api';
    Navigator.pop(
      context,
      ApiProviderInput(
        id: safeId,
        name: name,
        baseUrl: _baseUrl.text.trim(),
        apiKey: _apiKey.text.trim(),
        defaultModel: _defaultModel.text.trim(),
        kind: _kind,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final editing = widget.existing != null;
    final isOpenAI = _kind == ApiProvider.kindOpenAIHttp;
    return TuiDialog(
      title: editing ? 'Edit API provider' : 'Add API provider',
      message:
          'Stored on ${widget.hostName}. API keys are saved only on the host '
          'in a 0600 secret file and never leave the host.',
      actions: [
        TuiButton(
          label: 'Cancel',
          variant: TuiButtonVariant.secondary,
          onPressed: () => Navigator.pop(context),
        ),
        TuiButton(
          key: const ValueKey('provider-save'),
          label: editing ? 'Save' : 'Add',
          variant: TuiButtonVariant.primary,
          onPressed: _submit,
        ),
      ],
      child: Form(
        key: _formKey,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          spacing: 12,
          children: [
            Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              spacing: 6,
              children: [
                const TuiText(
                  'Provider Type',
                  tone: TuiTextTone.muted,
                  size: 12,
                ),
                TuiSelect<String>(
                  key: const ValueKey('provider-field-kind'),
                  options: const [
                    (ApiProvider.kindAnthropic, 'Anthropic (via Claude Code)'),
                    (
                      ApiProvider.kindOpenAIHttp,
                      'OpenAI-compatible (Pure HTTP)',
                    ),
                  ],
                  value: _kind,
                  onChanged: (v) => setState(() => _kind = v),
                ),
              ],
            ),
            TuiField(
              key: const ValueKey('provider-field-name'),
              label: 'Name',
              hint: isOpenAI ? 'e.g. Local Ollama' : 'e.g. LiteLLM Proxy',
              controller: _name,
              autofocus: !editing,
              textInputAction: TextInputAction.next,
              validator: (v) =>
                  (v ?? '').trim().isEmpty ? 'Name is required.' : null,
            ),
            TuiField(
              key: const ValueKey('provider-field-url'),
              label: 'Base URL',
              hint: isOpenAI
                  ? 'https://api.openai.com/v1 or http://127.0.0.1:11434'
                  : 'https://api.example.com or http://127.0.0.1:4000',
              controller: _baseUrl,
              mono: true,
              autocorrect: false,
              enableSuggestions: false,
              textInputAction: TextInputAction.next,
              validator: (v) => validateProviderUrlInput(v ?? ''),
            ),
            TuiField(
              key: const ValueKey('provider-field-key'),
              label: 'API Key',
              hint: editing && widget.existing!.hasKey
                  ? 'Leave blank to keep existing key'
                  : isOpenAI
                  ? 'sk-… (optional for local Ollama/vLLM)'
                  : 'sk-ant-…',
              helper: 'Sent over stdin; saved on host as 0600 only.',
              controller: _apiKey,
              obscure: _obscureKey,
              mono: true,
              autocorrect: false,
              enableSuggestions: false,
              enableIMEPersonalizedLearning: false,
              textInputAction: TextInputAction.next,
              suffix: TuiButton(
                label: _obscureKey ? 'Show' : 'Hide',
                variant: TuiButtonVariant.ghost,
                size: TuiButtonSize.small,
                onPressed: () => setState(() => _obscureKey = !_obscureKey),
              ),
            ),
            TuiField(
              key: const ValueKey('provider-field-model'),
              label: 'Default Model (optional)',
              hint: isOpenAI
                  ? 'e.g. gpt-4o or llama3.2'
                  : 'e.g. claude-sonnet-4-5',
              controller: _defaultModel,
              mono: true,
              autocorrect: false,
              enableSuggestions: false,
              textInputAction: TextInputAction.done,
              onSubmitted: (_) => _submit(),
            ),
          ],
        ),
      ),
    );
  }
}
