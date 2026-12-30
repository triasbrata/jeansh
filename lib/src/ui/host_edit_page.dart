import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;

import 'package:file_picker/file_picker.dart' show FilePicker;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../agent/agent_ensure.dart';
import '../app_name.dart';
import '../data/host_repository.dart';
import '../data/profile_store.dart';
import '../data/secret_store.dart';
import '../data/ssh_keygen.dart';
import '../models/host_profile.dart';
import '../net/wol.dart';
import '../notifications/notify_key.dart';
import '../platform.dart';
import '../session/authorize_key.dart';
import '../session/session_manager.dart' show LiveSession;
import '../telemetry/tap_log.dart';
import 'key_tools.dart';
import 'ssh_target.dart';
import 'termul/tui_swatch.dart';
import 'toast.dart';
import 'tui.dart';
import 'v2/profile_bar.dart';
import 'v2/shell.dart' show V2Shell;

/// The most a key file may hold. A private key is a few KB, so a larger file
/// is something else, and is refused before it is read.
const maxKeyFileBytes = 64 * 1024;

const _keyFileTooBig =
    'That file is over 64 KB\n'
    'A private key is a few KB. Pick the key file itself.';

/// A private key from BEGIN to its own END: OpenSSH's format, PKCS#1 RSA
/// (encrypted or not), SEC1 EC, DSA, and PKCS#8 plain or encrypted.
final _privateKeyBlock = RegExp(
  r'-----BEGIN ((?:OPENSSH |RSA |EC |DSA |ENCRYPTED )?PRIVATE KEY)-----'
  r'[\s\S]+-----END \1-----',
);

/// A public key: an authorized_keys line (`ssh-ed25519 AAAA…`), or a PEM or
/// RFC 4716 block.
final _publicKey = RegExp(
  r'^(?:ssh-|ecdsa-|sk-)\S+ AAAA|PUBLIC KEY-----',
  multiLine: true,
);

/// The text of the private key in a key file's [bytes], to be stored as is,
/// the way a pasted key is. Throws a [FormatException] whose message tells
/// the user why the file is not one: a heading, then what to do.
String privateKeyFromFile(List<int> bytes) {
  if (bytes.length > maxKeyFileBytes) {
    throw const FormatException(_keyFileTooBig);
  }
  final text = utf8.decode(bytes, allowMalformed: true);
  if (text.contains('\uFFFD') || text.contains('\x00')) {
    throw const FormatException(
      "That file isn't text\n"
      'A private key file is text, with a BEGIN … PRIVATE KEY line.',
    );
  }
  if (_privateKeyBlock.hasMatch(text)) return text;
  // dartssh2 reads no PuTTY keys.
  if (text.trimLeft().startsWith('PuTTY-User-Key-File-')) {
    throw const FormatException(
      "That's a PuTTY key (.ppk)\n"
      'Convert it to OpenSSH format first: '
      'puttygen key.ppk -O private-openssh -o key',
    );
  }
  if (_publicKey.hasMatch(text)) {
    throw const FormatException(
      "That's the public half of the key\n"
      'Pick the private file: the one without .pub, like id_ed25519.',
    );
  }
  throw const FormatException(
    "That file isn't a private key\n"
    'Pick an OpenSSH or PEM private key, the file with a BEGIN … PRIVATE '
    'KEY line.',
  );
}

/// Opens [editor] as the design draws it: a dialog of one size in a wide
/// window, a sheet on a narrow one. The host it saved, or null when it was
/// closed without one. Esc closes either, as Cancel does.
Future<HostProfile?> showHostEditor(BuildContext context, HostEditPage editor) {
  final size = MediaQuery.sizeOf(context);
  if (size.width < V2Shell.narrowBelow) {
    return showTuiSheet<HostProfile>(
      context,
      maxHeightFactor: 0.95,
      builder: (_) => Flexible(child: editor),
    );
  }
  return showDialog<HostProfile>(
    context: context,
    // A tap beside it must not throw away what was typed.
    barrierDismissible: false,
    // The route answers Esc only where a tap beside it closes too.
    builder: (context) => Actions(
      actions: {
        DismissIntent: CallbackAction<DismissIntent>(
          onInvoke: (_) => Navigator.of(context).maybePop(),
        ),
      },
      // Holds the keys while no field does, for Esc to be heard.
      child: FocusScope(
        autofocus: true,
        child: TuiDialogFrame(
          maxWidth: 560,
          // One height whichever tab shows, so the tabs do not jump about.
          child: SizedBox(
            height:
                math.min(600, MediaQuery.sizeOf(context).height - 48) -
                TermulCards.dialogPadding.vertical,
            child: editor,
          ),
        ),
      ),
    ),
  );
}

/// The parts of the form. The dialog shows all but [options] as tabs; the
/// sheet opens on [general] and reaches the rest through [options].
enum HostPanel {
  general('General'),
  options('Host options'),
  signIn('Sign-in'),
  connection('Connection'),
  session('Session'),
  wol('Wake-on-LAN');

  const HostPanel(this.title);

  final String title;
}

/// Adds or edits a saved host: the content of [showHostEditor]'s dialog or
/// sheet.
class HostEditPage extends StatefulWidget {
  const HostEditPage({
    super.key,
    required this.repository,
    required this.secrets,
    this.existing,
    this.notifyKeys,
    this.installKey,
    this.testKey,
    this.agentSession,
    this.connects = false,
    this.onDelete,
    this.onSaved,
    this.wake = const WakeHooks(),
  });

  final HostRepository repository;
  final SecretStore secrets;

  /// The connection "Remove from server" (jeansh-agent) goes over, when the
  /// page is opened from a connected tab.
  final LiveSession? agentSession;

  /// The host the fields are filled from. Null when adding a new host.
  final HostProfile? existing;

  /// Where a saved host's notification key is copied from. Left out, the
  /// page offers none.
  final NotifyKeys? notifyKeys;

  /// Puts a public key line on the host this page edits, over a connection
  /// that is already up. Only given when the page is opened from a connected
  /// tab: left out, the page offers no Install.
  final Future<AuthorizeResult> Function(String publicLine)? installKey;

  /// Signs in to [draft] with only the key [pem] (locked with [passphrase],
  /// which may be empty) and gives back null if that worked, or why not.
  final Future<String?> Function(
    HostProfile draft,
    String pem,
    String passphrase,
  )?
  testKey;

  /// A new host that is connected to as it is added: the button reads
  /// "Add & connect", and nothing goes to [repository] — the secrets typed
  /// go to [secrets], the caller's to keep or drop with the host, which it
  /// saves once the connect says so. [existing] is then the same unsaved
  /// host opened again, never a saved one.
  final bool connects;

  /// "Delete host…" on a saved host: asks, deletes, and says whether it did.
  final Future<bool> Function()? onDelete;

  /// A saved host's edit, and the undoing of it: the host as it now is.
  final void Function(HostProfile host)? onSaved;

  final WakeHooks wake;

  @override
  State<HostEditPage> createState() => _HostEditPageState();
}

/// Explains why there is nothing to fill in for Tailscale SSH, in termul's
/// accent block, as its empty home explains a first connection.
class _TailscaleNotice extends StatelessWidget {
  const _TailscaleNotice();

  @override
  Widget build(BuildContext context) {
    final p = TermulThemeData.of(context).palette;
    final theme = Theme.of(context);
    final ink = p.isLight ? p.panel : p.bg;

    return Container(
      width: double.infinity,
      color: p.accent,
      padding: const EdgeInsets.fromLTRB(20, 24, 20, 24),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            'TAILSCALE SSH',
            style: theme.textTheme.labelSmall!.copyWith(
              color: ink,
              letterSpacing: 0.4,
            ),
          ),
          const SizedBox(height: 12),
          Text(
            'Nothing is stored here: Tailscale checks who you are. The first '
            'connection may ask you to sign in through a link, and it won\'t '
            'ask again until that check expires.\n\n'
            'Use the host\'s tailnet address, and turn on Tailscale SSH there '
            'with tailscale up --ssh.',
            style: theme.textTheme.bodyMedium!.copyWith(
              color: ink,
              height: 1.5,
            ),
          ),
        ],
      ),
    );
  }
}

/// The private key in a file the user picks, or null: none picked, or the
/// file isn't one, which it says.
Future<String?> pickPrivateKeyFile(BuildContext context) async {
  // Any type: key files seldom have an extension.
  final file = await FilePicker.pickFile();
  if (file == null) return null;

  try {
    // Sized before it is read, so no large file lands in memory.
    if (await file.length() > maxKeyFileBytes) {
      throw const FormatException(_keyFileTooBig);
    }
    return privateKeyFromFile(await file.readAsBytes());
  } on Exception catch (error) {
    if (context.mounted) {
      showToast(
        context,
        error is FormatException ? error.message : "Couldn't read that file",
        type: TuiToastType.warning,
        duration: const Duration(seconds: 6),
      );
    }
    return null;
  } finally {
    // Android's picker hands over a copy in the app's cache
    // (cache/file_picker/), and a private key must not stay there in plain
    // text: this deletes every copy it made. Not a delete of file.path,
    // which on a desktop is the user's own key file.
    await FilePicker.clearTemporaryFiles();
  }
}

/// A password field whose eye shows or masks what was typed. Shown or not, it
/// stays out of the keyboard's suggestions and out of what it learns.
class SecretField extends StatefulWidget {
  const SecretField({
    super.key,
    required this.controller,
    required this.label,
    required this.what,
    this.helper,
    this.hint,
    this.autofocus = false,
    this.errorText,
    this.onSubmitted,
  });

  final TextEditingController controller;
  final String label;
  final bool autofocus;
  final String? errorText;
  final ValueChanged<String>? onSubmitted;

  /// What it holds, as the eye's tooltip names it: "password", "passphrase".
  final String what;
  final String? helper;
  final String? hint;

  @override
  State<SecretField> createState() => SecretFieldState();
}

class SecretFieldState extends State<SecretField> {
  var _shown = false;

  @override
  Widget build(BuildContext context) {
    final p = TermulThemeData.of(context).palette;
    return TuiField(
      label: widget.label,
      controller: widget.controller,
      hint: widget.hint,
      helper: widget.helper,
      obscure: !_shown,
      autofocus: widget.autofocus,
      errorText: widget.errorText,
      onSubmitted: widget.onSubmitted,
      textInputAction: widget.onSubmitted == null ? null : TextInputAction.done,
      // Masked, the platform already keeps it from the keyboard; shown, only
      // these do.
      autocorrect: false,
      enableSuggestions: false,
      enableIMEPersonalizedLearning: false,
      suffix: IconButton(
        tooltip: '${_shown ? 'Hide' : 'Show'} ${widget.what}',
        color: p.dim,
        icon: Icon(_shown ? Icons.visibility_off : Icons.visibility),
        onPressed: () => setState(() => _shown = !_shown),
      ),
    );
  }
}

class _HostEditPageState extends State<HostEditPage> {
  final _formKey = GlobalKey<FormState>();

  late final TextEditingController _label;
  late final TextEditingController _host;
  late final TextEditingController _altHost;
  late final TextEditingController _port;
  late final TextEditingController _username;
  late final TextEditingController _fileRoot;
  final _password = TextEditingController();
  final _privateKey = TextEditingController();
  final _passphrase = TextEditingController();

  late SshAuthMethod _authMethod;
  late bool _forwardPorts;
  late bool _useTmux;
  late bool _agentMode;
  late bool _recordPanes;
  late bool _installOpenCommand;
  late String _jumpHostId;
  late bool _wol;
  late bool _wolAuto;
  late final TextEditingController _wolMac;
  HostEnvironment? _environment;
  ProfileColour? _colour;

  HostPanel _panel = HostPanel.general;

  /// The key is in the store for this host, though it may not parse: an
  /// encrypted one does not.
  bool _hasStoredKey = false;
  bool _hasTypedKey = false;

  /// What signing in was before Tailscale SSH was switched on.
  SshAuthMethod _beforeTailscale = SshAuthMethod.password;

  final _hostFocus = FocusNode();
  final _keyFocus = FocusNode();
  int _hostLength = 0;

  /// The hosts this one can jump through: every other saved host, once read.
  List<HostProfile>? _jumpHosts;
  bool _saving = false;

  /// The public half of the key shown: what a key just generated knows, which
  /// is its comment, or what the key in the field gives, or the key already
  /// stored for this host when the field is left blank.
  PublicKeyInfo? _publicInfo;
  PublicKeyInfo? _storedInfo;
  String? _generatedPem;
  PublicKeyInfo? _generatedInfo;

  /// An install or a test of the key is under way.
  bool _keyBusy = false;

  /// A saved host is being edited, rather than one added.
  bool get _isEditing => widget.existing != null && !widget.connects;

  String get _title =>
      _isEditing ? 'Edit host · ${widget.existing!.displayName}' : 'Add host';

  String get _primary => _isEditing
      ? 'Save'
      : widget.connects
      ? 'Add & connect'
      : 'Save host';

  @override
  void initState() {
    super.initState();
    final existing = widget.existing;
    _label = TextEditingController(text: existing?.label ?? '');
    _host = TextEditingController(text: existing?.host ?? '');
    _altHost = TextEditingController(text: existing?.altHost ?? '');
    _port = TextEditingController(text: '${existing?.port ?? 22}');
    _username = TextEditingController(text: existing?.username ?? '');
    _fileRoot = TextEditingController(text: existing?.fileRoot ?? '');
    _authMethod = existing?.authMethod ?? SshAuthMethod.password;
    _forwardPorts = existing?.forwardPorts ?? false;
    _useTmux = existing?.useTmux ?? false;
    _agentMode = existing?.agentMode ?? false;
    _recordPanes = existing?.recordPanes ?? false;
    _installOpenCommand =
        existing?.installOpenCommand ?? installOpenCommandDefault;
    _jumpHostId = existing?.jumpHostId ?? '';
    _wol = existing?.wol ?? false;
    _wolAuto = existing?.wolAuto ?? true;
    _wolMac = TextEditingController(
      text: existing != null && !existing.wolAuto ? existing.wolMac : '',
    );
    // The design's pick for a new host; a saved one keeps what it has.
    _environment = existing == null
        ? HostEnvironment.dev
        : existing.environment;
    _colour = existing == null ? ProfileColour.purple : existing.spaceColour;
    _hostLength = _host.text.length;
    _hostFocus.addListener(() {
      if (!_hostFocus.hasFocus) _applyTarget();
    });
    _privateKey.addListener(_refreshPublic);
    unawaited(_loadJumpHosts());
    if (existing != null && existing.authMethod == SshAuthMethod.privateKey) {
      unawaited(_loadStoredKey(existing.id));
    }
  }

  /// The public half of the key this host already signs in with, so it can be
  /// copied without pasting the private key again. The private key is read
  /// only to be parsed, and not kept.
  Future<void> _loadStoredKey(String id) async {
    final pem = await widget.secrets.read(SecretKeys.privateKey(id));
    if (!mounted || pem == null || pem.isEmpty) return;
    setState(() => _hasStoredKey = true);
    _storedInfo = publicInfoFromPem(pem);
    _refreshPublic();
  }

  void _refreshPublic() {
    final text = _privateKey.text.trim();
    final PublicKeyInfo? info;
    if (text.isEmpty) {
      info = _storedInfo;
    } else if (_generatedPem != null && _privateKey.text == _generatedPem) {
      info = _generatedInfo;
    } else {
      info = publicInfoFromPem(text);
    }
    if (info?.line == _publicInfo?.line && text.isNotEmpty == _hasTypedKey) {
      return;
    }
    if (mounted) {
      setState(() {
        _publicInfo = info;
        _hasTypedKey = text.isNotEmpty;
      });
    }
  }

  /// Names a file after the key's kind, as ssh-keygen does.
  String get _publicFileName {
    final type = _publicInfo?.type ?? '';
    final kind = type.startsWith('ecdsa')
        ? 'ecdsa'
        : type == 'ssh-rsa'
        ? 'rsa'
        : 'ed25519';
    return 'id_$kind.pub';
  }

  /// A `ssh user@host -p 22` or `user@host` in the Host field, taken apart
  /// into the fields it names.
  void _applyTarget() {
    final target = parseSshTarget(_host.text);
    if (target == null) return;
    setState(() {
      _host.text = target.host;
      _hostLength = target.host.length;
      if (target.user case final user?) _username.text = user;
      if (target.port case final port?) _port.text = '$port';
    });
  }

  /// Taken apart at once when it is pasted; typed, it waits for the field to
  /// be left.
  void _hostChanged(String text) {
    final pasted = text.length - _hostLength > 1;
    _hostLength = text.length;
    if (pasted && (text.startsWith('ssh ') || text.contains('@'))) {
      _applyTarget();
    }
  }

  Future<void> _generateKey() async {
    _applyTarget();
    final user = _username.text.trim();
    final result = await showKeyGenerator(
      context,
      comment: '${user.isEmpty ? 'me' : user}@jeansh',
    );
    if (result == null || !mounted) return;
    final key = result.key;
    setState(() {
      _authMethod = SshAuthMethod.privateKey;
      _generatedPem = key.privatePem;
      _generatedInfo = PublicKeyInfo(
        line: key.publicLine,
        fingerprint: key.fingerprint,
        type: key.publicLine.split(' ').first,
      );
      _passphrase.text = result.passphrase;
      _privateKey.text = key.privatePem;
    });
    _refreshPublic();
  }

  /// Copies another saved host's key into this one's fields: each host keeps
  /// a copy of its own, as Duplicate makes one.
  Future<void> _useOtherKey() async {
    final hosts = await widget.repository.inProfile(_profile);
    final choices = <KeyHostChoice>[];
    for (final host in hosts) {
      if (host.id == widget.existing?.id) continue;
      if (host.authMethod != SshAuthMethod.privateKey) continue;
      final pem = await widget.secrets.read(SecretKeys.privateKey(host.id));
      if (pem == null || pem.isEmpty) continue;
      choices.add((
        hostId: host.id,
        name: host.displayName,
        detail: publicInfoFromPem(pem)?.fingerprint ?? '',
      ));
    }
    if (!mounted) return;
    if (choices.isEmpty) {
      showToast(
        context,
        'No other host has a key saved',
        type: TuiToastType.warning,
      );
      return;
    }
    final id = await showKeyHostPicker(context, choices);
    if (id == null || !mounted) return;
    final pem = await widget.secrets.read(SecretKeys.privateKey(id));
    final passphrase = await widget.secrets.read(SecretKeys.passphrase(id));
    if (!mounted || pem == null) return;
    setState(() {
      _authMethod = SshAuthMethod.privateKey;
      _privateKey.text = pem;
      _passphrase.text = passphrase ?? '';
    });
  }

  /// The key the page would save: the field, or the one stored when it is
  /// blank.
  Future<String?> _currentPem() async {
    if (_privateKey.text.trim().isNotEmpty) return _privateKey.text;
    final existing = widget.existing;
    if (existing == null) return null;
    return widget.secrets.read(SecretKeys.privateKey(existing.id));
  }

  Future<void> _installKey() async {
    final info = _publicInfo;
    final install = widget.installKey;
    if (info == null || install == null) return;
    setState(() => _keyBusy = true);
    final AuthorizeResult result;
    try {
      result = await install(info.line);
    } on AuthorizeKeyException catch (error) {
      if (mounted) {
        showToast(
          context,
          error.message,
          type: TuiToastType.warning,
          duration: const Duration(seconds: 6),
        );
      }
      return;
    } finally {
      if (mounted) setState(() => _keyBusy = false);
    }
    if (!mounted) return;
    showToast(
      context,
      result == AuthorizeResult.added
          ? 'Key added\nIt is in ~/.ssh/authorized_keys on this host.'
          : 'This host already trusts that key\nNothing was changed.',
      type: TuiToastType.success,
      duration: const Duration(seconds: 4),
    );
    if (widget.testKey == null) return;
    final test = await showTuiConfirmDialog(
      context,
      title: 'Test the key',
      message: 'Sign in with this key now?',
      detail:
          '$appName opens one more connection with only the key. Save the host '
          'afterwards to sign in with it from now on.',
      confirmLabel: 'Test',
      confirmVariant: TuiButtonVariant.primary,
    );
    if (test && mounted) await _testKey();
  }

  Future<void> _testKey() async {
    final test = widget.testKey;
    final existing = widget.existing;
    if (test == null || existing == null) return;
    final pem = await _currentPem();
    if (pem == null || !mounted) return;
    setState(() => _keyBusy = true);
    final String? problem;
    try {
      problem = await test(
        existing.copyWith(
          host: _host.text.trim().isEmpty ? existing.host : _host.text.trim(),
          port: int.tryParse(_port.text.trim()) ?? existing.port,
          username: _username.text.trim().isEmpty
              ? existing.username
              : _username.text.trim(),
          authMethod: SshAuthMethod.privateKey,
        ),
        pem,
        _passphrase.text,
      );
    } finally {
      if (mounted) setState(() => _keyBusy = false);
    }
    if (!mounted) return;
    if (problem == null) {
      setState(() => _authMethod = SshAuthMethod.privateKey);
      showToast(
        context,
        'Signed in with the key\nSave the host to use it from now on.',
        type: TuiToastType.success,
        duration: const Duration(seconds: 5),
      );
    } else {
      showToast(
        context,
        "The key didn't sign in\n$problem",
        type: TuiToastType.error,
        duration: const Duration(seconds: 6),
      );
    }
  }

  /// Whose keys and jump hosts this host can take.
  String get _profile => widget.existing?.profile ?? profileStore.activeId;

  /// Shows [panel], as a tab or a sheet's row does.
  void _show(HostPanel panel) {
    final focus = FocusManager.instance.primaryFocus;
    // A field lets go. A scope holding the keys keeps them: unfocused, it
    // passes them out of the dialog, and Esc is no longer heard.
    if (focus is! FocusScopeNode) focus?.unfocus();
    setState(() => _panel = panel);
  }

  /// The panel a sheet's back goes to.
  HostPanel get _parent =>
      _panel == HostPanel.options ? HostPanel.general : HostPanel.options;

  Future<void> _loadJumpHosts() async {
    final hosts = [
      for (final host in await widget.repository.inProfile(_profile))
        if (host.id != widget.existing?.id) host,
    ];
    if (!mounted) return;
    setState(() {
      _jumpHosts = hosts;
      // A jump host deleted since is no jump host at all.
      if (!hosts.any((host) => host.id == _jumpHostId)) _jumpHostId = '';
    });
  }

  @override
  void dispose() {
    for (final controller in [
      _label,
      _host,
      _altHost,
      _port,
      _username,
      _fileRoot,
      _wolMac,
      _password,
      _privateKey,
      _passphrase,
    ]) {
      controller.dispose();
    }
    _hostFocus.dispose();
    _keyFocus.dispose();
    super.dispose();
  }

  /// Puts the key in a file the user picks into the key field.
  Future<void> _chooseKeyFile() async {
    final key = await pickPrivateKeyFile(context);
    if (key == null || !mounted) return;
    setState(() => _authMethod = SshAuthMethod.privateKey);
    _privateKey.text = key;
  }

  /// This host's `LC_SSHBOX_KEY`, for a server whose sshd will not take it
  /// with the connection.
  Future<void> _copyNotifyKey() async {
    final value = await widget.notifyKeys!.valueFor(widget.existing!.id);
    if (!mounted) return;
    if (value == null) {
      showToast(
        context,
        'No notification key yet\nThis host gets one when it next connects.',
        type: TuiToastType.warning,
        duration: const Duration(seconds: 3),
      );
      return;
    }
    await Clipboard.setData(ClipboardData(text: value));
    if (mounted) {
      showToast(context, 'Notification key copied', type: TuiToastType.success);
    }
  }

  /// The MAC Wake would use as the form stands: the typed one, or the one
  /// found, and null when there is none.
  String? get _knownMac => _wolAuto
      ? (widget.existing?.wolMac.isEmpty ?? true)
            ? null
            : widget.existing!.wolMac
      : normaliseMac(_wolMac.text);

  Future<void> _save() async {
    _applyTarget();
    final invalid = _formKey.currentState!.validateGranularly();
    if (invalid.isNotEmpty) {
      // The first of them, wherever it is: its tab, then the field itself.
      final field = invalid.first.context;
      final scope = field.findAncestorWidgetOfExactType<_PanelScope>()!;
      setState(() => _panel = scope.panel);
      await WidgetsBinding.instance.endOfFrame;
      if (field.mounted) await Scrollable.ensureVisible(field);
      return;
    }

    setState(() => _saving = true);

    final existing = widget.existing;
    final id = existing?.id ?? DateTime.now().microsecondsSinceEpoch.toString();

    final profile = HostProfile(
      id: id,
      label: _label.text.trim(),
      host: _host.text.trim(),
      altHost: _altHost.text.trim(),
      username: _username.text.trim(),
      port: int.parse(_port.text.trim()),
      authMethod: _authMethod,
      fileRoot: _fileRoot.text.trim(),
      forwardPorts: _forwardPorts,
      useTmux: _useTmux,
      agentMode: _agentMode,
      recordPanes: _recordPanes,
      installOpenCommand: _installOpenCommand,
      jumpHostId: _jumpHostId,
      wol: _wol && _knownMac != null,
      wolAuto: _wolAuto,
      wolMac: _knownMac ?? '',
      wolFound: _wolAuto ? (existing?.wolFound ?? '') : '',
      // Not the form's: the host says it again on its next connect.
      os: existing?.os,
      // Known to the connect before the host is saved: its key is pinned in
      // its own profile.
      profileId: existing?.profileId ?? profileStore.stamp,
      environment: _environment,
      spaceColour: _colour,
    );

    // Blank means "keep whatever is already stored", so editing a host to
    // change its port never silently wipes its credentials.
    final typed = {
      SecretKeys.password(id): _password.text,
      SecretKeys.privateKey(id): _privateKey.text,
      SecretKeys.passphrase(id): _passphrase.text,
    }..removeWhere((_, value) => value.isEmpty);
    // What an edit's Undo puts back.
    final before = {
      if (_isEditing)
        for (final key in typed.keys) key: await widget.secrets.read(key),
    };

    if (!widget.connects) await widget.repository.upsert(profile);
    for (final MapEntry(:key, :value) in typed.entries) {
      await widget.secrets.write(key, value);
    }

    if (!mounted) return;
    if (_isEditing) {
      final repository = widget.repository;
      final secrets = widget.secrets;
      final onSaved = widget.onSaved;
      onSaved?.call(profile);
      showToast(
        context,
        'Saved ${profile.displayName}',
        type: TuiToastType.success,
        duration: const Duration(seconds: 5),
        action: (
          label: 'Undo',
          onPressed: () async {
            await repository.upsert(existing!);
            for (final MapEntry(:key, :value) in before.entries) {
              await secrets.write(key, value);
            }
            onSaved?.call(existing);
          },
        ),
      );
    }
    Navigator.of(context).pop(profile);
  }

  Future<void> _delete() async {
    final deleted = await widget.onDelete!();
    if (deleted && mounted) Navigator.of(context).pop();
  }

  @override
  Widget build(BuildContext context) {
    final sheet = MediaQuery.sizeOf(context).width < V2Shell.narrowBelow;
    return PopScope(
      // The system's back leaves a sheet's inner page before the sheet.
      canPop: !sheet || _panel == HostPanel.general,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) _show(_parent);
      },
      child: Material(
        type: MaterialType.transparency,
        child: Form(
          key: _formKey,
          child: sheet ? _sheetLayout(context) : _dialogLayout(context),
        ),
      ),
    );
  }

  /// The page's name, read out as it is written.
  Widget _heading(BuildContext context) {
    final p = TermulThemeData.of(context).palette;
    final title = _panel == HostPanel.general || !_isSheet(context)
        ? _title
        : _panel.title;
    return Semantics(
      header: true,
      container: true,
      label: title,
      excludeSemantics: true,
      child: Text(
        title,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: Theme.of(context).textTheme.headlineMedium!
            .copyWith(color: p.text, fontSize: 18),
      ),
    );
  }

  bool _isSheet(BuildContext context) =>
      MediaQuery.sizeOf(context).width < V2Shell.narrowBelow;

  Widget _dialogLayout(BuildContext context) {
    final p = TermulThemeData.of(context).palette;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _heading(context),
        const SizedBox(height: 8),
        _Tabs(selected: _panel, onSelected: _show),
        Expanded(
          child: TuiDialogScroll(
            padding: const EdgeInsets.only(top: 16, bottom: 8),
            child: _panels(context, sheet: false),
          ),
        ),
        const SizedBox(height: 12),
        Row(
          children: [
            if (widget.onDelete != null)
              TermulTextAction(
                label: 'Delete host…',
                text: 'Delete host…',
                color: p.red,
                onTap: _delete,
              ),
            const Spacer(),
            TuiButton(
              label: 'Cancel',
              logName: 'Cancel',
              variant: TuiButtonVariant.secondary,
              onPressed: () => Navigator.of(context).pop(),
            ),
            const SizedBox(width: 8),
            TuiButton(
              label: _primary,
              logName: _primary,
              onPressed: _saving ? null : _save,
            ),
          ],
        ),
      ],
    );
  }

  Widget _sheetLayout(BuildContext context) {
    final p = TermulThemeData.of(context).palette;
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(20, 8, 20, 0),
          child: Row(
            children: [
              if (_panel != HostPanel.general) ...[
                TermulTextAction(
                  label: 'Back',
                  text: '←',
                  color: p.dim,
                  onTap: () => _show(_parent),
                ),
                const SizedBox(width: 12),
              ],
              Expanded(child: _heading(context)),
            ],
          ),
        ),
        Flexible(
          child: SingleChildScrollView(
            padding: const EdgeInsets.fromLTRB(20, 16, 20, 8),
            child: _panels(context, sheet: true),
          ),
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(20, 8, 20, 16),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              TuiButton(
                label: _primary,
                logName: _primary,
                centered: true,
                onPressed: _saving ? null : _save,
              ),
              if (widget.onDelete != null) ...[
                const SizedBox(height: 8),
                Center(
                  child: TermulTextAction(
                    label: 'Delete host…',
                    text: 'Delete host…',
                    color: p.red,
                    onTap: _delete,
                  ),
                ),
              ],
            ],
          ),
        ),
      ],
    );
  }

  /// Every panel, the one on show alone taking room: all of them stay built,
  /// so a save checks the fields of the hidden ones too.
  Widget _panels(BuildContext context, {required bool sheet}) => Column(
    mainAxisSize: MainAxisSize.min,
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      for (final panel in HostPanel.values)
        if (sheet || panel != HostPanel.options)
          _PanelScope(
            panel: panel,
            shown: panel == _panel,
            children: switch (panel) {
              HostPanel.general => _general(context, sheet),
              HostPanel.options => _options(),
              HostPanel.signIn => _signIn(context, sheet),
              HostPanel.connection => _connection(context, sheet),
              HostPanel.session => _session(context),
              HostPanel.wol => _wolPanel(context),
            },
          ),
    ],
  );

  static const _gap = SizedBox(height: 16);

  Widget _fieldLabel(String text) => Padding(
    padding: const EdgeInsets.only(bottom: 8),
    child: TuiText(text, tone: TuiTextTone.muted, size: 11, bold: true),
  );

  List<Widget> _general(BuildContext context, bool sheet) {
    final name = TuiField(
      label: 'Name',
      controller: _label,
      hint: 'build box',
      helper: sheet ? 'Optional. Blank shows user@host.' : null,
      textInputAction: TextInputAction.next,
    );
    final environment = sheet
        ? Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              _fieldLabel('Environment'),
              TuiSelect<HostEnvironment?>(
                options: const [
                  (HostEnvironment.dev, 'Dev'),
                  (HostEnvironment.staging, 'Staging'),
                  (HostEnvironment.production, 'Production'),
                ],
                value: _environment,
                // The one already picked, tapped again, is none.
                onChanged: (value) => setState(
                  () => _environment = value == _environment ? null : value,
                ),
              ),
            ],
          )
        : DropdownField<HostEnvironment>(
            label: 'Environment',
            initialValue: _environment,
            allowClear: true,
            emptyLabel: 'None',
            hint: 'None',
            options: const [
              TuiDropdownOption(value: HostEnvironment.dev, label: 'Dev'),
              TuiDropdownOption(
                value: HostEnvironment.staging,
                label: 'Staging',
              ),
              TuiDropdownOption(
                value: HostEnvironment.production,
                label: 'Production',
              ),
            ],
            onChanged: (value) => _environment = value,
          );
    return [
      TuiField(
        label: 'Host',
        controller: _host,
        focusNode: _hostFocus,
        autofocus: widget.existing == null,
        hint: 'user@192.168.1.10',
        helper: "Paste 'ssh user@host -p 22' to fill everything",
        autocorrect: false,
        enableSuggestions: false,
        keyboardType: TextInputType.url,
        textInputAction: TextInputAction.next,
        onChanged: _hostChanged,
        validator: (value) => (value == null || value.trim().isEmpty)
            ? 'A hostname or IP is required'
            : null,
      ),
      _gap,
      if (sheet) ...[
        name,
        _gap,
        environment,
      ] else
        Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Expanded(child: name),
            const SizedBox(width: 16),
            Expanded(child: environment),
          ],
        ),
      _gap,
      _fieldLabel('Space colour'),
      Wrap(
        spacing: 6,
        runSpacing: 6,
        children: [
          for (final colour in ProfileColour.values)
            TuiSwatch(
              color: colour.color,
              label: colour.label,
              selected: colour == _colour,
              onTap: () => setState(() => _colour = colour),
            ),
        ],
      ),
      _gap,
      _keyField(sheet),
      if (sheet) ...[
        _gap,
        TuiSheetOption(
          label: 'Host options',
          leading: const Icon(Icons.tune, size: 18),
          mark: '›',
          selected: false,
          minHeight: 48,
          onTap: () {
            logTap(context, 'Host options', 'row');
            _show(HostPanel.options);
          },
        ),
      ],
    ];
  }

  List<Widget> _options() {
    Widget row(HostPanel panel, String meta) => TuiSheetOption(
      label: panel.title,
      meta: meta,
      minHeight: 48,
      onTap: () {
        logTap(context, panel.title, 'row');
        _show(panel);
      },
    );
    final jump = _jumpHosts
        ?.where((host) => host.id == _jumpHostId)
        .firstOrNull;
    return [
      row(HostPanel.signIn, _keySummary),
      row(
        HostPanel.connection,
        [
          'Port ${_port.text.trim()}',
          jump == null ? 'no jump host' : 'via ${jump.displayName}',
          'Tailscale ${_authMethod == SshAuthMethod.tailscale ? 'on' : 'off'}',
        ].join(' · '),
      ),
      row(
        HostPanel.session,
        'tmux ${_useTmux ? 'on' : 'off'} · '
        'Agent mode ${_agentMode ? 'on' : 'off'}',
      ),
      row(HostPanel.wol, _knownMac ?? (_wolAuto ? 'Auto discovery' : 'Manual')),
    ];
  }

  String get _keySummary => switch (_authMethod) {
    SshAuthMethod.tailscale => 'Tailscale SSH, no key',
    SshAuthMethod.password => 'Password',
    SshAuthMethod.privateKey => switch (_publicInfo) {
      final info? =>
        '${info.type.replaceFirst('ssh-', '')} · ${info.fingerprint}',
      null when _hasTypedKey => 'Pasted key',
      null when _hasStoredKey => 'Saved key',
      null => 'No key yet',
    },
  };

  /// What signs this host in, and the menu that changes it.
  Widget _keyField(bool sheet) => Column(
    mainAxisSize: MainAxisSize.min,
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      _fieldLabel('Key'),
      Builder(
        builder: (context) {
          final p = TermulThemeData.of(context).palette;
          return Semantics(
            button: true,
            label: 'Key: $_keySummary',
            excludeSemantics: true,
            onTap: () => _openKeyMenu(context, sheet),
            child: InkWell(
              onTap: () => _openKeyMenu(context, sheet),
              child: Container(
                padding: const EdgeInsets.symmetric(
                  horizontal: 12,
                  vertical: 12,
                ),
                decoration: BoxDecoration(border: Border.all(color: p.border)),
                child: Row(
                  children: [
                    Icon(Icons.key, size: 16, color: p.muted),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        _keySummary,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(color: p.text, fontSize: 14),
                      ),
                    ),
                    Icon(Icons.expand_more, size: 18, color: p.muted),
                  ],
                ),
              ),
            ),
          );
        },
      ),
    ],
  );

  Future<void> _openKeyMenu(BuildContext anchor, bool sheet) async {
    logTap(anchor, 'Key', 'menu');
    final password = _authMethod == SshAuthMethod.password;
    final choices = <(_KeyChoice, String)>[
      (_KeyChoice.other, "Use another host's key…"),
      (_KeyChoice.file, 'Choose file…'),
      (_KeyChoice.generate, 'Generate key…'),
      (_KeyChoice.paste, 'Paste a key…'),
      if (!password) (_KeyChoice.password, 'Password instead'),
    ];
    final current = _keySummary;
    final picked = sheet
        ? await showTuiSheet<_KeyChoice>(
            context,
            builder: (context) => Flexible(
              child: SingleChildScrollView(
                child: TuiSheet(
                  title: 'Key',
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      TuiSheetOption(
                        label: current,
                        selected: true,
                        mark: '✓',
                        onTap: () => Navigator.of(context).pop(),
                      ),
                      for (final (choice, label) in choices)
                        TuiSheetOption(
                          label: label,
                          minHeight: 48,
                          onTap: () => Navigator.of(context).pop(choice),
                        ),
                    ],
                  ),
                ),
              ),
            ),
          )
        : await showTuiMenu<_KeyChoice>(
            context,
            anchor: anchor,
            minWidth: 280,
            maxWidth: 420,
            entries: [
              TuiMenuHeader(current),
              for (final (choice, label) in choices)
                TuiMenuItem(value: choice, label: label, logName: choice.name),
            ],
          );
    if (picked == null || !mounted) return;
    switch (picked) {
      case _KeyChoice.other:
        await _useOtherKey();
      case _KeyChoice.file:
        await _chooseKeyFile();
      case _KeyChoice.generate:
        await _generateKey();
      case _KeyChoice.paste:
        setState(() {
          _authMethod = SshAuthMethod.privateKey;
          _panel = HostPanel.signIn;
        });
        await WidgetsBinding.instance.endOfFrame;
        if (mounted) _keyFocus.requestFocus();
      case _KeyChoice.password:
        setState(() => _authMethod = SshAuthMethod.password);
    }
  }

  List<Widget> _signIn(BuildContext context, bool sheet) {
    Widget button(String label, VoidCallback? onPressed, {String? log}) =>
        TuiButton(
          label: label,
          logName: log ?? label,
          variant: TuiButtonVariant.secondary,
          onPressed: onPressed,
        );
    final generate = button(
      _authMethod == SshAuthMethod.password
          ? 'Set up a key instead'
          : 'Generate key',
      () => unawaited(_generateKey()),
    );
    if (_authMethod == SshAuthMethod.tailscale) {
      return const [_TailscaleNotice()];
    }
    final method = [
      if (sheet) ...[
        _fieldLabel('Method'),
        TuiSelect<SshAuthMethod>(
          options: const [
            (SshAuthMethod.privateKey, 'Key'),
            (SshAuthMethod.password, 'Password'),
          ],
          value: _authMethod,
          onChanged: (method) => setState(() => _authMethod = method),
        ),
        _gap,
      ],
    ];
    if (_authMethod == SshAuthMethod.password) {
      return [
        ...method,
        if (!sheet) ...[_keyField(sheet), _gap],
        SecretField(
          controller: _password,
          label: 'Password',
          what: 'password',
          hint: '••••••••',
          helper: _isEditing
              ? 'Leave blank to keep the stored password'
              : 'Saved encrypted in the device keystore.',
        ),
        // From a connected tab: make a key, put it on this host with the
        // password's own connection, then sign in with it.
        if (widget.installKey != null) ...[
          const SizedBox(height: 12),
          Align(alignment: Alignment.centerLeft, child: generate),
        ],
      ];
    }
    return [
      ...method,
      _keyField(sheet),
      _gap,
      TuiField(
        label: 'Private key (OpenSSH or PEM)',
        controller: _privateKey,
        focusNode: _keyFocus,
        maxLines: 6,
        minLines: 3,
        // Not obscured, so nothing else tells the keyboard to keep a private
        // key out of its suggestions and what it learns.
        autocorrect: false,
        enableSuggestions: false,
        enableIMEPersonalizedLearning: false,
        helper: _isEditing
            ? 'Leave blank to keep the stored key'
            : 'Paste the whole key, BEGIN and END lines included, or choose '
                  'the file below.',
      ),
      _gap,
      SecretField(
        controller: _passphrase,
        label: 'Key passphrase',
        what: 'passphrase',
        helper:
            'Only asked when the key is encrypted. Kept in the system '
            'keychain.',
      ),
      if (_publicInfo case final info?) ...[
        _gap,
        PublicKeyPanel(
          info: info,
          fileName: _publicFileName,
          busy: _keyBusy,
          onInstall: widget.installKey == null
              ? null
              : () => unawaited(_installKey()),
        ),
      ],
      _gap,
      Wrap(
        spacing: 8,
        runSpacing: 8,
        children: [
          if (widget.testKey != null && _isEditing)
            button(
              'Test the key',
              _keyBusy ? null : () => unawaited(_testKey()),
            ),
          button('Choose file', _chooseKeyFile),
          generate,
          button(
            "Use another host's key",
            () => unawaited(_useOtherKey()),
            log: 'Use another host key',
          ),
        ],
      ),
    ];
  }

  List<Widget> _connection(BuildContext context, bool sheet) {
    final username = TuiField(
      label: 'Username',
      controller: _username,
      hint: 'ubuntu',
      autocorrect: false,
      textInputAction: TextInputAction.next,
      validator: (value) => (value == null || value.trim().isEmpty)
          ? 'A username is required'
          : null,
    );
    final port = TuiField(
      label: 'Port',
      controller: _port,
      hint: '22',
      keyboardType: TextInputType.number,
      textInputAction: TextInputAction.next,
      validator: (value) {
        final port = int.tryParse(value?.trim() ?? '');
        if (port == null || port < 1 || port > 65535) {
          return 'Port must be between 1 and 65535';
        }
        return null;
      },
    );
    return [
      if (sheet) ...[
        username,
        _gap,
        port,
      ] else
        Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Expanded(flex: 3, child: username),
            const SizedBox(width: 16),
            Expanded(child: port),
          ],
        ),
      if (_jumpHosts case final jumpHosts?) ...[
        _gap,
        DropdownField<String>(
          label: 'Jump host',
          initialValue: _jumpHostId.isEmpty ? null : _jumpHostId,
          allowClear: true,
          emptyLabel: 'None, connect directly',
          hint: 'None, connect directly',
          helper: jumpHosts.isEmpty
              ? 'To go through another host, like ssh -J, save that one first.'
              : 'Optional. Connect through another saved host first, like '
                    'ssh -J, using its own login. The Host field is then the '
                    'address as that host sees it.',
          options: [
            for (final host in jumpHosts)
              TuiDropdownOption(
                value: host.id,
                label: host.displayName,
                subtitle: host.host,
              ),
          ],
          onChanged: (id) => setState(() => _jumpHostId = id ?? ''),
        ),
      ],
      _gap,
      TuiField(
        label: 'Alternative address',
        controller: _altHost,
        hint: '192.168.1.20',
        helper:
            'Optional. Another address for the same machine, such as its LAN '
            'IP when you usually reach it over Tailscale. $appName tries both '
            'and uses whichever answers first, with the same port, user and '
            'sign-in.',
        autocorrect: false,
        keyboardType: TextInputType.url,
        textInputAction: TextInputAction.next,
      ),
      _gap,
      TuiSwitch(
        label: 'Tailscale SSH',
        logName: 'Tailscale SSH',
        hint:
            'Authenticate with your tailnet identity instead of a key. Turn '
            'it on there with tailscale up --ssh.',
        value: _authMethod == SshAuthMethod.tailscale,
        onChanged: (on) => setState(() {
          if (on) {
            _beforeTailscale = _authMethod;
            _authMethod = SshAuthMethod.tailscale;
          } else {
            _authMethod = _beforeTailscale;
          }
        }),
      ),
      _gap,
      TuiSwitch(
        label: 'Forward ports to the tailnet',
        logName: 'Forward ports to the tailnet',
        hint:
            'A server you start in a session goes on the tailnet by itself: '
            'vite on port 3000 shows up at this host\'s MagicDNS name on 3001. '
            'Needs Tailscale on a Linux host, and leave to serve without root '
            'there (sudo tailscale set --operator=\$USER, once).',
        value: _forwardPorts,
        onChanged: (value) => setState(() => _forwardPorts = value),
      ),
    ];
  }

  List<Widget> _session(BuildContext context) => [
    TuiSwitch(
      label: 'Use tmux',
      logName: 'Use tmux',
      hint:
          'Each tab runs in its own tmux session. Split it into panes from '
          'the tab\'s ${isDesktop ? 'right-click' : 'long-press'} menu. If the '
          'connection drops, you come back to the same panes with their '
          'programs still running. Closing the tab ends the session. Needs '
          'tmux on the host.',
      value: _useTmux,
      onChanged: (value) => setState(() => _useTmux = value),
    ),
    if (_useTmux) ...[
      _gap,
      Padding(
        padding: const EdgeInsets.only(left: 16),
        child: TuiSwitch(
          label: 'Keep a record of each pane',
          logName: 'Keep a record of each pane',
          hint:
              'Records everything the pane shows, passwords typed at a prompt '
              'echoed back included, on the host, for up to 7 days. It is '
              'written to a file under ~/.local/state/jeansh, even with the '
              'app closed, so what clear or a full screen wiped can be read '
              'from the tab\'s ${isDesktop ? 'right-click' : 'long-press'} '
              'menu. Up to 16 MB a pane, the newest kept.',
          value: _recordPanes,
          onChanged: (value) => setState(() => _recordPanes = value),
        ),
      ),
    ],
    _gap,
    TuiSwitch(
      label: 'Agent mode',
      logName: 'Agent mode',
      hint:
          'Opens this host in its own window for Claude Code agents. Agents '
          'and workspaces live on the server, keep working when you close the '
          'app, and show up on every device. Installs a small helper, '
          'jeansh-agent, in your home folder, after asking.',
      value: _agentMode,
      onChanged: (value) => setState(() => _agentMode = value),
    ),
    // Only once jeansh-agent is known to be on this host.
    if (_isEditing)
      AgentHostRow(hostId: widget.existing!.id, session: widget.agentSession),
    _gap,
    TuiSwitch(
      label: 'Add the jeansh command to this host',
      logName: 'Add the jeansh command to this host',
      hint:
          'Writes ~/.local/bin/jeansh when the app connects, so "jeansh <file>" '
          'in a terminal opens that file in a tab here. It needs ~/.local/bin '
          'on PATH, which a new login shell has once the folder exists. A file '
          'already there that is not the app\'s own is left alone.',
      value: _installOpenCommand,
      onChanged: (value) => setState(() => _installOpenCommand = value),
    ),
    _gap,
    TuiField(
      label: 'File tree root',
      controller: _fileRoot,
      hint: '~/projects or /var/www',
      helper:
          'Optional. The folder the Files panel starts in. Blank means your '
          'home folder.',
      autocorrect: false,
      keyboardType: TextInputType.url,
      textInputAction: TextInputAction.next,
    ),
    if (_isEditing && widget.notifyKeys != null) ...[
      _gap,
      _fieldLabel('Notification key'),
      Align(
        alignment: Alignment.centerLeft,
        child: TuiButton(
          label: 'Copy notification key',
          logName: 'Copy notification key',
          prefix: '⧉',
          variant: TuiButtonVariant.secondary,
          onPressed: _copyNotifyKey,
        ),
      ),
      const SizedBox(height: 8),
      const TuiText(
        'Written to this host by itself, in ~/.config/jeansh/notify-key. Copy '
        'it only to use it somewhere else.',
        tone: TuiTextTone.dim,
        size: 11,
      ),
    ],
  ];

  Future<void> _sendWake(String mac) async {
    final result = await wakeNow(
      _label.text.trim().isEmpty ? _host.text.trim() : _label.text.trim(),
      mac,
      hooks: widget.wake,
    );
    if (!mounted) return;
    showToast(
      context,
      result.message,
      type: result.sent ? TuiToastType.success : TuiToastType.warning,
    );
  }

  List<Widget> _wolPanel(BuildContext context) {
    final existing = widget.existing;
    final known = _knownMac;
    return [
      TuiSelect<bool>(
        options: const [(true, 'Auto discovery'), (false, 'Manual')],
        value: _wolAuto,
        onChanged: (auto) => setState(() => _wolAuto = auto),
      ),
      _gap,
      if (_wolAuto)
        Padding(
          key: const ValueKey('wol-found'),
          padding: const EdgeInsets.only(bottom: 4),
          child: TuiText(
            known == null
                ? 'No MAC address yet. Connect once, and $appName finds it.'
                : '$known${existing != null && existing.wolFound.isNotEmpty ? ' · found ${existing.wolFound}' : ''}',
            tone: known == null ? TuiTextTone.muted : TuiTextTone.normal,
            size: 13,
          ),
        )
      else
        TuiField(
          key: const ValueKey('wol-mac'),
          label: 'MAC address',
          controller: _wolMac,
          hint: 'aa:bb:cc:dd:ee:ff',
          helper: 'Any separator is fine; it is saved as aa:bb:cc:dd:ee:ff.',
          autocorrect: false,
          validator: (v) => (v ?? '').trim().isEmpty || normaliseMac(v!) != null
              ? null
              : 'That is not a MAC address.',
          onChanged: (_) => setState(() {}),
        ),
      _gap,
      TuiSwitch(
        key: const ValueKey('wol-switch'),
        label: 'Wake-on-LAN',
        logName: 'Wake-on-LAN',
        hint: known == null
            ? 'No MAC address yet. Connect once, or enter it.'
            : 'Offers "Wake and retry" when a connect to this host fails, and '
                  '"Wake" in its menu, on the same network only. Nothing is '
                  'sent until you press it.',
        value: _wol && known != null,
        onChanged: known == null ? null : (v) => setState(() => _wol = v),
      ),
      _gap,
      Align(
        alignment: Alignment.centerLeft,
        child: TuiButton(
          label: 'Send magic packet',
          logName: 'Send magic packet',
          variant: TuiButtonVariant.secondary,
          onPressed: known == null ? null : () => unawaited(_sendWake(known)),
        ),
      ),
    ];
  }
}

enum _KeyChoice { other, file, generate, paste, password }

/// One panel of the form: laid out only while it shows, built all along.
class _PanelScope extends StatelessWidget {
  const _PanelScope({
    required this.panel,
    required this.shown,
    required this.children,
  });

  final HostPanel panel;
  final bool shown;
  final List<Widget> children;

  @override
  Widget build(BuildContext context) => Offstage(
    offstage: !shown,
    child: TickerMode(
      enabled: shown,
      child: ExcludeFocus(
        excluding: !shown,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: children,
        ),
      ),
    ),
  );
}

/// The dialog's underlined tabs.
class _Tabs extends StatelessWidget {
  const _Tabs({required this.selected, required this.onSelected});

  final HostPanel selected;
  final ValueChanged<HostPanel> onSelected;

  @override
  Widget build(BuildContext context) {
    final p = TermulThemeData.of(context).palette;
    return Container(
      decoration: BoxDecoration(
        border: Border(bottom: BorderSide(color: p.border)),
      ),
      child: SingleChildScrollView(
        scrollDirection: Axis.horizontal,
        child: Row(
          children: [
            for (final panel in HostPanel.values)
              if (panel != HostPanel.options)
                Semantics(
                  container: true,
                  button: true,
                  selected: panel == selected,
                  label: '${panel.title} tab',
                  excludeSemantics: true,
                  onTap: () => onSelected(panel),
                  child: InkWell(
                    onTap: () {
                      logTap(context, panel.title, 'tab');
                      onSelected(panel);
                    },
                    child: Container(
                      padding: const EdgeInsets.fromLTRB(2, 8, 2, 8),
                      margin: const EdgeInsets.only(right: 20),
                      decoration: BoxDecoration(
                        border: Border(
                          bottom: BorderSide(
                            width: 2,
                            color: panel == selected
                                ? p.accent
                                : Colors.transparent,
                          ),
                        ),
                      ),
                      child: TuiText(
                        panel.title,
                        size: 13,
                        bold: panel == selected,
                        tone: panel == selected
                            ? TuiTextTone.normal
                            : TuiTextTone.muted,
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
