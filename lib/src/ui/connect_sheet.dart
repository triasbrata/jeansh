import 'dart:async';

import 'package:flutter/material.dart';

import '../agent/agent_terminals.dart' show TerminalTypeGuard;
import '../app_name.dart';
import '../data/known_host_store.dart';
import '../data/secret_store.dart';
import '../models/host_profile.dart';
import '../net/wol.dart';
import '../session/auth_prompt.dart';
import '../session/local_transport.dart';
import '../session/secret_ask.dart';
import '../session/session_manager.dart';
import '../session/tmux.dart';
import '../platform.dart';
import 'secret_prompt.dart';
import 'terminal_page.dart' show ConnectionError, openUrl;
import 'toast.dart';
import 'tui.dart';
import 'v2/shell.dart' show V2Shell;

/// Another terminal on [host], connected in a sheet and given its tab by
/// [sessions] once it is up, or once its sign-in has gone to a web tab beside
/// it: what a tap on a host's card does, and a notification tap for a host
/// with nothing open. Null when the sheet was closed first: the session is
/// let go, and never had a tab. [transport] is a test's, as
/// [SessionManager.create] takes one.
///
/// [pickTmux] is Attach: once connected, the sheet lists the tmux sessions
/// running on the host, and the tab joins the one picked instead of starting
/// one of its own. What a tab's long press offers, and a host's card, the
/// way back to a session left running with Detach. Its "Open all" joins the
/// first one listed here, and gives each of the others a tab after it that
/// attaches the first time it shows, each over a connection of its own.
Future<LiveSession?> openInSheet(
  BuildContext context,
  SessionManager sessions,
  HostProfile host, {
  required SecretStore secrets,
  TransportMaker? transport,
  bool pickTmux = false,
  bool filesOnly = false,
  String? tmuxName,
  TerminalTypeGuard? typeGuard,
}) async {
  // Resume lists the host's own tmux sessions whatever the host's setting
  // says: its sessions exist either way. The tab gets tmux for itself alone —
  // the saved host is untouched, and a new tab on it is still a plain shell.
  final forced = (pickTmux || tmuxName != null) && !host.useTmux;
  final session = sessions.create(
    forced ? host.copyWith(useTmux: true) : host,
    transport: transport,
    pickTmux: pickTmux,
    filesOnly: filesOnly,
    tmuxName: tmuxName,
    typeGuard: typeGuard,
  )..tmuxForced = forced;
  var others = const <TmuxSessionInfo>[];
  final kept = await connectInSheet(
    context,
    session,
    secrets: secrets,
    // Every tmux session this host already has a tab for, shown and not
    // offered: two tabs on one session would fight over its size, tmux
    // giving the window to whichever client attached last.
    taken: {for (final open in sessions.sessionsFor(host.id)) open.tmuxName},
    onOpenAll: (rest) => others = rest,
    // A tab of its own first, for its sign-in's to open beside. On a desktop
    // there are no web tabs at all, so the sign-in goes to the machine's own
    // browser — where the user is likely signed in to the identity provider
    // already — and the session waits for it exactly as before.
    inTab: (url) {
      if (isDesktop) {
        sessions.add(session);
        unawaited(openUrl(context, url));
        return;
      }
      sessions
        ..add(session)
        ..openWeb(session.id, url);
    },
  );
  if (!kept) {
    session.dispose();
    return null;
  }
  // Up in the sheet. One sent to sign in has its tab already.
  if (!sessions.sessions.contains(session)) sessions.add(session);
  for (final other in others) {
    sessions.add(
      sessions.create(
        session.host,
        transport: transport,
        tmuxName: other.name,
        waitingAs: other.running ?? other.name,
      )..tmuxForced = session.tmuxForced,
      show: false,
    );
  }
  return session;
}

/// Whether the connect and its questions are sheets, on a narrow window,
/// rather than dialogs.
bool _narrow(BuildContext context) =>
    MediaQuery.sizeOf(context).width < V2Shell.narrowBelow;

/// Shows [child] as this window draws a question: a bottom sheet on a narrow
/// one, a dialog on a wide one. With [dismissible] off a tap or a drag
/// beside it does nothing; the system's back still closes it, answered null.
Future<T?> _present<T>(
  BuildContext context,
  Widget child, {
  bool dismissible = true,
}) {
  if (_narrow(context)) {
    return showTuiSheet<T>(
      context,
      isDismissible: dismissible,
      enableDrag: dismissible,
      builder: (_) => Flexible(child: child),
    );
  }
  return showDialog<T>(
    context: context,
    barrierDismissible: dismissible,
    builder: (_) => TuiDialogFrame(
      maxWidth: 480,
      // The question and the steps pad themselves, as in the sheet.
      padding: const EdgeInsets.only(top: 12),
      child: child,
    ),
  );
}

/// How the connect of a host just added ended: it came up, or is carrying on
/// at a sign-in; the user keeps it unconnected; goes back to the editor; or
/// gives it up.
enum NewHostEnd { up, save, edit, drop }

/// [connectInSheet] for a host just added and not saved yet. [keep] saves it,
/// and is called the moment the user trusts its key, so the host is there
/// while the connect goes on; refusing the key leaves it unsaved. A connect
/// that fails before that offers Retry, Edit host, "Save without connecting"
/// and Cancel.
Future<NewHostEnd> connectNewHost(
  BuildContext context,
  LiveSession session, {
  required SecretStore secrets,
  required Future<void> Function() keep,
  required void Function(Uri url) inTab,
}) async {
  final result = await _present<Object>(
    context,
    _ConnectSheet(
      session: session,
      secrets: secrets,
      taken: const {},
      wake: const WakeHooks(),
      keep: keep,
    ),
    // A stray tap must not throw away a host just typed in.
    dismissible: false,
  );
  if (result != true) {
    session.abandon();
    return result is NewHostEnd ? result : NewHostEnd.drop;
  }
  final url = session.authUrl;
  if (session.connecting && url != null) inTab(url);
  return NewHostEnd.up;
}

/// Opens the saved [host] in its editor: what "Edit host" does on a phone's
/// failed connect. The app's, since the lists listen to its repository and the
/// open sessions follow an edit. Null offers no button.
Future<void> Function(BuildContext context, HostProfile host)? editSavedHost;

/// Connects [session] in a bottom sheet over [context]: a new one, or one
/// whose tab has ended. The sheet names the host and shows how the connect
/// is going — a host key to rule on, a sign-in to finish, or why it failed,
/// with Try again — and closes by itself once the shell is up.
///
/// A sign-in's Open link closes it too, and the connect carries on without
/// it: [inTab] opens the link in a web tab beside the session's shell, which
/// closes itself once the session is through — see [LiveSession.openWeb].
///
/// True once connected, or carrying on at a sign-in. Closed before that —
/// swiped away, Close, Cancel on a host key, or Edit host, which opens the
/// editor ([editSavedHost]) — the connect is given up: see
/// [LiveSession.abandon].
///
/// [taken] are the tmux sessions not to offer, when the session asks which
/// to join: see [openInSheet].
///
/// With [ask] off, for a connect nobody opened, a password or a key that is
/// not saved is not asked for: the sheet closes, and the tab says which one
/// it needs.
Future<bool> connectInSheet(
  BuildContext context,
  LiveSession session, {
  required SecretStore secrets,
  required void Function(Uri url) inTab,
  Set<String> taken = const {},
  WakeHooks wake = const WakeHooks(),
  bool ask = true,
  void Function(List<TmuxSessionInfo> rest)? onOpenAll,
}) async {
  // Outlives [context], which a page that closes on a failed connect takes
  // with it: what the editor is opened over.
  final navigator = Navigator.of(context);
  final kept = await _present<Object>(
    context,
    _ConnectSheet(
      session: session,
      secrets: secrets,
      taken: taken,
      wake: wake,
      ask: ask,
      onOpenAll: onOpenAll,
    ),
  );
  if (kept != true) {
    session.abandon();
    if (kept == NewHostEnd.edit && navigator.mounted) {
      unawaited(editSavedHost?.call(navigator.context, session.host));
    }
    return false;
  }
  // Closed by Open link, with the connect still going: its sign-in.
  final url = session.authUrl;
  if (session.connecting && url != null) inTab(url);
  return true;
}

/// Asks in a sheet of its own whether to trust a host key that is not the
/// one pinned for its host: what a port forward asks through, with no
/// connect sheet on screen. Anything but Trust or Replace key refuses it.
Future<bool> confirmHostKey(BuildContext context, HostKeyCheck check) async {
  if (!context.mounted) return false;
  final trusted = await _present<bool>(
    context,
    Builder(
      builder: (context) => Padding(
        padding: const EdgeInsets.fromLTRB(20, 8, 20, 20),
        child: _HostKeyPrompt(
          check: check,
          onAnswer: (trusted) => Navigator.of(context).pop(trusted),
        ),
      ),
    ),
  );
  return trusted ?? false;
}

/// A question for a secret that is up, or about to be.
class _Asked {
  _Asked(this.onTop);

  /// Whether nothing has opened over it, so it can be answered.
  final bool Function() onTop;
  final done = Completer<void>();
}

/// Each window's questions for a secret, the latest one last.
final _asked = Expando<List<_Asked>>();

/// Waits while another question for a secret is up in [context]'s window, and
/// takes the turn: what ends it, or null where [gone] came first. One under
/// something else, as a connect sheet opened over it, is not waited for: it
/// cannot be reached, so the wait would never end.
Future<VoidCallback?> _turn(
  BuildContext context,
  Future<void>? gone,
  bool Function() onTop,
) async {
  final window = Navigator.of(context, rootNavigator: true);
  final asked = _asked[window] ??= [];
  var dropped = false;
  final left = gone?.then((_) => dropped = true);
  while (!dropped && asked.isNotEmpty && asked.last.onTop()) {
    await Future.any([asked.last.done.future, ?left]);
  }
  if (dropped) return null;
  final mine = _Asked(onTop);
  asked.add(mine);
  return () {
    asked.remove(mine);
    mine.done.complete();
  };
}

/// Asks for a password or a key that is not saved in a sheet of its own: what
/// a database's tab asks through. Null on Cancel, and when [gone] takes the
/// question away, as a database disconnected or closed does.
Future<SecretAnswer?> promptSecret(
  BuildContext context,
  SecretAsk ask, {
  Future<void>? gone,
}) async {
  if (!context.mounted) return null;
  ModalRoute<Object?>? route;
  // Before its route is there it counts as on top: it is about to be.
  final done = await _turn(context, gone, () => route?.isCurrent ?? true);
  if (done == null) return null;
  try {
    if (!context.mounted) return null;
    return await _present<SecretAnswer>(
      context,
      _SecretSheet(ask: ask, gone: gone, onRoute: (r) => route = r),
    );
  } finally {
    done();
  }
}

/// [promptSecret]'s question, which leaves the screen by itself.
class _SecretSheet extends StatefulWidget {
  const _SecretSheet({required this.ask, required this.onRoute, this.gone});

  final SecretAsk ask;
  final Future<void>? gone;
  final void Function(ModalRoute<Object?>? route) onRoute;

  @override
  State<_SecretSheet> createState() => _SecretSheetState();
}

class _SecretSheetState extends State<_SecretSheet> {
  @override
  void initState() {
    super.initState();
    unawaited(widget.gone?.then((_) => _leave()));
  }

  void _leave() {
    if (!mounted) return;
    final route = ModalRoute.of(context);
    if (route == null || !route.isActive) return;
    Navigator.of(context).removeRoute(route);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    widget.onRoute(ModalRoute.of(context));
  }

  @override
  Widget build(BuildContext context) => SecretPrompt(
    ask: widget.ask,
    onAnswer: (answer) => _leaveRoute(context, answer),
  );
}

/// Takes [context]'s own route away, answered [result]: never whatever has
/// opened over it since, and nothing where it is on its way out already.
void _leaveRoute(BuildContext context, Object? result) {
  final route = ModalRoute.of(context);
  if (route == null || !route.isActive) return;
  final navigator = Navigator.of(context);
  route.isCurrent
      ? navigator.pop(result)
      : navigator.removeRoute(route, result);
}

/// Asks the questions of one keyboard-interactive round in a sheet of its
/// own — over the connect sheet, which is still waiting behind it. The
/// answers go back to the server and nowhere else: not stored, not logged.
/// Closing the sheet, or Cancel, gives up the sign-in.
Future<List<String>?> answerAuthPrompt(
  BuildContext context,
  AuthPromptRequest request,
) async {
  if (!context.mounted) return null;
  return showTuiSheet<List<String>>(
    context,
    builder: (context) => Flexible(
      child: SingleChildScrollView(
        child: TuiSheet(
          title: 'Sign in',
          child: AuthPromptForm(
            request: request,
            onAnswer: (answers) => Navigator.of(context).pop(answers),
          ),
        ),
      ),
    ),
  );
}

/// The form of [answerAuthPrompt]: the server's name and instructions, a
/// field for each question — hidden as typed unless the server said it may be
/// shown — and Cancel and Continue. [onAnswer] gets null on Cancel.
@visibleForTesting
class AuthPromptForm extends StatefulWidget {
  const AuthPromptForm({
    super.key,
    required this.request,
    required this.onAnswer,
  });

  final AuthPromptRequest request;
  final void Function(List<String>? answers) onAnswer;

  @override
  State<AuthPromptForm> createState() => _AuthPromptFormState();
}

class _AuthPromptFormState extends State<AuthPromptForm> {
  late final _controllers = [
    for (final _ in widget.request.prompts) TextEditingController(),
  ];

  @override
  void dispose() {
    for (final c in _controllers) {
      c.dispose();
    }
    super.dispose();
  }

  void _submit() => widget.onAnswer([for (final c in _controllers) c.text]);

  @override
  Widget build(BuildContext context) {
    final request = widget.request;
    final last = request.prompts.length - 1;
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (request.name.trim().isNotEmpty)
          Text(
            request.name.trim(),
            style: Theme.of(context).textTheme.titleMedium,
          ),
        if (request.instruction.trim().isNotEmpty) ...[
          const SizedBox(height: 8),
          Text(request.instruction.trim()),
        ],
        for (var i = 0; i <= last; i++) ...[
          const SizedBox(height: 12),
          TuiField(
            label: request.prompts[i].text.trim().replaceAll(RegExp(r':$'), ''),
            controller: _controllers[i],
            obscure: !request.prompts[i].echo,
            autofocus: i == 0,
            autocorrect: false,
            enableSuggestions: false,
            enableIMEPersonalizedLearning: false,
            textInputAction: i == last
                ? TextInputAction.done
                : TextInputAction.next,
            onSubmitted: i == last ? (_) => _submit() : null,
          ),
        ],
        const SizedBox(height: 16),
        Row(
          mainAxisAlignment: MainAxisAlignment.end,
          children: [
            TuiButton(
              label: 'Cancel',
              logName: 'Cancel',
              variant: TuiButtonVariant.secondary,
              onPressed: () => widget.onAnswer(null),
            ),
            const SizedBox(width: 8),
            TuiButton(
              label: 'Continue',
              variant: TuiButtonVariant.primary,
              onPressed: _submit,
            ),
          ],
        ),
      ],
    );
  }
}

class _ConnectSheet extends StatefulWidget {
  const _ConnectSheet({
    required this.session,
    required this.secrets,
    required this.taken,
    required this.wake,
    this.keep,
    this.ask = true,
    this.onOpenAll,
  });

  /// Told, by "Open all", the sessions to give tabs beside the one this sheet
  /// joins; null offers no such button.
  final void Function(List<TmuxSessionInfo> rest)? onOpenAll;

  /// Whether to ask for a secret that is not saved.
  final bool ask;

  final LiveSession session;
  final SecretStore secrets;
  final Set<String> taken;
  final WakeHooks wake;

  /// Saves the host just added: see [connectNewHost]. Null for a saved one.
  final Future<void> Function()? keep;

  @override
  State<_ConnectSheet> createState() => _ConnectSheetState();
}

class _ConnectSheetState extends State<_ConnectSheet> {
  /// The host key being asked about, and where the answer goes. One at a
  /// time: the transport asks for each hop in turn.
  HostKeyCheck? _check;
  Completer<bool>? _answer;

  /// The tmux sessions being offered, and where the one picked goes: asked
  /// the way a host key is, in this sheet, part way through the connect.
  List<TmuxSessionInfo>? _found;
  Completer<String?>? _picked;

  /// The password or key being asked for, the same way.
  SecretAsk? _secret;
  Completer<SecretAnswer?>? _typed;

  /// This sheet's own route: whether its question can be reached.
  ModalRoute<Object?>? _route;

  /// What has been typed, kept from one try to the next while this sheet is
  /// up: Try again and a wake ask nothing twice.
  late final _secrets = TypedSecrets(widget.secrets);

  /// Done when this sheet is gone, and with it a question waiting its turn.
  final _closed = Completer<void>();

  /// Wake-on-LAN: whether this device is on a local network (asked once, for
  /// a host that can be woken), whether a wake is under way and how many
  /// connects it has tried, and a Cancel pressed.
  bool _onLan = false;
  bool _waking = false;
  bool _wakeCancelled = false;
  int _wakeAttempt = 0;

  LiveSession get _session => widget.session;

  /// A host just added that is saved by now.
  bool _kept = false;

  /// Cancel was pressed on this try's question for a secret.
  bool _left = false;

  Future<void> _keep() async {
    if (_kept) return;
    await widget.keep!();
    if (mounted) setState(() => _kept = true);
  }

  /// Handed a session already disposed — its tab closed while this sheet was
  /// on its way: nothing is attached, and the sheet closes itself.
  late final bool _gone = _session.isDisposed;

  @override
  void initState() {
    super.initState();
    if (_gone) {
      WidgetsBinding.instance.addPostFrameCallback((_) => _close());
      return;
    }
    _session.addListener(_onSessionChanged);
    if (_session.host.canWake) {
      unawaited(
        widget.wake.isOnLan().then((on) {
          if (mounted) setState(() => _onLan = on);
        }),
      );
    }
    // Its tab closing under the sheet leaves nothing to connect.
    unawaited(
      _session.whenDisposed.then((_) {
        if (mounted) _close();
      }),
    );
    // After the frame: connecting tells whatever shows the session — the
    // tabs, and a reconnecting tab's page — which must not hear of it while
    // this sheet is being built.
    WidgetsBinding.instance.addPostFrameCallback((_) => _connect());
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _route = ModalRoute.of(context);
  }

  void _onSessionChanged() {
    if (!mounted) return;
    setState(() {});
  }

  /// Closes this sheet, whatever else has opened over it since, answered no.
  void _close() {
    if (!mounted) return;
    final route = ModalRoute.of(context);
    if (route == null || !route.isActive) return;
    Navigator.of(context).removeRoute(route, false);
  }

  @override
  void dispose() {
    if (!_gone && !_session.isDisposed) {
      _session.removeListener(_onSessionChanged);
    }
    // Closed with a question open: that is a no.
    _answer?.complete(false);
    _picked?.complete(null);
    _typed?.complete(null);
    _closed.complete();
    super.dispose();
  }

  /// From scratch, whatever the session had: a new one has nothing to let
  /// go of, and Try again starts over.
  Future<void> _connect() async {
    if (!mounted) return;
    _left = false;
    await _session.reconnect(
      secrets: widget.secrets,
      askSecret: widget.ask ? _askSecret : null,
      typed: _secrets,
      confirmHostKey: _ask,
      pickTmux: _pick,
    );
    if (!mounted) return;
    if (_session.isDisposed) return _close();
    // Nobody opened this connect: the tab says what it needs, not this sheet.
    if (!widget.ask && _session.needsSecret != null) return _close();
    // A host whose key was trusted before this connect asked nothing: it
    // counts as trusted, and a failure does not unsave it. A question left
    // unanswered is not such a failure: the person says what is kept.
    if (widget.keep != null && !_kept && !_left && !_session.isConnected) {
      final host = _session.host;
      final pins = KnownHostStore(host.profile);
      for (final address in host.addresses) {
        if (await pins.pinnedFor(host, address) != null) {
          await _keep();
          break;
        }
      }
    }
    if (!mounted) return;
    final route = ModalRoute.of(context);
    if (route == null || !route.isActive || !_session.isConnected) return;
    // By route rather than a plain pop when another sheet has opened over
    // this one since — a port forward's host key — which must not be the
    // one closed, and so answered yes.
    final navigator = Navigator.of(context);
    route.isCurrent ? navigator.pop(true) : navigator.removeRoute(route, true);
  }

  /// Pops the sheet answered yes when the session is up.
  bool _finishIfConnected() {
    final route = ModalRoute.of(context);
    if (route == null || !route.isActive || !_session.isConnected) return false;
    final navigator = Navigator.of(context);
    route.isCurrent ? navigator.pop(true) : navigator.removeRoute(route, true);
    return true;
  }

  /// "Wake and retry" (issue #521), pressed by the user: the packet, then the
  /// connect again for up to the window, until it is up, it fails some other
  /// way (a refusal says the machine is awake), or Cancel.
  Future<void> _wakeAndRetry() async {
    final host = _session.host;
    setState(() {
      _waking = true;
      _wakeCancelled = false;
      _wakeAttempt = 0;
    });
    try {
      await widget.wake.wake(host.wolMac);
    } catch (e) {
      if (!mounted) return;
      setState(() => _waking = false);
      showToast(context, '$e', type: TuiToastType.error);
      return;
    }
    final started = DateTime.now();
    var resent = started;
    while (mounted &&
        !_wakeCancelled &&
        DateTime.now().difference(started) < widget.wake.window) {
      setState(() => _wakeAttempt++);
      await _session.reconnect(
        secrets: widget.secrets,
        askSecret: widget.ask ? _askSecret : null,
        typed: _secrets,
        confirmHostKey: _ask,
        pickTmux: _pick,
      );
      if (!mounted) return;
      if (_session.isDisposed) return _close();
      if (_finishIfConnected()) return;
      if (_wakeCancelled || !isWakeableFailure(_session.error)) break;
      await Future<void>.delayed(widget.wake.pause);
      if (DateTime.now().difference(resent) >= widget.wake.resendAfter) {
        resent = DateTime.now();
        try {
          await widget.wake.wake(host.wolMac);
        } catch (_) {
          // The first went; the connect goes on trying.
        }
      }
    }
    if (mounted) setState(() => _waking = false);
  }

  Future<bool> _ask(HostKeyCheck check) {
    if (!mounted) return Future.value(false);
    final answer = _answer = Completer<bool>();
    setState(() => _check = check);
    return answer.future;
  }

  Future<SecretAnswer?> _askSecret(SecretAsk ask) async {
    if (!mounted) return null;
    final done = await _turn(
      context,
      _closed.future,
      () => _route?.isCurrent ?? true,
    );
    if (done == null) return null;
    try {
      if (!mounted) return null;
      final typed = _typed = Completer<SecretAnswer?>();
      setState(() => _secret = ask);
      return await typed.future;
    } finally {
      done();
    }
  }

  /// Connect carries on with it. Cancel closes the sheet, which gives the
  /// connect up — but over a host just added and not saved yet it stays, the
  /// connect failed, so the host can still be saved without connecting.
  void _type(SecretAnswer? answer) {
    _typed?.complete(answer);
    _typed = null;
    if (answer == null) {
      if (widget.keep == null || _kept) {
        _leaveRoute(context, false);
        return;
      }
      _left = true;
    }
    setState(() => _secret = null);
  }

  Future<String?> _pick(List<TmuxSessionInfo> found) {
    if (!mounted) return Future.value();
    final picked = _picked = Completer<String?>();
    setState(() => _found = found);
    return picked.future;
  }

  /// Ends the session [name] on the host, after asking, and lists what is
  /// left. The last one gone leaves nothing to resume, so the sheet says so.
  Future<void> _end(TmuxSessionInfo asked) async {
    final name = asked.name;
    final running = asked.running;
    final ok = await showTuiConfirmDialog(
      context,
      title: 'End session',
      message: running == null
          ? 'End the tmux session $name?'
          : 'End $running, the tmux session $name?',
      detail:
          'Everything running in it stops.'
          '${asked.inUse ? ' Another device is attached to it.' : ''}',
      confirmLabel: 'End session',
      cancelLabel: 'Keep it',
    );
    if (!ok || !mounted) return;
    final left = await _session.endTmuxSession(name);
    if (!mounted) return;
    if (left == null) {
      showToast(
        context,
        'Could not end $name on ${_session.host.displayName}.',
        type: TuiToastType.error,
      );
      return;
    }
    if (left.isEmpty) {
      _picked?.complete(null);
      _picked = null;
      Navigator.of(context).pop(false);
      return;
    }
    setState(() => _found = left);
  }

  /// "Open all" was pressed and the list is being read again.
  bool _openingAll = false;

  /// Joins the first of [sessions] and hands the rest on for tabs of their
  /// own. The list is read again first: one that ended since it was drawn is
  /// left out and said, rather than given a tab.
  Future<void> _openAll(List<TmuxSessionInfo> sessions) async {
    setState(() => _openingAll = true);
    final now = await _session.listTmuxSessions();
    // Cancelled, or one picked, while the host was answering.
    if (!mounted || _picked == null) return;
    final names = now?.map((session) => session.name).toSet();
    final there = [
      for (final session in sessions)
        if (names?.contains(session.name) ?? true) session,
    ];
    final gone = [
      for (final session in sessions)
        if (!there.contains(session)) session.name,
    ];
    if (gone.isNotEmpty) {
      showToast(
        context,
        'Not opened, ended meanwhile: ${gone.join(', ')}.',
        type: TuiToastType.warning,
        duration: const Duration(seconds: 8),
      );
    }
    if (there.isEmpty) {
      // Nothing left to resume, as when the last one is ended from here.
      if (now!.isEmpty) {
        _picked?.complete(null);
        _picked = null;
        Navigator.of(context).pop(false);
        return;
      }
      setState(() {
        _openingAll = false;
        _found = now;
      });
      return;
    }
    widget.onOpenAll!(there.sublist(1));
    _choose(there.first.name);
  }

  void _choose(String name) {
    _picked?.complete(name);
    _picked = null;
    setState(() => _found = null);
  }

  /// Trust or Replace key carries on; Cancel closes the sheet, which gives
  /// the connect up.
  Future<void> _rule(bool trusted) async {
    final answer = _answer;
    final check = _check;
    _answer = null;
    if (!trusted) {
      answer?.complete(false);
      Navigator.of(context).pop(false);
      return;
    }
    setState(() => _check = null);
    // The new host's own key, not a jump host's on the way to it.
    if (widget.keep != null && check?.host.id == _session.host.id) {
      await _keep();
    }
    answer?.complete(true);
  }

  @override
  Widget build(BuildContext context) {
    if (_gone) return const SizedBox.shrink();
    final host = _session.host;
    final check = _check;
    final found = _found;
    final error = _session.connecting ? null : _session.error;
    final url = _session.connecting ? _session.authUrl : null;
    final added = widget.keep != null;

    // A phone's failure is drawn as the design draws it (S20p). The two tmux
    // ones are not a failed connect and stay as they were.
    if (error != null &&
        found == null &&
        !_waking &&
        !_session.tmuxGone &&
        !_session.tmuxNone &&
        _narrow(context)) {
      final who = isLocalHostId(host.id)
          ? localShellDetail(host)
          : '${host.username}@${host.host}'
                '${host.port == 22 ? '' : ':${host.port}'}';
      return SingleChildScrollView(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(20, 8, 20, 20),
          child: _ConnectFailure(
            message: '$who · $error',
            onRetry: () => unawaited(_connect()),
            onWake: host.canWake && _onLan && isWakeableFailure(error)
                ? () => unawaited(_wakeAndRetry())
                : null,
            onEdit: added || (editSavedHost != null && !isLocalHostId(host.id))
                ? () => Navigator.of(context).pop(NewHostEnd.edit)
                : null,
            onSave: added && !_kept
                ? () => Navigator.of(context).pop(NewHostEnd.save)
                : null,
            discards: added && !_kept,
            onClose: () => Navigator.of(context).pop(false),
          ),
        ),
      );
    }

    if (_secret case final ask?) {
      return SecretPrompt(key: ObjectKey(ask), ask: ask, onAnswer: _type);
    }

    // The question is the whole of what shows: it has a title of its own.
    if (check != null) {
      return Padding(
        padding: const EdgeInsets.fromLTRB(20, 8, 20, 20),
        child: _HostKeyPrompt(check: check, onAnswer: _rule, added: added),
      );
    }

    final openable = found == null || widget.onOpenAll == null
        ? const <TmuxSessionInfo>[]
        : TmuxSessionList.openable(found, widget.taken);

    Widget sheet(bool scrolls) => TuiSheet(
      flexibleChild: !scrolls,
      title: added && error != null ? "Couldn't connect" : 'Connect',
      message: host.displayName,
      detail: isLocalHostId(host.id)
          ? localShellDetail(host)
          : '${host.username}@${host.host}:${host.port}',
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          // Above the list, so it stays put as a long one scrolls.
          if (found != null)
            Text(
              'Resume a tmux session',
              style: Theme.of(context).textTheme.titleMedium,
            ),
          _listArea(
            scrolls,
            Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                if (found != null)
                  TmuxSessionList(
                    sessions: found,
                    taken: widget.taken,
                    onPick: _choose,
                    onEnd: _end,
                  )
                else if (_waking)
                  Padding(
                    key: const ValueKey('waking'),
                    padding: const EdgeInsets.all(16),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        const TuiSheetLoading(),
                        const SizedBox(height: 12),
                        Text(
                          'Waking ${host.displayName}…'
                          '${_wakeAttempt > 1 ? ' (try $_wakeAttempt)' : ''}',
                          textAlign: TextAlign.center,
                        ),
                        const SizedBox(height: 12),
                        TuiButton(
                          label: 'Cancel',
                          logName: 'Cancel wake',
                          variant: TuiButtonVariant.secondary,
                          onPressed: () {
                            _wakeCancelled = true;
                            setState(() => _waking = false);
                          },
                        ),
                      ],
                    ),
                  )
                else if (error != null)
                  ConnectionError(
                    message: error,
                    onWake: host.canWake && _onLan && isWakeableFailure(error)
                        ? () => unawaited(_wakeAndRetry())
                        : null,
                    // A tab brought back after its tmux session went: trying again
                    // finds the same, so it offers a new one.
                    retryLabel: _session.tmuxGone
                        ? 'Start a new session'
                        : _session.tmuxNone
                        ? 'New session'
                        : null,
                    onRetry: () {
                      if (_session.tmuxGone || _session.tmuxNone) {
                        _session.startNewTmux();
                      }
                      unawaited(_connect());
                    },
                    onClose: () => Navigator.of(context).pop(false),
                    closeLabel: added && !_kept ? 'Cancel' : null,
                    onEdit: added
                        ? () => Navigator.of(context).pop(NewHostEnd.edit)
                        : null,
                    onSave: added && !_kept
                        ? () => Navigator.of(context).pop(NewHostEnd.save)
                        : null,
                    note: added && !_kept ? _discards : null,
                  )
                else if (url != null)
                  // Closed with a yes: the connect carries on, and the link opens
                  // beside the session's tab — see [connectInSheet].
                  AuthCheckPrompt(
                    url: url,
                    onOpen: () => Navigator.of(context).pop(true),
                  )
                else
                  const TuiSheetLoading(),
              ],
            ),
          ),
          if (found != null) ...[
            const SizedBox(height: TermulCards.sheetActionsGap),
            Align(
              alignment: Alignment.centerRight,
              child: Wrap(
                alignment: WrapAlignment.end,
                spacing: TermulCards.buttonGap,
                runSpacing: 8,
                children: [
                  TuiButton(
                    label: 'Cancel',
                    logName: 'Cancel',
                    variant: TuiButtonVariant.secondary,
                    onPressed: () => Navigator.of(context).pop(false),
                  ),
                  if (openable.length > 1)
                    TuiButton(
                      label: 'Open all (${openable.length})',
                      logName: 'Open all tmux sessions',
                      onPressed: _openingAll
                          ? null
                          : () => unawaited(_openAll(openable)),
                    ),
                ],
              ),
            ),
          ],
        ],
      ),
    );
    if (found == null) return sheet(false);
    return LayoutBuilder(
      builder: (context, box) {
        final needed = _resumeRoom * MediaQuery.textScalerOf(context).scale(1);
        return box.maxHeight < needed
            ? TuiDialogScroll(child: sheet(true))
            : sheet(false);
      },
    );
  }

  /// The height the Resume list wants at the usual text size for its titles,
  /// a row and its buttons to stay where they are.
  static const _resumeRoom = 340.0;

  /// The list: scrolling under a title and buttons that stay, or, where the
  /// whole sheet [scrolls], as it is.
  Widget _listArea(bool scrolls, Widget list) =>
      scrolls ? list : Flexible(child: TuiDialogScroll(child: list));
}

const _discards = 'Cancel discards the host. Nothing is saved.';

/// Why a connect failed on a phone: the login and the reason in one box, and
/// the ways on stacked under it, Retry first.
class _ConnectFailure extends StatelessWidget {
  const _ConnectFailure({
    required this.message,
    required this.onRetry,
    required this.onClose,
    required this.discards,
    this.onWake,
    this.onEdit,
    this.onSave,
  });

  final String message;
  final VoidCallback onRetry;
  final VoidCallback onClose;

  /// Closing throws a just added host away: said on the button and under it.
  final bool discards;
  final VoidCallback? onWake;
  final VoidCallback? onEdit;
  final VoidCallback? onSave;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final p = TermulThemeData.of(context).palette;
    final error = theme.colorScheme.error;
    Widget button(
      String label,
      VoidCallback? onPressed, {
      Key? key,
      TuiButtonVariant variant = TuiButtonVariant.secondary,
    }) => Padding(
      padding: const EdgeInsets.only(top: 8),
      child: TuiButton(
        key: key,
        label: label,
        logName: label,
        variant: variant,
        centered: true,
        onPressed: onPressed,
      ),
    );

    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Semantics(
          header: true,
          child: Text(
            "Couldn't connect",
            style: theme.textTheme.headlineMedium!.copyWith(
              color: p.text,
              fontSize: 18,
            ),
          ),
        ),
        const SizedBox(height: 12),
        Container(
          padding: const EdgeInsets.all(12),
          color: error.withValues(alpha: 0.16),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Icon(Icons.warning_amber, size: 18, color: error),
              const SizedBox(width: 10),
              Expanded(child: Text(message)),
            ],
          ),
        ),
        const SizedBox(height: 8),
        button('Retry', onRetry, variant: TuiButtonVariant.primary),
        if (onWake != null)
          button('Wake and retry', onWake, key: const ValueKey('wake-retry')),
        if (onEdit != null) button('Edit host', onEdit),
        if (onSave != null) button('Save without connecting', onSave),
        button(discards ? 'Cancel' : 'Close', onClose),
        if (discards) ...[
          const SizedBox(height: 12),
          Text(
            _discards,
            textAlign: TextAlign.center,
            style: theme.textTheme.bodySmall!.copyWith(color: p.muted),
          ),
        ],
      ],
    );
  }
}

/// A host key that is not the one pinned for its host: the first connect to
/// it, or a key that has changed since, shown beside the old one. Named by
/// the address that answered, never by the address the host is saved with:
/// a key reached over the alternative address belongs to whatever is at that
/// address, and a prompt that named the other one would ask the user to trust
/// a machine that was never reached. The host's own name comes along, because
/// a jump host and the host behind it can ask one after the other.
/// [onAnswer] with true, from Trust or Replace key, is the only yes.
class _HostKeyPrompt extends StatelessWidget {
  const _HostKeyPrompt({
    required this.check,
    required this.onAnswer,
    this.added = false,
  });

  final HostKeyCheck check;
  final void Function(bool trusted) onAnswer;

  /// Asked of a host being added, which Cancel discards.
  final bool added;

  /// `ED25519`, `RSA` or `ECDSA`; blank for a type not known.
  static String _kind(String keyType) => switch (keyType) {
    'ssh-ed25519' => 'ED25519 ',
    'ssh-rsa' => 'RSA ',
    _ when keyType.startsWith('ecdsa') => 'ECDSA ',
    _ => '',
  };

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final p = TermulThemeData.of(context).palette;
    final narrow = _narrow(context);
    final host = check.host;
    final where = host.port == 22
        ? check.address
        : '${check.address}:${host.port}';
    final alternative = check.address != host.host;
    final pinned = check.pinned;
    final other = check.otherAddress;
    final error = theme.colorScheme.error;
    final mono = TextStyle(fontFamily: TermulFonts.mono, fontSize: 13);
    final muted = theme.textTheme.bodySmall!.copyWith(
      color: p.muted,
      height: 1.45,
    );
    Widget boxed(String label, String fingerprint) => Container(
      width: double.infinity,
      margin: const EdgeInsets.only(top: 4),
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
      decoration: BoxDecoration(
        color: theme.colorScheme.surfaceContainerHighest,
        border: Border.all(color: theme.colorScheme.outlineVariant),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(label, style: muted),
          const SizedBox(height: 4),
          SelectableText(fingerprint, style: mono),
        ],
      ),
    );
    final title = pinned != null
        ? 'Host key of $where changed'
        : narrow
        ? 'First connection to ${host.displayName}'
        : 'Trust ${host.displayName}?';
    final at = alternative ? 'its alternative address, $where' : where;
    final cancel = TuiButton(
      label: 'Cancel',
      logName: 'Cancel',
      variant: TuiButtonVariant.secondary,
      centered: narrow,
      onPressed: () => onAnswer(false),
    );
    final trust = TuiButton(
      label: pinned == null ? 'Trust & connect' : 'Replace key',
      logName: pinned == null ? 'Trust & connect' : 'Replace key',
      variant: pinned == null
          ? TuiButtonVariant.primary
          : TuiButtonVariant.danger,
      centered: narrow,
      onPressed: () => onAnswer(true),
    );

    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            if (pinned != null || other != null) ...[
              Icon(Icons.gpp_maybe, color: error),
              const SizedBox(width: 8),
            ],
            Expanded(
              child: Semantics(
                header: true,
                child: Text(
                  title,
                  style: theme.textTheme.headlineMedium!.copyWith(
                    color: p.text,
                    fontSize: 18,
                  ),
                ),
              ),
            ),
          ],
        ),
        Flexible(
          child: TuiDialogScroll(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                const SizedBox(height: 12),
                Text(
                  pinned != null
                      ? 'Something at $where is answering for ${host.displayName} '
                            'with a key that is not the one pinned for that address. '
                            'The server may have been rebuilt — or something may be '
                            'intercepting the connection.'
                      : narrow
                      ? "The authenticity of $at can't be established. Check that "
                            "this matches the server's fingerprint."
                      : 'First connection to ${host.displayName} '
                            '${alternative ? 'at $at' : '($where)'}. Check the '
                            'fingerprint before you trust it.',
                ),
                if (other != null) ...[
                  const SizedBox(height: 12),
                  Text(
                    'The other address of ${host.displayName}, ${other.address}, is '
                    'pinned to a different key. Two addresses of one machine show '
                    'the same key, so this is either a different machine or '
                    'something sitting on $where.',
                    style: theme.textTheme.bodyMedium!.copyWith(color: error),
                  ),
                  const SizedBox(height: 8),
                  boxed('Pinned for ${other.address}', other.fingerprint),
                ],
                if (pinned != null) ...[
                  const SizedBox(height: 12),
                  boxed('Pinned', pinned),
                ],
                const SizedBox(height: 12),
                boxed(
                  pinned == null
                      ? '${_kind(check.keyType)}key fingerprint'
                      : 'Now',
                  check.fingerprint,
                ),
                if (added && !narrow) ...[
                  const SizedBox(height: 12),
                  Text(_discards, style: muted),
                ],
              ],
            ),
          ),
        ),
        const SizedBox(height: 16),
        if (narrow) ...[
          trust,
          const SizedBox(height: 8),
          cancel,
          if (added) ...[
            const SizedBox(height: 12),
            Text(_discards, textAlign: TextAlign.center, style: muted),
          ],
        ] else
          Row(
            mainAxisAlignment: MainAxisAlignment.end,
            children: [cancel, const SizedBox(width: 8), trust],
          ),
      ],
    );
  }
}

/// Shown while a server waits for the user to prove who they are somewhere
/// else — Tailscale SSH's check, for instance — in the connect sheet, and on
/// the shell's page while it still waits once the sheet has gone. The
/// connection is still open behind it, and finishing the sign-in is what
/// lets it through, so there is nothing to submit here.
///
/// [onOpen] takes the link to a web tab beside the session's shell, where
/// the user asked for it, and the connect carries on. Some identity
/// providers, Google in particular, refuse to sign in inside an embedded web
/// view; the tab's Open in browser is the way out then. Nothing here passes
/// the web view off as a browser to get past that: the providers' policies
/// forbid it.
class AuthCheckPrompt extends StatelessWidget {
  const AuthCheckPrompt({super.key, required this.url, required this.onOpen});

  final Uri url;
  final VoidCallback onOpen;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);

    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Icon(
          Icons.verified_user_outlined,
          size: 40,
          color: theme.colorScheme.primary,
        ),
        const SizedBox(height: 16),
        Text(
          'This host wants you to sign in',
          style: theme.textTheme.titleMedium,
          textAlign: TextAlign.center,
        ),
        const SizedBox(height: 8),
        Text(
          'Open the link, sign in, and this session continues on its own. '
          'Later sessions will not ask again until the check expires.',
          textAlign: TextAlign.center,
          style: theme.textTheme.bodySmall?.copyWith(
            color: theme.colorScheme.onSurfaceVariant,
          ),
        ),
        const SizedBox(height: 20),
        TuiButton(
          label: 'Open link',
          logName: 'Open link',
          prefix: '↗',
          onPressed: onOpen,
        ),
        const SizedBox(height: 12),
        SelectableText(
          url.toString(),
          textAlign: TextAlign.center,
          style: theme.textTheme.bodySmall?.copyWith(
            color: theme.colorScheme.onSurfaceVariant,
          ),
        ),
      ],
    );
  }
}

/// The tmux sessions running on a host, for Attach to pick one of: its name,
/// how many windows, when it started and last wrote, and whether a client is
/// attached to it already.
///
/// The app's own sessions come first, as the user asked for: they are the
/// ones a tab made, told by their name, and the rest are whatever somebody
/// started at a terminal. Within each group the session that wrote something
/// most recently is at the top, as [TmuxSession.parseList] sorts them, since
/// what brings anybody here is a thing they left running.
///
/// Every name is drawn as plain text. It comes from the host and can hold a
/// quote, a `$( )` or a backtick; nothing here interprets one, and the only
/// place a name goes afterwards is `TmuxSession.attachExisting`, which
/// passes it to the host as one quoted argument.
class TmuxSessionList extends StatelessWidget {
  const TmuxSessionList({
    super.key,
    required this.sessions,
    required this.onPick,
    this.onEnd,
    this.taken = const {},
  });

  final List<TmuxSessionInfo> sessions;
  final void Function(String name) onPick;

  /// Offered on each session not open in a tab here: ends it on the host,
  /// the caller asking first.
  final void Function(TmuxSessionInfo session)? onEnd;

  /// The names this host already has a tab on, shown and not offered.
  final Set<String> taken;

  static bool _ours(TmuxSessionInfo session) =>
      LiveSession.tmuxNamePattern.hasMatch(session.name);

  /// Those of [sessions] that "Open all" opens, in the order listed: every one
  /// not open in a tab here that tmux can be asked for.
  static List<TmuxSessionInfo> openable(
    List<TmuxSessionInfo> sessions,
    Set<String> taken,
  ) => [
    for (final session in [
      ...sessions.where(_ours),
      ...sessions.where((session) => !_ours(session)),
    ])
      if (!taken.contains(session.name) &&
          LiveSession.tmuxNameAllowed(session.name))
        session,
  ];

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final mine = sessions.where(_ours).toList();
    final theirs = sessions.where((session) => !_ours(session)).toList();
    // A heading over one list of one kind says nothing; over two it says
    // which is which.
    final headings = mine.isNotEmpty && theirs.isNotEmpty;
    Widget heading(String text) => Padding(
      padding: const EdgeInsets.only(top: 12, bottom: 4),
      child: Text(
        text,
        style: theme.textTheme.labelMedium?.copyWith(
          color: theme.colorScheme.primary,
        ),
      ),
    );
    Widget row(TmuxSessionInfo session) => _TmuxRow(
      session,
      taken: taken.contains(session.name),
      onPick: onPick,
      onEnd: onEnd,
    );
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (headings) heading("$appName's own"),
        for (final session in mine) row(session),
        if (headings) heading('Started on the host'),
        for (final session in theirs) row(session),
      ],
    );
  }
}

/// One session in [TmuxSessionList]: its name, and the little tmux can say
/// about it for free.
class _TmuxRow extends StatelessWidget {
  const _TmuxRow(
    this.session, {
    required this.taken,
    required this.onPick,
    this.onEnd,
  });

  final TmuxSessionInfo session;
  final void Function(TmuxSessionInfo session)? onEnd;

  /// Open in a tab here already: see [openInSheet].
  final bool taken;
  final void Function(String name) onPick;

  /// How long ago, as the chat's session list says it.
  static String _ago(DateTime at) {
    final since = DateTime.now().difference(at);
    if (since.inMinutes < 1) return 'just now';
    if (since.inHours < 1) return '${since.inMinutes}m ago';
    if (since.inDays < 1) return '${since.inHours}h ago';
    return '${since.inDays}d ago';
  }

  @override
  Widget build(BuildContext context) {
    // A name tmux reads as an id however it is asked for would join another
    // session: see [LiveSession.tmuxNameAllowed].
    final reachable = LiveSession.tmuxNameAllowed(session.name);
    final windows = session.windows == 1
        ? '1 window'
        : '${session.windows} windows';
    final running = session.running;
    return TuiSheetOption(
      // What runs there and where; its name, which may tell nothing, small
      // and last.
      label: running ?? session.name,
      tail: running == null ? null : session.name,
      meta: [
        windows,
        'started ${_ago(session.created)}',
        // Only when something has happened since: a session nobody has
        // typed in carries the time it was made as its activity too, and
        // saying it twice tells nobody anything.
        if (session.activity.isAfter(session.created))
          'wrote ${_ago(session.activity)}',
        if (taken)
          'open in a tab here'
        else if (!reachable)
          "tmux can't be asked for it by name"
        else if (session.inUse)
          'attached elsewhere',
      ].join(' · '),
      maxLines: 3,
      flush: true,
      enabled: !taken && reachable,
      trailing: onEnd == null || taken || !reachable
          ? null
          : IconButton(
              // Which one, or a screen reader hears the same for every row.
              tooltip:
                  'End session on the host: '
                  '${[?running, session.name].join(', ')}',
              icon: const Icon(Icons.close, size: 18),
              onPressed: () => onEnd!(session),
            ),
      onTap: () => onPick(session.name),
    );
  }
}
