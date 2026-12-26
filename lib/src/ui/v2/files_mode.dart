import 'dart:async';

import 'package:flutter/foundation.dart' show defaultTargetPlatform;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../files/file_browser.dart';
import '../../files/project_search.dart' show searchCap;
import '../../telemetry/app_log.dart';
import '../../telemetry/tap_log.dart';
import '../file_browser_page.dart' show confirmSaveFileRoot;
import '../file_download.dart' show desktopDownloads;
import '../file_editor_page.dart'
    show copyRemoteContent, isHtmlFile, isImageFile;
import '../folder_download.dart' show canArchive;
import '../right_click.dart';
import '../settings_page.dart' show showDotfiles;
import '../termul/components.dart';
import '../terminal_link.dart';
import '../termul/termul_palette.dart';
import '../termul/termul_theme.dart';
import '../toast.dart';
import 'files_actions.dart';
import 'files_controller.dart';
import 'menu_sheet.dart';
import 'files_rows.dart';
import 'sidebar_row.dart';

export 'files_controller.dart';

/// The sidebar's Files mode: the selected project's tree on the host, a
/// filter on its file names, and a content search: through every project of the
/// workspace, or on a phone the one its scope line names.
///
/// It draws no padding of its own at the sides: the sidebar gives its mode
/// body that. The controller holds all of its state, so it may be built and
/// thrown away as the sidebar's mode changes.
class FilesMode extends StatefulWidget {
  const FilesMode({
    super.key,
    required this.controller,
    required this.onOpenFile,
    this.activePath,
    this.onSelectProject,
    this.onOpenTerminal,
    this.onTypePath,
    this.onOpenHtml,
    this.onRemoved,
    this.onRenamed,
    this.onSaveRoot,
    this.follow,
    this.onRefresh,
    this.phone = false,
    this.onPanel,
  });

  final FilesModeController controller;

  /// Opens a file in the main area: at a line, with a word marked there, for
  /// a search result.
  final void Function(String path, {int? line, String? highlight}) onOpenFile;

  /// The file the main area shows, whose row is drawn selected.
  final String? activePath;

  /// A project picked from the header's menu.
  final void Function(String projectId)? onSelectProject;

  /// Opens a terminal in [folder]; null leaves Open in terminal out.
  final void Function(String folder)? onOpenTerminal;

  /// Puts a path at a shell's prompt; null leaves Type path out.
  final void Function(String path)? onTypePath;

  /// Shows an HTML file in a web tab; null where there are none.
  final void Function(String path)? onOpenHtml;

  /// [path] is gone from the host: whatever shows it, or a file under it,
  /// closes.
  final void Function(String path)? onRemoved;

  /// [from] is now [to], a file or a folder.
  final void Function(String from, String to)? onRenamed;

  /// Writes the tree's folder into the saved host; null leaves Save root out.
  final Future<void> Function(String root)? onSaveRoot;

  /// Follow in terminal: its switch, and where a folder opened here takes the
  /// shell. Null leaves it out.
  final TerminalLink? follow;

  /// Run with a Refresh: a followed terminal's folder is read again too.
  final VoidCallback? onRefresh;

  /// The phone's layout: the body of a whole screen, rows and buttons sized
  /// for a finger, and a sheet from the bottom for each menu and question.
  final bool phone;

  /// Opens the terminal's own file drawer; null leaves the button out.
  final VoidCallback? onPanel;

  @override
  State<FilesMode> createState() => _FilesModeState();
}

class _FilesModeState extends State<FilesMode> {
  FilesModeController get _files => widget.controller;

  /// The row whose menu is open, drawn selected.
  String? _menuFor;

  late Listenable _changes;

  void _listen() {
    _changes = Listenable.merge([_files, _files.focus, showDotfiles])
      ..addListener(_redraw);
    // After the frame: the first read tells its listeners at once.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      _files.oneProject = widget.phone;
      unawaited(_files.open());
    });
  }

  void _redraw() => setState(() {});

  @override
  void initState() {
    super.initState();
    _listen();
  }

  @override
  void didUpdateWidget(FilesMode oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.controller == widget.controller) {
      if (oldWidget.phone != widget.phone) {
        // After the frame: it tells its listeners at once.
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted) _files.oneProject = widget.phone;
        });
      }
      return;
    }
    _changes.removeListener(_redraw);
    _listen();
  }

  @override
  void dispose() {
    _changes.removeListener(_redraw);
    super.dispose();
  }

  TermulPalette get _p => TermulThemeData.of(context).palette;

  TextStyle _text(double size, {Color? color, FontWeight? weight}) =>
      Theme.of(context).textTheme.bodyMedium!.copyWith(
        fontSize: size,
        height: 1.35,
        color: color ?? _p.text,
        fontWeight: weight,
      );

  @override
  Widget build(BuildContext context) {
    final body = _body();
    if (!widget.phone) return body;
    final filtered = _files.nameText.text.isNotEmpty;
    return PopScope(
      canPop: !filtered && !_files.canGoBack,
      onPopInvokedWithResult: (popped, _) {
        if (popped) return;
        if (filtered) {
          _files.nameText.clear();
          _files.filterNames('');
        } else {
          unawaited(_goBack());
        }
      },
      child: body,
    );
  }

  Widget _body() => Material(
    type: MaterialType.transparency,
    child: !_files.supported
        ? Align(
            alignment: Alignment.topLeft,
            child: _note('Files on a Windows host are not supported yet.'),
          )
        : Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              _box(),
              const SizedBox(height: 6),
              if (_files.mode == FilesSearchMode.name) ...[
                _header(),
                Expanded(child: _tree()),
              ] else ...[
                // The phone's scope line: the tree's own header, so the
                // project and the folder searched are seen and changed there.
                if (widget.phone) _header(),
                Expanded(child: _results()),
              ],
            ],
          ),
  );

  Widget _note(String text, {Color? color, double size = 11}) => Padding(
    padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 4),
    child: Text(text, style: _text(size, color: color ?? _p.dim)),
  );

  // --- the box ----------------------------------------------------------

  Widget _box() {
    final names = _files.mode == FilesSearchMode.name;
    final text = names ? _files.nameText : _files.contentText;
    void typed() {
      if (names) {
        _files.filterNames(text.text);
      } else {
        _files.searchTyped();
      }
    }

    return Container(
      constraints: BoxConstraints(
        minHeight: widget.phone ? SidebarRow.touchHeight : 36,
      ),
      padding: const EdgeInsets.only(left: 10, right: 4),
      decoration: BoxDecoration(
        color: _p.bg,
        borderRadius: BorderRadius.circular(8),
        border: Border.all(
          color: _files.focus.hasFocus ? _p.accent : _p.border,
        ),
      ),
      child: Row(
        children: [
          Icon(
            Icons.search,
            size: 15,
            color: _files.focus.hasFocus ? _p.accent : _p.dim,
          ),
          const SizedBox(width: 7),
          Expanded(
            child: TextField(
              key: ValueKey(_files.mode),
              controller: text,
              focusNode: _files.focus,
              style: _text(13),
              cursorColor: _p.accent,
              onChanged: (_) => typed(),
              onSubmitted: names
                  ? null
                  : (_) {
                      unawaited(_files.search());
                      _files.focus.requestFocus();
                    },
              decoration: InputDecoration(
                isDense: true,
                filled: false,
                border: InputBorder.none,
                enabledBorder: InputBorder.none,
                focusedBorder: InputBorder.none,
                contentPadding: EdgeInsets.zero,
                // A size under the typed text, so "Filter files" fits beside
                // the switch in a mono UI font.
                hintText: names ? 'Filter files' : 'Search',
                hintStyle: _text(12, color: _p.dim),
              ),
            ),
          ),
          if (text.text.isNotEmpty)
            _iconButton(Icons.close, 'Clear', () {
              text.clear();
              typed();
            }),
          Container(
            padding: const EdgeInsets.all(2),
            decoration: BoxDecoration(
              color: _p.surface.withValues(alpha: 0.5),
              borderRadius: BorderRadius.circular(6),
            ),
            child: Row(
              children: [
                _segment('Name', FilesSearchMode.name),
                _segment('Content', FilesSearchMode.content),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _segment(String label, FilesSearchMode mode) {
    final on = _files.mode == mode;
    return Semantics(
      container: true,
      button: true,
      selected: on,
      child: InkWell(
        borderRadius: BorderRadius.circular(5),
        onTap: () {
          logTap(context, label, 'switch');
          _files.setMode(mode);
          _files.focus.requestFocus();
        },
        child: Container(
          padding: EdgeInsets.symmetric(
            horizontal: widget.phone ? 10 : 6,
            vertical: widget.phone ? 11 : 3,
          ),
          decoration: BoxDecoration(
            color: on ? _p.selection : null,
            borderRadius: BorderRadius.circular(5),
          ),
          child: Text(
            label,
            style: _text(
              11,
              color: on ? _p.accent : _p.dim,
              weight: FontWeight.w600,
            ),
          ),
        ),
      ),
    );
  }

  Widget _iconButton(
    IconData icon,
    String name,
    VoidCallback? onTap, {
    Color? ink,
  }) {
    final color = onTap == null ? _p.dim.withValues(alpha: 0.4) : ink ?? _p.dim;
    return Tooltip(
      message: name,
      child: InkResponse(
        radius: widget.phone ? 22 : 14,
        onTap: onTap == null
            ? null
            : () {
                logTap(context, name, 'button');
                onTap();
              },
        child: widget.phone
            ? SizedBox.square(
                dimension: SidebarRow.touchHeight,
                child: Icon(icon, size: 18, color: color),
              )
            : Padding(
                padding: const EdgeInsets.all(5),
                child: Icon(icon, size: 14, color: color),
              ),
      ),
    );
  }

  /// [child] made tall enough for a finger, on a phone.
  Widget _touch(Widget child) => widget.phone
      ? ConstrainedBox(
          constraints: const BoxConstraints(
            minHeight: SidebarRow.touchHeight,
            minWidth: SidebarRow.touchHeight,
          ),
          child: child,
        )
      : child;

  // --- the tree ---------------------------------------------------------

  /// The project's name, which switches project; ‹ while the tree was moved;
  /// and the folder it hangs from, which opens everything about that folder.
  /// The tree's toolbar is under it on a desktop. A phone has none: ⋮ in this
  /// row opens the same in a sheet, and the row stays over a content search.
  Widget _header() {
    final project = _files.project;
    if (project == null) return const SizedBox.shrink();
    // A phone's row reads in the UI's own font, larger than the sidebar's.
    final style = widget.phone
        ? _text(12, color: _p.dim)
        : _text(10, color: _p.dim).copyWith(fontFamily: TermulFonts.mono);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.only(left: 6),
          child: Row(
            children: [
              if (!_files.loose)
                ConstrainedBox(
                  constraints: BoxConstraints(
                    maxWidth: widget.phone ? 180 : 110,
                  ),
                  child: Builder(
                    builder: (button) => Semantics(
                      container: true,
                      button: true,
                      child: InkWell(
                        onTap: () => unawaited(_pickProject(button)),
                        child: _touch(
                          Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Flexible(
                                child: Text(
                                  project.name,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: widget.phone
                                      ? _text(
                                          13,
                                          color: _p.muted,
                                          weight: FontWeight.w600,
                                        )
                                      : _text(12, weight: FontWeight.w700),
                                ),
                              ),
                              Icon(
                                Icons.keyboard_arrow_down,
                                size: widget.phone ? 12 : 14,
                                color: _p.dim,
                              ),
                            ],
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              if (_files.canGoBack)
                _iconButton(
                  Icons.chevron_left,
                  'Back to the previous folder',
                  () => unawaited(_goBack()),
                ),
              const SizedBox(width: 6),
              Expanded(
                child: Align(
                  // Alone in the row, the folder is its title.
                  alignment: _files.loose
                      ? Alignment.centerLeft
                      : Alignment.centerRight,
                  child: Builder(
                    builder: (button) => Semantics(
                      container: true,
                      button: true,
                      child: InkWell(
                        key: const ValueKey('files-path'),
                        onTap: _files.root == null
                            ? null
                            : () => unawaited(_pathMenu(button)),
                        child: _touch(
                          Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Flexible(
                                child: LayoutBuilder(
                                  builder: (context, box) => Text(
                                    _fitted(
                                      _files.shownPath(project),
                                      box.maxWidth,
                                      style,
                                    ),
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: style,
                                  ),
                                ),
                              ),
                              Icon(
                                Icons.keyboard_arrow_down,
                                size: 12,
                                color: _p.dim,
                              ),
                            ],
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
              if (widget.phone) ...[
                if (widget.onPanel case final panel?)
                  _iconButton(
                    Icons.view_sidebar_outlined,
                    'Open file drawer',
                    panel,
                  ),
                if (_files.reading)
                  const Padding(
                    padding: EdgeInsets.all(5),
                    child: SidebarSpinner(),
                  ),
                Builder(
                  builder: (button) => _iconButton(
                    Icons.more_vert,
                    'Tree actions',
                    _files.root == null
                        ? null
                        : () => unawaited(_treeMenu(button, project.name)),
                    ink: _p.muted,
                  ),
                ),
              ],
            ],
          ),
        ),
        if (!widget.phone) _toolbar(),
      ],
    );
  }

  /// [path], its front given way where [width] has no room for all of it: the
  /// folder's own name is what tells one root from another.
  String _fitted(String path, double width, TextStyle style) {
    final scaler = MediaQuery.textScalerOf(context);
    bool fits(String text) {
      final painter = TextPainter(
        text: TextSpan(text: text, style: style),
        textDirection: TextDirection.ltr,
        textScaler: scaler,
        maxLines: 1,
      )..layout();
      final fitted = painter.width <= width;
      painter.dispose();
      return fitted;
    }

    if (fits(path)) return path;
    final parts = path.split('/').where((part) => part.isNotEmpty).toList();
    for (var i = 1; i < parts.length; i++) {
      final tail = '…/${parts.sublist(i).join('/')}';
      if (fits(tail)) return tail;
    }
    return parts.isEmpty ? path : '…/${parts.last}';
  }

  /// The HTML file last touched, the one the browser button is for.
  String? get _page {
    final at = _files.focused;
    return at != null &&
            isHtmlFile(at) &&
            !(_files.entryAt(at)?.isTraversable ?? false)
        ? at
        : null;
  }

  /// What is done to the tree's folder, and to the tree.
  Widget _toolbar() {
    final root = _files.root;
    final html = widget.onOpenHtml;
    final page = _page;
    final dotfiles = showDotfiles.value;
    return Row(
      children: [
        _iconButton(
          Icons.note_add_outlined,
          'New file',
          root == null
              ? null
              : () => unawaited(_files.startNew(FilesEditKind.newFile, root)),
        ),
        _iconButton(
          Icons.create_new_folder_outlined,
          'New folder',
          root == null
              ? null
              : () => unawaited(_files.startNew(FilesEditKind.newFolder, root)),
        ),
        _iconButton(
          Icons.upload_outlined,
          'Upload here',
          root == null
              ? null
              : () => unawaited(
                  pickAndUpload(context, _files, root, sheet: widget.phone),
                ),
        ),
        if (html != null)
          _iconButton(
            Icons.open_in_browser,
            'Open in browser tab',
            page == null ? null : () => html(page),
          ),
        if (_files.reading)
          const Padding(padding: EdgeInsets.all(5), child: SidebarSpinner())
        else
          _iconButton(Icons.refresh, 'Refresh', _refresh),
        _iconButton(Icons.unfold_less, 'Collapse all', _files.collapseAll),
        const Spacer(),
        _dotfilesToggle(dotfiles),
      ],
    );
  }

  void _refresh() {
    widget.onRefresh?.call();
    unawaited(_files.refresh());
  }

  /// The phone's toolbar, as a sheet.
  Future<void> _treeMenu(BuildContext button, String project) async {
    final root = _files.root!;
    final html = widget.onOpenHtml;
    final page = _page;
    final dotfiles = showDotfiles.value;
    logTap(context, 'Tree actions', 'button');
    await _menu(Offset.zero, title: project, [
      ..._newEntries(root),
      if (html != null)
        _item(
          Icons.open_in_browser,
          'Open in browser tab',
          () => html(page!),
          enabled: page != null,
        ),
      _item(Icons.refresh, 'Refresh', _refresh, enabled: !_files.reading),
      _item(Icons.unfold_less, 'Collapse all', _files.collapseAll),
      TuiMenuItem(
        value: () => unawaited(showDotfiles.choose(!dotfiles)),
        label: 'Show dotfiles',
        logName: 'Show dotfiles',
        leading: Icon(Icons.visibility_outlined, size: 14, color: _p.muted),
        shortcut: dotfiles ? '✓' : null,
        checked: dotfiles,
      ),
    ]);
  }

  Widget _dotfilesToggle(bool on) => Tooltip(
    message: on ? 'Hide dotfiles' : 'Show dotfiles',
    child: Semantics(
      container: true,
      button: true,
      selected: on,
      child: InkWell(
        key: const ValueKey('files-dotfiles'),
        borderRadius: BorderRadius.circular(6),
        onTap: () {
          logTap(context, 'Show dotfiles', 'switch');
          unawaited(showDotfiles.choose(!on));
        },
        child: _touch(
          Center(
            widthFactor: 1,
            heightFactor: 1,
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
              decoration: BoxDecoration(
                color: on ? _p.selection : null,
                borderRadius: BorderRadius.circular(6),
                border: Border.all(color: _p.border),
              ),
              child: Text(
                '.*',
                style: _text(
                  11,
                  color: on ? _p.accent : _p.dim,
                  weight: FontWeight.w700,
                ).copyWith(fontFamily: TermulFonts.mono),
              ),
            ),
          ),
        ),
      ),
    ),
  );

  // --- the tree's folder ----------------------------------------------

  void _follow(String folder) {
    final follow = widget.follow;
    if (follow == null || !follow.follow || _noShell(follow)) return;
    appLog.add('action files follow');
    follow.followTo(folder);
  }

  /// Says there is no shell to move, where there is none: ticked, nothing
  /// else would tell.
  bool _noShell(TerminalLink follow) {
    final why = follow.missing?.call();
    if (why == null) return false;
    showToast(context, why, type: TuiToastType.warning);
    return true;
  }

  /// Hangs the tree from [folder], the shell with it where it follows.
  Future<void> _setRoot(String folder) =>
      _moved((files) => files.setRoot(folder));

  Future<void> _goBack() => _moved((files) => files.back());

  Future<void> _moved(
    Future<void> Function(FilesModeController files) move,
  ) async {
    // Taken now: the view may be gone when the host answers.
    final files = _files;
    final before = files.root;
    final moving = move(files);
    // The move dropped the results, made against the old folder: the words in
    // the box are searched for from the new one.
    if (files.mode == FilesSearchMode.content) unawaited(files.search());
    await moving;
    final root = files.root;
    if (mounted && root != null && root != before && files.failure == null) {
      _follow(root);
    }
  }

  /// The folders above the tree's, nearest first, any of which it can hang
  /// from instead, and what else acts on that folder.
  Future<void> _pathMenu(BuildContext button) async {
    final root = _files.root!;
    logTap(context, 'Folder path', 'menu');
    final box = button.findRenderObject()! as RenderBox;
    final at = box.localToGlobal(Offset(0, box.size.height));
    final save = widget.onSaveRoot;
    final follow = widget.follow;
    final above = RemotePath.crumbs(root).reversed.skip(1).toList();
    await _menu(at, title: _files.said(root), [
      for (final crumb in above)
        TuiMenuItem(
          value: () => unawaited(_setRoot(crumb.path)),
          label: _files.said(crumb.path),
          // Never the folder's own name in the log.
          logName: 'Parent folder',
          leading: Icon(Icons.folder_outlined, size: 14, color: _p.muted),
        ),
      if (above.isNotEmpty) const TuiMenuDivider(),
      _item(Icons.search, 'Search file contents…', _files.searchContent),
      if (save != null)
        _item(
          Icons.dns_outlined,
          'Save root to host config',
          () => unawaited(
            confirmSaveFileRoot(context, _files.host.name, root, save),
          ),
        ),
      if (follow != null)
        TuiMenuItem(
          value: () {
            follow.follow = !follow.follow;
            if (follow.follow) _noShell(follow);
          },
          label: 'Follow in terminal',
          logName: 'Follow in terminal',
          leading: Icon(Icons.terminal, size: 14, color: _p.muted),
          shortcut: follow.follow ? '✓' : null,
          checked: follow.follow,
        ),
    ]);
  }

  Future<void> _pickProject(BuildContext button) async {
    logTap(context, 'Switch project', 'menu');
    final entries = <TuiMenuEntry<String>>[
      TuiMenuHeader('Projects in ${_files.workspaceName}'),
      for (final project in _files.projects)
        TuiMenuItem(
          value: project.id,
          label: project.id == _files.defaultProjectId
              ? '${project.name} · default'
              : project.name,
          logName: 'Project',
          leading: Icon(
            Icons.folder_outlined,
            size: 14,
            color: project.id == _files.project?.id ? _p.accent : _p.dim,
          ),
          shortcut: project.id == _files.project?.id ? '✓' : null,
          checked: project.id == _files.project?.id,
        ),
    ];
    final id = widget.phone
        ? await showMenuSheet<String>(context, entries)
        : await showTuiMenu<String>(context, anchor: button, entries: entries);
    if (id == null || !mounted) return;
    _files.selectProject(id);
    widget.onSelectProject?.call(id);
  }

  Widget _tree() {
    final failure = _files.failure;
    if (failure != null) {
      return _list([_failureCard(failure, _files.retry)]);
    }
    final project = _files.project;
    if (project == null) {
      return _list([_note('This workspace has no project.')]);
    }
    if (!_files.hasTree) {
      return _list([
        _busy('Reading ${_files.shownPath(project)}…'),
        for (final width in const [150.0, 110.0, 130.0, 90.0, 120.0])
          Padding(
            padding: const EdgeInsets.fromLTRB(22, 9, 0, 9),
            child: Row(
              children: [
                Container(width: 14, height: 14, color: _p.surface),
                const SizedBox(width: 8),
                Container(width: width, height: 10, color: _p.surface),
              ],
            ),
          ),
      ]);
    }
    // Empty space is the project's folder.
    return GestureDetector(
      behavior: HitTestBehavior.translucent,
      onSecondaryTapUp: (d) => unawaited(_rootMenu(d.globalPosition)),
      onLongPressStart: (d) => unawaited(_rootMenu(d.globalPosition)),
      child: _files.nameText.text.isNotEmpty
          ? _filtered(_files.loose ? _files.shownPath(project) : project.name)
          : _whole(),
    );
  }

  static const _onlyDotfiles =
      'Only dotfiles here. Show them with the dotfiles toggle.';

  Widget _whole() {
    final root = _files.root!;
    final rows = _treeRows(
      _files.rows(dotfiles: showDotfiles.value),
      filtering: false,
    );
    if (rows.isEmpty) {
      final hidden = !showDotfiles.value && _files.onlyDotfiles(root);
      return _list([_note(hidden ? _onlyDotfiles : 'This folder is empty')]);
    }
    // A new folder, or another project's, is a new list.
    return _TreeList(
      key: ValueKey('tree-$root'),
      files: _files,
      rows: rows,
      rowHeight: widget.phone ? SidebarRow.touchHeight : SidebarRow.minHeight,
    );
  }

  Widget _lines(List<Widget> rows) => ListView.builder(
    padding: EdgeInsets.zero,
    itemCount: rows.length,
    itemBuilder: (context, i) => rows[i],
  );

  /// The tree's rows, with the name field and the transfers where they
  /// belong.
  List<Widget> _treeRows(List<FilesRow> rows, {required bool filtering}) {
    final root = _files.root!;
    final edit = _files.editing;
    final out = <Widget>[];
    // The depth at which "This folder is empty" would now be untrue.
    int? filled;

    void inside(String folder, int depth) {
      final before = out.length;
      if (edit != null &&
          edit.kind != FilesEditKind.rename &&
          edit.folder == folder) {
        out.add(_nameField(edit, depth));
      }
      for (final job in _files.jobs) {
        if (job.upload && job.anchor == folder) out.add(_jobRow(job, depth));
      }
      if (out.length > before) filled = depth;
    }

    inside(root, 0);
    for (final row in rows) {
      final entry = row.entry;
      if (entry == null) {
        if (row.unreadable || row.depth != filled) {
          out.add(_row(row, filtering: filtering));
        }
        continue;
      }
      out.add(
        edit != null && edit.entry?.path == entry.path
            ? _nameField(edit, row.depth)
            : _row(row, filtering: filtering),
      );
      for (final job in _files.jobs) {
        if (!job.upload && job.anchor == entry.path) {
          out.add(_jobRow(job, row.depth));
        }
      }
      if (entry.isTraversable && (filtering || _files.isExpanded(entry.path))) {
        inside(entry.path, row.depth + 1);
      }
    }
    return out;
  }

  Widget _nameField(FilesEdit edit, int depth) => FilesNameField(
    key: ObjectKey(edit),
    files: _files,
    edit: edit,
    depth: depth,
    onSubmit: () => unawaited(_commit()),
    touch: widget.phone,
  );

  Widget _jobRow(FilesJob job, int depth) => FilesJobRow(
    key: ObjectKey(job),
    files: _files,
    job: job,
    depth: depth,
    touch: widget.phone,
    onRetry: () => unawaited(
      job.upload
          ? retryUpload(context, _files, job)
          : runDownload(context, _files, job, sheet: widget.phone),
    ),
  );

  Future<void> _commit() async {
    final edit = _files.editing;
    // Taken now: the view may be gone when the host answers.
    final open = widget.onOpenFile;
    final renamed = widget.onRenamed;
    final path = await commitName(context, _files);
    if (path == null || edit == null) return;
    switch (edit.kind) {
      case FilesEditKind.newFile:
        // What a new file is for is being written in.
        open(path);
      case FilesEditKind.rename:
        renamed?.call(edit.entry!.path, path);
      case FilesEditKind.newFolder:
    }
  }

  Widget _filtered(String projectName) {
    final needle = _files.nameText.text;
    final found = _files.filtered(dotfiles: showDotfiles.value);
    if (found == null) {
      return _list([
        if (_files.readingFiles)
          _busy('Reading file names…')
        else
          _note('The file names could not be read.'),
      ]);
    }
    final (:rows, :count, :folders) = found;
    if (count + folders == 0) {
      return _list([_note("No files match '$needle' in $projectName")]);
    }
    final said = [
      if (count > 0) '$count ${count == 1 ? 'file' : 'files'}',
      if (folders > 0) '$folders ${folders == 1 ? 'folder' : 'folders'}',
    ].join(' and ');
    final verb = count + folders == 1 ? 'matches' : 'match';
    return _lines([
      ..._treeRows(rows, filtering: true),
      _note("$said $verb '$needle' in $projectName"),
    ]);
  }

  Widget _row(FilesRow row, {required bool filtering}) {
    final entry = row.entry;
    if (entry == null) {
      return Padding(
        padding: EdgeInsets.only(
          left: SidebarRow.indent * row.depth + 18,
          top: 4,
          bottom: 4,
        ),
        child: Text(
          row.unreadable
              ? 'Could not read this folder'
              : row.hidden
              ? _onlyDotfiles
              : 'This folder is empty',
          style: _text(12, color: row.unreadable ? _p.red : _p.dim),
        ),
      );
    }
    final folder = entry.isTraversable;
    final mark = _files.markOf(entry.path);
    final line = SidebarRow(
      touch: widget.phone,
      label: entry.name,
      depth: row.depth,
      chevron: !folder
          ? SidebarChevron.blank
          : filtering
          ? SidebarChevron.open
          : _files.isExpanded(entry.path)
          ? (_files.isLoading(entry.path)
                ? SidebarChevron.loading
                : SidebarChevron.open)
          : SidebarChevron.closed,
      icon: folder ? Icons.folder_outlined : Icons.insert_drive_file_outlined,
      mark: mark,
      markColor: mark == 'A' ? _p.green : _p.yellow,
      selected: _menuFor != null
          ? entry.path == _menuFor
          : folder
          ? entry.path == _files.followed
          : entry.path == (widget.activePath ?? _files.selected),
      logName: folder ? 'Folder' : 'File',
      // A filtered tree is every match, all open.
      onTap: folder && filtering ? null : () => _openEntry(entry),
    );
    return GestureDetector(
      key: ValueKey(entry.path),
      onSecondaryTapUp: (d) => unawaited(_entryMenu(entry, d.globalPosition)),
      onLongPressStart: (d) => unawaited(_entryMenu(entry, d.globalPosition)),
      child: line,
    );
  }

  TuiMenuItem<VoidCallback> _item(
    IconData icon,
    String label,
    VoidCallback action, {
    bool enabled = true,
    bool destructive = false,
  }) => TuiMenuItem(
    value: action,
    label: label,
    logName: label,
    enabled: enabled,
    destructive: destructive,
    leading: Icon(icon, size: 14, color: destructive ? _p.red : _p.muted),
  );

  /// A menu at the pointer, or on a phone a sheet headed [title].
  Future<void> _menu(
    Offset at,
    List<TuiMenuEntry<VoidCallback>> entries, {
    String? title,
  }) async {
    if (widget.phone) {
      (await showMenuSheet<VoidCallback>(
        context,
        entries,
        title: title,
      ))?.call();
    } else {
      await showActionsAt(context, at, entries);
    }
  }

  /// What can be made in [folder].
  List<TuiMenuEntry<VoidCallback>> _newEntries(String folder) => [
    _item(
      Icons.insert_drive_file_outlined,
      'New file…',
      _inTree(() => unawaited(_files.startNew(FilesEditKind.newFile, folder))),
    ),
    _item(
      Icons.folder_outlined,
      'New folder…',
      _inTree(
        () => unawaited(_files.startNew(FilesEditKind.newFolder, folder)),
      ),
    ),
    _item(
      Icons.upload_outlined,
      'Upload here…',
      _inTree(
        () => unawaited(
          pickAndUpload(context, _files, folder, sheet: widget.phone),
        ),
      ),
    ),
  ];

  /// What is made shows in the tree, so a content search gives way to it: the
  /// name field and the upload's progress are its rows.
  VoidCallback _inTree(VoidCallback make) => () {
    _files.setMode(FilesSearchMode.name);
    make();
  };

  Future<void> _rootMenu(Offset at) async {
    final root = _files.root;
    if (root == null) return;
    await _menu(at, title: _files.said(root), [
      ..._newEntries(root),
      ..._shellEntries(root),
    ]);
  }

  /// What takes [path] to a shell.
  List<TuiMenuEntry<VoidCallback>> _shellEntries(
    String path, {
    bool folder = true,
  }) {
    final terminal = widget.onOpenTerminal;
    final type = widget.onTypePath;
    return [
      if (folder && terminal != null)
        _item(Icons.terminal, 'Open in terminal', () => terminal(path)),
      if (type != null)
        _item(Icons.edit_outlined, 'Type path in terminal', () {
          appLog.add('action files type path');
          type(path);
        }),
    ];
  }

  /// A file's or a folder's menu: what the design draws, then what the file
  /// drawer has besides.
  Future<void> _entryMenu(RemoteEntry entry, Offset at) async {
    final folder = entry.isTraversable;
    // A file, or a link to one.
    final isFile =
        entry.kind == RemoteEntryKind.file ||
        (entry.kind == RemoteEntryKind.symlink &&
            entry.targetIsDirectory == false);
    final html = widget.onOpenHtml;
    _files.focused = entry.path;
    setState(() => _menuFor = entry.path);

    final copyPath = _item(Icons.copy_outlined, 'Copy path', () {
      unawaited(Clipboard.setData(ClipboardData(text: entry.path)));
      showToast(context, 'Path copied', type: TuiToastType.success);
    });
    final rename = _item(
      Icons.edit_outlined,
      'Rename…',
      () => _files.startRename(entry),
    );
    final delete = _item(
      Icons.delete_outline,
      'Delete…',
      () => unawaited(_delete(entry)),
      // Red in the phone's sheet; the desktop's menu keeps it plain.
      destructive: widget.phone,
    );
    void download({bool? zip}) => unawaited(
      runDownload(
        context,
        _files,
        FilesJob(upload: false, anchor: entry.path, name: entry.name, zip: zip),
        sheet: widget.phone,
      ),
    );

    final downloads = [
      if (folder && canArchive(_files.host.browser()))
        _item(
          Icons.folder_zip_outlined,
          'Download as zip',
          () => download(zip: true),
        ),
      if (folder && desktopDownloads)
        _item(
          Icons.download_outlined,
          'Download folder',
          () => download(zip: false),
        ),
    ];

    await _menu(at, title: entry.name, [
      if (folder) ...[
        ..._newEntries(entry.path),
        _item(
          Icons.layers_outlined,
          'Set as root',
          () => unawaited(_setRoot(entry.path)),
        ),
        const TuiMenuDivider(),
        if (downloads.isNotEmpty) ...[...downloads, const TuiMenuDivider()],
        ..._shellEntries(entry.path),
      ] else ...[
        _item(
          Icons.insert_drive_file_outlined,
          'Open',
          () => _openEntry(entry),
        ),
        if (isFile) _item(Icons.download_outlined, 'Download', download),
        if (html != null && isFile && isHtmlFile(entry.path))
          _item(
            Icons.open_in_browser,
            'Open in browser tab',
            () => html(entry.path),
          ),
        const TuiMenuDivider(),
        ..._shellEntries(entry.path, folder: false),
        if (isFile && !isImageFile(entry.path))
          _item(
            Icons.content_copy,
            'Copy content',
            () => unawaited(
              copyRemoteContent(context, _files.host.browser(), entry),
            ),
          ),
      ],
      copyPath,
      const TuiMenuDivider(),
      rename,
      delete,
    ]);
    if (mounted) setState(() => _menuFor = null);
  }

  Future<void> _delete(RemoteEntry entry) async {
    final removed = widget.onRemoved;
    if (await confirmDelete(context, _files, entry, sheet: widget.phone)) {
      removed?.call(entry.path);
    }
  }

  void _openEntry(RemoteEntry entry) {
    _files.focused = entry.path;
    if (entry.isTraversable) {
      // Opened or shut, a tapped folder is where the user is looking, so a
      // shell told to follow goes there too.
      _follow(entry.path);
      unawaited(_files.toggle(entry.path));
      return;
    }
    if (entry.kind != RemoteEntryKind.file) {
      showToast(
        context,
        entry.kind == RemoteEntryKind.symlink
            ? '${entry.name} is a link that points nowhere.'
            : '${entry.name} is not a regular file.',
        type: TuiToastType.error,
      );
      return;
    }
    appLog.add('action files open');
    setState(() => _files.selected = entry.path);
    widget.onOpenFile(entry.path);
  }

  // --- the search -------------------------------------------------------

  Widget _results() {
    final failure = _files.searchFailure;
    if (failure != null) {
      return _list([_failureCard(failure, _files.retrySearch)]);
    }
    if (_files.searched.isEmpty) return _list(_searchHelp());
    final groups = _files.groups;
    final total = _files.total;
    final stopped = _files.stopped;
    if (!_files.searching && total == 0) {
      return _list([
        Padding(
          padding: const EdgeInsets.fromLTRB(10, 8, 6, 0),
          child: Row(
            children: [
              Icon(Icons.search, size: 15, color: _p.dim),
              const SizedBox(width: 8),
              Text(
                stopped ? 'Search stopped' : 'No results',
                style: _text(13, weight: FontWeight.w600),
              ),
            ],
          ),
        ),
        Padding(
          padding: const EdgeInsets.only(left: 4),
          child: _note(
            size: stopped && widget.phone ? 12 : 11,
            stopped
                ? 'Nothing found before you stopped.'
                : "Nothing matches '${_files.searched}' in "
                      '${_files.loose || _files.oneProject ? _files.project!.name : 'any project of '
                                '${_files.workspaceName}'}.',
          ),
        ),
        if (stopped)
          Padding(
            padding: const EdgeInsets.only(left: 4),
            child: Align(
              alignment: Alignment.centerLeft,
              child: _link('Search again', _files.retrySearch, _p.accent, 12),
            ),
          ),
      ]);
    }
    final projects = _files.searchedProjects.length;
    final capNote = _note(
      'Showing first $searchCap results · refine your search',
      color: _p.yellow,
    );
    final count = '$total ${total == 1 ? 'result' : 'results'}';
    return _list([
      if (_files.searching)
        _status(
          _busy(
            _files.loose || _files.oneProject
                ? 'Searching…'
                : 'Searching $projects '
                      '${projects == 1 ? 'project' : 'projects'}…',
            size: widget.phone ? 13 : 12,
          ),
          _link(
            'Stop',
            () async => _files.stopSearch(),
            _p.muted,
            widget.phone ? 13 : 12,
          ),
        )
      else if (stopped) ...[
        _status(
          _note(
            '$count so far · stopped',
            color: _p.muted,
            size: widget.phone ? 12 : 11,
          ),
          _link(
            'Search again',
            _files.retrySearch,
            _p.accent,
            widget.phone ? 12 : 11,
          ),
        ),
        if (_files.capped) capNote,
      ] else if (_files.capped)
        capNote
      else
        _note(
          '$count'
          '${_files.loose || _files.oneProject ? '' : ' in ${groups.length} '
                    '${groups.length == 1 ? 'project' : 'projects'}'}',
        ),
      for (final group in groups) ...[
        SidebarRow(
          key: ValueKey(group.project.id),
          touch: widget.phone,
          label: group.project.name,
          chevron: _files.isFolded(group.project.id)
              ? SidebarChevron.closed
              : SidebarChevron.open,
          badge: '${group.total}',
          bold: true,
          logName: 'Fold results',
          onTap: () => _files.fold(group.project.id),
        ),
        if (!_files.isFolded(group.project.id))
          for (final hit in group.hits) _hit(hit, group.project.id),
      ],
    ]);
  }

  List<Widget> _searchHelp() {
    final chord = defaultTargetPlatform == TargetPlatform.macOS
        ? '⌘⇧F'
        : 'Ctrl+Shift+F';
    final names = [for (final p in _files.searchedProjects) p.name];
    final where = names.length < 2
        ? names.join()
        : '${names.take(names.length - 1).join(', ')} and ${names.last}';
    return [
      // A phone has no keys to press.
      if (!widget.phone) _note('$chord focuses this field from anywhere.'),
      _note('Search runs across $where as you type, ignoring case.'),
    ];
  }

  Widget _hit(SearchHit hit, String projectId) => SidebarRow(
    key: ValueKey('${hit.path}:${hit.line}'),
    touch: widget.phone,
    label: RemotePath.basename(hit.path),
    detail: ':${hit.line}',
    icon: Icons.insert_drive_file_outlined,
    selected:
        _files.selectedHit?.path == hit.path &&
        _files.selectedHit?.line == hit.line,
    subtitle: _marked(hit.preview, _files.searched),
    logName: 'Search result',
    onTap: () {
      appLog.add('action files open');
      setState(() => _files.selectedHit = hit);
      unawaited(_files.reveal(hit.path, projectId));
      widget.onOpenFile(hit.path, line: hit.line, highlight: _files.searched);
    },
  );

  /// [line] with every [word] in it marked, whatever its case.
  Widget _marked(String line, String word) {
    final matches = RegExp(RegExp.escape(word), caseSensitive: false);
    // The row is some thirty characters: a match further along is brought
    // into view.
    final first = matches.firstMatch(line)?.start ?? 0;
    if (first > 18) line = '…${line.substring(first - 12)}';
    final spans = <TextSpan>[];
    var at = 0;
    for (final match in matches.allMatches(line)) {
      spans
        ..add(TextSpan(text: line.substring(at, match.start)))
        ..add(
          TextSpan(
            text: match[0],
            style: TextStyle(
              color: _p.accent,
              backgroundColor: _p.selection,
              fontWeight: FontWeight.w700,
            ),
          ),
        );
      at = match.end;
    }
    spans.add(TextSpan(text: line.substring(at)));
    return Text.rich(
      TextSpan(children: spans),
      maxLines: 1,
      softWrap: false,
      overflow: TextOverflow.ellipsis,
      style: TextStyle(
        fontFamily: TermulFonts.mono,
        fontSize: 11,
        color: _p.dim,
      ),
    );
  }

  // --- shared -----------------------------------------------------------

  Widget _list(List<Widget> children) =>
      ListView(padding: EdgeInsets.zero, children: children);

  Widget _busy(String text, {double size = 12}) => Padding(
    padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 6),
    child: Row(
      children: [
        const SidebarSpinner(),
        const SizedBox(width: 7),
        Expanded(
          child: Text(
            text,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: _text(size, color: _p.dim),
          ),
        ),
      ],
    ),
  );

  /// A line about the search, with what can be done about it at its right end.
  Widget _status(Widget line, Widget action) => Row(
    children: [
      Expanded(child: line),
      action,
    ],
  );

  /// A button that reads as its words; a finger's size on a phone.
  Widget _link(
    String label,
    Future<void> Function() onTap,
    Color color,
    double size,
  ) => Semantics(
    container: true,
    button: true,
    child: InkWell(
      borderRadius: BorderRadius.circular(5),
      onTap: () {
        logTap(context, label, 'button');
        unawaited(onTap());
      },
      child: _touch(
        Center(
          widthFactor: 1,
          heightFactor: 1,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 4),
            child: Text(label, style: _text(size, color: color)),
          ),
        ),
      ),
    ),
  );

  Widget _failureCard(FilesFailure failure, Future<void> Function() retry) =>
      Container(
        margin: const EdgeInsets.only(top: 4),
        padding: const EdgeInsets.all(11),
        decoration: BoxDecoration(
          color: _p.surface.withValues(alpha: 0.4),
          borderRadius: BorderRadius.circular(8),
          border: Border.all(color: _p.red),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Icon(Icons.warning_amber_rounded, size: 15, color: _p.red),
                const SizedBox(width: 7),
                Expanded(
                  child: Text(
                    failure.title,
                    style: _text(13, weight: FontWeight.w600),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 6),
            Text(failure.detail, style: _text(11, color: _p.dim)),
            const SizedBox(height: 8),
            _touch(
              TuiButton(
                label: 'Retry',
                logName: 'Retry',
                variant: TuiButtonVariant.secondary,
                onPressed: () => unawaited(retry()),
              ),
            ),
          ],
        ),
      );
}

/// The tree's rows. Where it is scrolled to is kept by the controller, so the
/// sidebar closed or showing another mode comes back to the same place.
class _TreeList extends StatefulWidget {
  const _TreeList({
    super.key,
    required this.files,
    required this.rows,
    required this.rowHeight,
  });

  final FilesModeController files;
  final List<Widget> rows;

  /// Roughly how tall a row is, to find one by its place.
  final double rowHeight;

  @override
  State<_TreeList> createState() => _TreeListState();
}

class _TreeListState extends State<_TreeList> {
  late final ScrollController _scroll = ScrollController(
    initialScrollOffset: widget.files.scroll,
    keepScrollOffset: false,
  )..addListener(() => widget.files.scroll = _scroll.offset);

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  /// Brings the terminal's folder into view, once, when its row first shows.
  void _show() {
    final path = widget.files.unseen;
    if (path == null) return;
    final at = widget.rows.indexWhere((row) => row.key == ValueKey(path));
    if (at < 0) return;
    widget.files.unseen = null;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !_scroll.hasClients) return;
      final view = _scroll.position;
      final top = at * widget.rowHeight;
      if (top >= view.pixels &&
          top + widget.rowHeight <= view.pixels + view.viewportDimension) {
        return;
      }
      _scroll.jumpTo(
        (top - view.viewportDimension / 3).clamp(0.0, view.maxScrollExtent),
      );
    });
  }

  @override
  Widget build(BuildContext context) {
    _show();
    return ListView.builder(
      controller: _scroll,
      padding: EdgeInsets.zero,
      itemCount: widget.rows.length,
      itemBuilder: (context, i) => widget.rows[i],
    );
  }
}
