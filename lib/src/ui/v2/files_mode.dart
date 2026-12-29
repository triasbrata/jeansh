import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart' show defaultTargetPlatform;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../agent/workspace.dart';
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
import '../termul/termul_palette.dart';
import '../termul/termul_theme.dart';
import '../toast.dart';
import 'agent_tab.dart' show SectionFolds;
import 'files_actions.dart';
import 'files_controller.dart';
import 'menu_sheet.dart';
import 'files_rows.dart';
import 'sidebar_row.dart';

export 'files_controller.dart';

/// The sidebar's Files mode: one tree for the workspace on the host, a root
/// for each project (with one project, what it holds), a filter on the file
/// names and a content search, both through every project.
///
/// It draws no padding of its own at the sides: the sidebar gives its mode
/// body that. The controller holds all of its state, so it may be built and
/// thrown away as the sidebar's mode changes.
class FilesMode extends StatefulWidget {
  const FilesMode({
    super.key,
    required this.controller,
    required this.onOpenFile,
    this.colourOf,
    this.activePath,
    this.onSelectProject,
    this.onSelectAll,
    this.onOpenTerminal,
    this.onTypePath,
    this.onOpenHtml,
    this.onRemoved,
    this.onRenamed,
    this.onSaveRoot,
    this.onRefresh,
    this.phone = false,
    this.onPanel,
    this.below,
  });

  final FilesModeController controller;

  /// Opens a file in the main area: at a line, with a word marked there, for
  /// a search result.
  final void Function(String path, {int? line, String? highlight}) onOpenFile;

  /// The file the main area shows, whose row is drawn selected.
  final String? activePath;

  /// A project picked from the header's menu.
  final void Function(String projectId)? onSelectProject;

  /// All projects picked from the header's menu.
  final VoidCallback? onSelectAll;

  /// Opens a terminal in [folder]; null leaves Open in terminal out.
  final void Function(String folder)? onOpenTerminal;

  /// Puts a path at a shell's prompt; null leaves Type path out.
  final void Function(String path)? onTypePath;

  /// The colour a project's folder icons wear, its row's and every folder's
  /// under it, by its id.
  final Color? Function(String project)? colourOf;

  /// Shows an HTML file in a web tab; null where there are none.
  final void Function(String path)? onOpenHtml;

  /// [path] is gone from the host: whatever shows it, or a file under it,
  /// closes.
  final void Function(String path)? onRemoved;

  /// [from] is now [to], a file or a folder.
  final void Function(String from, String to)? onRenamed;

  /// Writes the tree's folder into the saved host; null leaves Save root out.
  final Future<void> Function(String root)? onSaveRoot;

  /// Run with a Refresh: a followed terminal's folder is read again too.
  final VoidCallback? onRefresh;

  /// The phone's layout: the body of a whole screen, rows and buttons sized
  /// for a finger, and a sheet from the bottom for each menu and question.
  final bool phone;

  /// Opens the terminal's own file drawer; null leaves the button out.
  final VoidCallback? onPanel;

  /// What stands under the tree, such as the files an agent used: at the
  /// bottom, or right under the head while the tree is folded. Its header
  /// stays in view. It takes at most [_belowShare] of the height under an open
  /// tree, with a hairline between, and all there is left under a folded one.
  final Widget? below;

  static const _belowShare = 0.4;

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
      if (mounted) unawaited(_files.open());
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
    if (oldWidget.controller == widget.controller) return;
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

  /// Whether each project has a root row. The header names the workspace over
  /// them, and one project alone, so neither is said again in the tree.
  bool get _many => _files.shown.length > 1;

  /// What the box, the counts and "No files match" say is searched. Null with
  /// no workspace, where the tree is a terminal's folder.
  String? get _scope => _files.loose
      ? null
      : _many
      ? _files.workspaceName
      : _files.project?.name;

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
    child: LayoutBuilder(builder: (context, room) => _column(room.maxHeight)),
  );

  /// The tree or the results as last built while open. Folded, this is handed
  /// back as it is: no row is built, and all the rows held is kept.
  Widget _shown = const SizedBox.shrink();

  Widget _column(double height) {
    // With no project there is no head to open it from.
    final open = !_files.treeShut || _files.project == null;
    if (open && _files.supported) {
      _shown = _files.mode == FilesSearchMode.name ? _tree() : _results();
    }
    // Never less than the section's own header and the gap under it.
    final header =
        (widget.phone ? SidebarRow.touchHeight : SidebarRow.minHeight) + 8;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (!_files.supported)
          Expanded(
            child: Align(
              alignment: Alignment.topLeft,
              child: _note('Files on a Windows host are not supported yet.'),
            ),
          )
        else ...[
          _box(),
          const SizedBox(height: 6),
          _head(),
          // Offstage rather than gone, at no height, so that it opens as it
          // was left.
          Flexible(
            flex: open ? 1 : 0,
            fit: FlexFit.tight,
            child: SizedBox(
              height: open ? null : 0,
              child: Visibility(
                visible: open,
                maintainState: true,
                child: _shown,
              ),
            ),
          ),
        ],
        if (widget.below case final below?) ...[
          if (open)
            const Padding(
              padding: EdgeInsets.fromLTRB(8, 6, 8, 6),
              child: TuiDivider(),
            )
          else
            const SizedBox.shrink(),
          // The same widgets open and folded, so that the section keeps what
          // it was scrolled to.
          Flexible(
            flex: open ? 0 : 1,
            child: ConstrainedBox(
              constraints: BoxConstraints(
                maxHeight: open
                    ? math.max(height * FilesMode._belowShare, header)
                    : double.infinity,
              ),
              child: SectionFolds(shut: _files.shutBelow, child: below),
            ),
          ),
        ],
      ],
    );
  }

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

    final project = _files.project;
    return TuiSearchBox(
      fieldKey: ValueKey(_files.mode),
      controller: text,
      focusNode: _files.focus,
      hint: !names
          ? 'Search in files'
          : project == null
          ? 'Filter files'
          : 'Search in ${_scope ?? _rootName(project)}',
      touch: widget.phone,
      onChanged: (_) {
        _files.openTree();
        typed();
      },
      onSubmitted: names
          ? null
          : (_) {
              _files.openTree();
              unawaited(_files.search());
              _files.focus.requestFocus();
            },
      onClear: () {
        text.clear();
        typed();
      },
      trailing: TuiSegments<FilesSearchMode>(
        segments: const [
          (value: FilesSearchMode.name, label: 'Name'),
          (value: FilesSearchMode.content, label: 'Content'),
        ],
        selected: _files.mode,
        touch: widget.phone,
        onSelect: (mode) {
          _files.setMode(mode);
          _files.focus.requestFocus();
        },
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

  // --- the head ---------------------------------------------------------

  /// What the head calls the folder the tree hangs from: the workspace or its
  /// one project, and the folder's own name where there is no workspace or the
  /// tree was hung elsewhere.
  String _rootName(AgentProject project) {
    if (_scope case final scope? when !_files.moved) return scope;
    final folder = _files.root ?? project.path;
    final said = _files.said(folder);
    final name = RemotePath.basename(folder);
    return name.isEmpty || said == '~' ? said : name;
  }

  /// One row over the tree and over a content search. On a desktop: the
  /// root's name, which opens what concerns that folder, then New file, New
  /// folder and ⋮. A phone keeps its own: the project, the folder and ⋮.
  Widget _head() {
    final project = _files.project;
    if (project == null) return const SizedBox.shrink();
    if (widget.phone) return _phoneHead(project);
    final root = _files.root;
    return Row(
      children: [
        Expanded(
          child: _foldHead(
            _rootName(project),
            Builder(
              builder: (button) => TuiSectionLabel(
                _rootName(project),
                key: const ValueKey('files-root'),
                caps: true,
                tooltip: root == null ? null : _files.said(root),
                logName: 'Folder menu',
                // With no workspace and no folder read there is nothing to
                // offer.
                onTap: _files.loose && root == null
                    ? null
                    : () => unawaited(_folderMenu(button)),
              ),
            ),
          ),
        ),
        if (_files.reading)
          const Padding(padding: EdgeInsets.all(5), child: SidebarSpinner()),
        _tool(
          Icons.note_add_outlined,
          'New file',
          root == null
              ? null
              : _inTree(
                  () => unawaited(_files.startNew(FilesEditKind.newFile, root)),
                ),
        ),
        _tool(
          Icons.create_new_folder_outlined,
          'New folder',
          root == null
              ? null
              : _inTree(
                  () =>
                      unawaited(_files.startNew(FilesEditKind.newFolder, root)),
                ),
        ),
        Builder(
          builder: (button) => _tool(
            Icons.more_vert,
            'Tree actions',
            () => unawaited(_treeMenu(button, project)),
          ),
        ),
      ],
    );
  }

  /// The head's row, as the header of any folding section: the arrow that
  /// folds the tree, then [title].
  Widget _foldHead(String name, Widget title) {
    final open = !_files.treeShut;
    return SidebarRow(
      // Not the root's name: a row of that name is the tree's or Home's.
      label: '',
      title: title,
      chevron: open ? SidebarChevron.open : SidebarChevron.closed,
      onChevron: _files.toggleTree,
      chevronLabel: '${open ? 'Fold' : 'Unfold'} $name',
      logName: 'Files section',
      touch: widget.phone,
    );
  }

  /// One of the desktop head's buttons.
  Widget _tool(IconData icon, String name, VoidCallback? onTap) =>
      TuiIconButton(
        icon: '·',
        data: icon,
        tooltip: name,
        onPressed: onTap == null
            ? null
            : () {
                logTap(context, name, 'button');
                onTap();
              },
      );

  /// The phone's row: the project's name, which switches project; ‹ while the
  /// tree was moved; the folder it hangs from, which opens everything about
  /// that folder; and ⋮, the tree's actions in a sheet.
  Widget _phoneHead(AgentProject project) {
    final style = _text(12, color: _p.dim);
    return Row(
      children: [
        Expanded(
          child: _foldHead(
            _rootName(project),
            Row(
              children: [
                if (!_files.loose)
                  ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 180),
                    child: Semantics(
                      container: true,
                      button: true,
                      child: InkWell(
                        key: const ValueKey('files-picker'),
                        onTap: () => unawaited(_pickProject()),
                        child: _touch(
                          Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Flexible(
                                child: Text(
                                  project.name,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: _text(
                                    13,
                                    color: _p.muted,
                                    weight: FontWeight.w600,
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
                if (_files.canGoBack)
                  _iconButton(
                    Icons.chevron_left,
                    'Back to the previous folder',
                    () => unawaited(_goBack()),
                  ),
                const SizedBox(width: 4),
                Expanded(
                  child: Align(
                    // Alone in the row, the folder is its title.
                    alignment: _files.loose
                        ? Alignment.centerLeft
                        : Alignment.centerRight,
                    child: Semantics(
                      container: true,
                      button: true,
                      child: InkWell(
                        key: const ValueKey('files-path'),
                        onTap: _files.root == null
                            ? null
                            : () => unawaited(_pathMenu()),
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
              ],
            ),
          ),
        ),
        if (widget.onPanel case final panel?)
          _iconButton(Icons.view_sidebar_outlined, 'Open file drawer', panel),
        if (_files.reading)
          const Padding(padding: EdgeInsets.all(5), child: SidebarSpinner()),
        Builder(
          builder: (button) => _iconButton(
            Icons.more_vert,
            'Tree actions',
            _files.root == null
                ? null
                : () => unawaited(_treeMenu(button, project)),
            ink: _p.muted,
          ),
        ),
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

  /// The HTML file last touched, the one ⋮'s Open in browser tab is for.
  String? get _page {
    final at = _files.focused;
    return at != null &&
            isHtmlFile(at) &&
            !(_files.entryAt(at)?.isTraversable ?? false)
        ? at
        : null;
  }

  void _refresh() {
    widget.onRefresh?.call();
    unawaited(_files.refresh());
  }

  /// ⋮: what is done to the tree's folder, and to the tree. A phone has no
  /// row of buttons, so its sheet makes new files and folders too, each row
  /// with its icon.
  Future<void> _treeMenu(BuildContext button, AgentProject project) async {
    final root = _files.root;
    final html = widget.onOpenHtml;
    final page = _page;
    final hidden = showDotfiles.value;
    final phone = widget.phone;
    final entries = <TuiMenuEntry<VoidCallback>>[
      if (phone)
        ..._newEntries(root!, project.id)
      else
        _item(
          null,
          'Upload here…',
          root == null ? () {} : _upload(root, project.id),
          enabled: root != null,
        ),
      if (html != null && page != null)
        _item(
          phone ? Icons.open_in_browser : null,
          'Open in browser tab',
          () => html(page),
        ),
      // Never off: a menu keeps what it opened with, and the controller
      // queues one asked while it reads.
      _item(phone ? Icons.refresh : null, 'Refresh', _refresh),
      _item(
        phone ? Icons.unfold_less : null,
        'Collapse all',
        _files.collapseAll,
      ),
      const TuiMenuDivider(),
      TuiMenuItem(
        value: () => unawaited(showDotfiles.choose(!hidden)),
        label: 'Show hidden files',
        logName: 'Show hidden files',
        leading: phone
            ? Icon(Icons.visibility_outlined, color: _p.muted)
            : null,
        checked: hidden,
      ),
    ];
    if (phone) {
      logTap(context, 'Tree actions', 'button');
      await _menu(Offset.zero, entries, title: project.name);
    } else {
      (await showTuiMenu<VoidCallback>(
        context,
        anchor: button,
        entries: entries,
      ))?.call();
    }
  }

  // --- the tree's folder ----------------------------------------------

  /// Hangs the selected project's tree from [folder]. A folder of [project]'s selects that one first: the header's
  /// path and ‹ are the selected project's. The sidebar stays on All projects,
  /// the only pick that shows another's.
  Future<void> _setRoot(String folder, [String? project]) {
    if (project != null && project != _files.projectId) {
      _files.selectProject(project);
      return _moved((files) => files.hangAt(project, folder));
    }
    return _moved((files) => files.setRoot(folder));
  }

  Future<void> _goBack() => _moved((files) => files.back());

  Future<void> _moved(Future<void> Function(FilesModeController files) move) {
    final files = _files;
    final moving = move(files);
    // The move dropped the results, made against the old folder: the words in
    // the box are searched for from the new one.
    if (files.mode == FilesSearchMode.content) unawaited(files.search());
    return moving;
  }

  /// The folders above the tree's, nearest first, any of which it can hang
  /// from instead, and what else acts on that folder.
  List<TuiMenuEntry<VoidCallback>> _folderEntries(String root) {
    final save = widget.onSaveRoot;
    final above = RemotePath.crumbs(root).reversed.skip(1).toList();
    // An only project has no root row, and a tree taller than the panel no
    // empty space to ask its menu from: what that offers is here too.
    final only = _many || _files.loose ? null : _files.project;
    return [
      for (final crumb in above)
        TuiMenuItem(
          value: () => unawaited(_setRoot(crumb.path)),
          label: _files.said(crumb.path),
          // Never the folder's own name in the log.
          logName: 'Parent folder',
          leading: Icon(Icons.folder_outlined, color: _p.muted),
        ),
      if (above.isNotEmpty) const TuiMenuDivider(),
      if (only != null) ...[
        ..._projectActions(only, root),
        const TuiMenuDivider(),
      ],
      _item(Icons.search, 'Search file contents…', _files.searchContent),
      if (save != null)
        _item(
          Icons.dns_outlined,
          'Save root to host config',
          () => unawaited(
            confirmSaveFileRoot(context, _files.host.name, root, save),
          ),
        ),
    ];
  }

  List<TuiMenuEntry<VoidCallback>> _projectEntries() => [
    TuiMenuHeader('Projects in ${_files.workspaceName}'),
    if (widget.onSelectAll case final all?)
      TuiMenuItem(
        value: all,
        label: 'All projects',
        logName: 'All projects',
        leading: Icon(
          Icons.layers_outlined,
          color: _files.whole ? _p.accent : _p.dim,
        ),
        shortcut: _files.whole ? '✓' : null,
        checked: _files.whole,
      ),
    for (final project in _files.projects)
      TuiMenuItem(
        value: () => _switchProject(project.id),
        label: project.id == _files.defaultProjectId
            ? '${project.name} · default'
            : project.name,
        logName: 'Project',
        leading: Icon(
          Icons.folder_outlined,
          color: _picked(project) ? _p.accent : _p.dim,
        ),
        shortcut: _picked(project) ? '✓' : null,
        checked: _picked(project),
      ),
  ];

  /// Whether [project] is the menu's ticked one: alone on show, or with no
  /// All projects to tick, the selected one.
  bool _picked(AgentProject project) =>
      project.id == _files.project?.id &&
      (!_files.whole || widget.onSelectAll == null);

  void _switchProject(String id) {
    if (!mounted) return;
    _files.selectProject(id);
    widget.onSelectProject?.call(id);
  }

  /// The desktop head's name: back to the folder before, the workspace's
  /// projects, and the folder the tree hangs from.
  Future<void> _folderMenu(BuildContext button) async {
    final root = _files.root;
    (await showTuiMenu<VoidCallback>(
      context,
      anchor: button,
      entries: [
        if (_files.canGoBack) ...[
          _item(
            Icons.chevron_left,
            'Back to the previous folder',
            () => unawaited(_goBack()),
          ),
          const TuiMenuDivider(),
        ],
        if (!_files.loose) ...[
          ..._projectEntries(),
          if (root != null) const TuiMenuDivider(),
        ],
        if (root != null) ...[
          TuiMenuHeader(_files.said(root), caps: false),
          ..._folderEntries(root),
        ],
      ],
    ))?.call();
  }

  Future<void> _pathMenu() async {
    final root = _files.root!;
    logTap(context, 'Folder path', 'menu');
    await _menu(Offset.zero, _folderEntries(root), title: _files.said(root));
  }

  Future<void> _pickProject() async {
    logTap(context, 'Switch project', 'menu');
    await _menu(Offset.zero, _projectEntries());
  }

  Widget _tree() {
    final failure = _files.failure;
    // The connection gone is the whole tree's trouble. A folder that cannot
    // be read is its own root's, said under it.
    if (failure != null && (_files.loose || _files.hostDropped.value)) {
      return _list([_failureCard(failure, _files.retry)]);
    }
    final project = _files.project;
    if (project == null) {
      return _list([_note('This workspace has no project.')]);
    }
    if (_files.loose && !_files.hasTree) {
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
    // Empty space is the selected project's folder.
    return GestureDetector(
      behavior: HitTestBehavior.translucent,
      onSecondaryTapUp: (d) => unawaited(_rootMenu(d.globalPosition)),
      onLongPressStart: (d) => unawaited(_rootMenu(d.globalPosition)),
      child: _files.nameText.text.isNotEmpty ? _filtered(project) : _whole(),
    );
  }

  static const _onlyDotfiles =
      'Only hidden files here. Turn on Show hidden files in ⋮.';

  Widget _whole() {
    return _TreeList(
      // With no workspace a new folder is a new list, read from its top.
      key: ValueKey(_files.loose ? 'tree-${_files.root}' : 'tree'),
      files: _files,
      rows: [for (final project in _files.shown) ..._projectTree(project)],
      rowHeight: widget.phone ? SidebarRow.touchHeight : SidebarRow.treeHeight,
    );
  }

  /// [project]'s root row, and under it what it holds while it is open; what it
  /// holds alone where there is no other.
  List<Widget> _projectTree(AgentProject project) {
    if (!_many) return _contents(project, 0);
    final open = _files.isOpen(project.id);
    return [
      _projectRow(
        project,
        chevron: !open
            ? SidebarChevron.closed
            : _files.isReading(project.id)
            ? SidebarChevron.loading
            : SidebarChevron.open,
        onTap: () => unawaited(_files.toggleProject(project.id)),
      ),
      if (open) ..._contents(project, 1),
    ];
  }

  /// What is under [project]'s root, or why that could not be read.
  List<Widget> _contents(AgentProject project, int depth) {
    final failure = _files.failureOf(project.id);
    if (failure != null) {
      return [
        Padding(
          padding: EdgeInsets.only(left: SidebarRow.treeIndent * depth),
          child: _failureCard(failure, _files.retry),
        ),
      ];
    }
    final rows = _files.rows(dotfiles: showDotfiles.value, id: project.id);
    final root = _files.rootOf(project.id);
    if (rows.isEmpty && root != null && _files.isListed(project.id)) {
      rows.add((
        entry: null,
        depth: 0,
        unreadable: false,
        hidden: !showDotfiles.value && _files.onlyDotfiles(root),
      ));
    }
    return _treeRows(rows, project, depth, filtering: false);
  }

  Widget _projectRow(
    AgentProject project, {
    required SidebarChevron chevron,
    VoidCallback? onTap,
  }) => GestureDetector(
    key: ValueKey('files-project-${project.id}'),
    onSecondaryTapUp: (d) => unawaited(_projectMenu(project, d.globalPosition)),
    onLongPressStart: (d) => unawaited(_projectMenu(project, d.globalPosition)),
    child: SidebarRow(
      touch: widget.phone,
      label: project.name,
      icon: Icons.folder_outlined,
      colour: widget.colourOf?.call(project.id),
      tree: SidebarTree.folder,
      chevron: chevron,
      logName: 'Project folder',
      onTap: onTap,
    ),
  );

  Widget _lines(List<Widget> rows) => ListView.builder(
    padding: EdgeInsets.zero,
    itemCount: rows.length,
    itemBuilder: (context, i) => rows[i],
  );

  /// [project]'s rows, [base] steps in, with the name field and the transfers
  /// where they belong.
  List<Widget> _treeRows(
    List<FilesRow> rows,
    AgentProject project,
    int base, {
    required bool filtering,
  }) {
    final root = _files.rootOf(project.id);
    if (root == null) return const [];
    final edit = _files.editing?.project == project.id ? _files.editing : null;
    // Once for all the folders: there are thousands, and it is one colour.
    final colour = widget.colourOf?.call(project.id);
    final out = <Widget>[];
    // The depth at which "This folder is empty" would now be untrue.
    int? filled;

    void inside(String folder, int depth) {
      final before = out.length;
      if (edit != null &&
          edit.kind != FilesEditKind.rename &&
          edit.folder == folder) {
        out.add(_nameField(edit, depth, colour));
      }
      for (final job in _files.jobs) {
        if (job.upload && job.anchor == folder) out.add(_jobRow(job, depth));
      }
      if (out.length > before) filled = depth;
    }

    void transfers(String path, int depth) {
      for (final job in _files.jobs) {
        if (!job.upload && job.anchor == path) out.add(_jobRow(job, depth));
      }
    }

    // A project's own folder downloads from its root row, just above, or from
    // the top of the tree where it has none.
    transfers(root, math.max(0, base - 1));
    inside(root, base);
    for (final row in rows) {
      final entry = row.entry;
      final depth = base + row.depth;
      if (entry == null) {
        if (row.unreadable || depth != filled) {
          out.add(
            _row(row, project, depth, filtering: filtering, colour: colour),
          );
        }
        continue;
      }
      out.add(
        edit != null && edit.entry?.path == entry.path
            ? _nameField(edit, depth, colour)
            : _row(row, project, depth, filtering: filtering, colour: colour),
      );
      transfers(entry.path, depth);
      if (entry.isTraversable && (filtering || _files.isExpanded(entry.path))) {
        inside(entry.path, depth + 1);
      }
    }
    return out;
  }

  Widget _nameField(FilesEdit edit, int depth, Color? colour) => FilesNameField(
    key: ObjectKey(edit),
    files: _files,
    edit: edit,
    depth: depth,
    colour: colour,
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

  Widget _filtered(AgentProject selected) {
    final needle = _files.nameText.text;
    final scope = _scope ?? _files.shownPath(selected);
    final rows = <Widget>[];
    var count = 0;
    var folders = 0;
    var read = false;
    for (final project in _files.shown) {
      final found = _files.filtered(
        dotfiles: showDotfiles.value,
        id: project.id,
      );
      if (found == null) continue;
      read = true;
      if (found.rows.isEmpty) continue;
      count += found.count;
      folders += found.folders;
      if (_many) rows.add(_projectRow(project, chevron: SidebarChevron.open));
      rows.addAll(
        _treeRows(found.rows, project, _many ? 1 : 0, filtering: true),
      );
    }
    if (count + folders == 0) {
      return _list([
        if (_files.readingFiles)
          _busy('Reading file names…')
        else if (!read)
          _note('The file names could not be read.')
        else
          _note("No files match '$needle' in $scope"),
      ]);
    }
    final said = [
      if (count > 0) '$count ${count == 1 ? 'file' : 'files'}',
      if (folders > 0) '$folders ${folders == 1 ? 'folder' : 'folders'}',
    ].join(' and ');
    final verb = count + folders == 1 ? 'matches' : 'match';
    return _lines([
      ...rows,
      if (_files.readingFiles) _busy('Reading file names…'),
      _note("$said $verb '$needle' in $scope"),
    ]);
  }

  Widget _row(
    FilesRow row,
    AgentProject project,
    int depth, {
    required bool filtering,
    required Color? colour,
  }) {
    final entry = row.entry;
    if (entry == null) {
      return Padding(
        padding: EdgeInsets.only(
          left: SidebarRow.treeIndent * depth + 18,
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
    final git = switch (_files.markOf(project.id, entry.path)) {
      'M' => SidebarGit.modified,
      'A' => SidebarGit.added,
      'D' => SidebarGit.deleted,
      _ => null,
    };
    // Deleted in git and not on the host: a name, with nothing to open.
    final gone =
        git == SidebarGit.deleted && _files.entryAt(entry.path) == null;
    final line = SidebarRow(
      touch: widget.phone,
      label: entry.name,
      depth: depth,
      tree: folder ? SidebarTree.folder : SidebarTree.file,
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
      colour: folder ? colour : null,
      git: git,
      selected: _menuFor != null
          ? entry.path == _menuFor
          : folder
          ? entry.path == _files.followed
          : entry.path == (widget.activePath ?? _files.selected),
      logName: folder ? 'Folder' : 'File',
      // A filtered tree is every match, all open.
      onTap: gone || (folder && filtering)
          ? null
          : () => _openEntry(entry, project),
    );
    void menu(Offset at) =>
        unawaited(gone ? _goneMenu(entry, at) : _entryMenu(entry, project, at));
    return GestureDetector(
      key: ValueKey(entry.path),
      onSecondaryTapUp: (d) => menu(d.globalPosition),
      onLongPressStart: (d) => menu(d.globalPosition),
      child: line,
    );
  }

  TuiMenuItem<VoidCallback> _item(
    IconData? icon,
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
    leading: icon == null
        ? null
        : Icon(icon, color: destructive ? _p.red : _p.muted),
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

  /// What can be made in [folder] of [project].
  List<TuiMenuEntry<VoidCallback>> _newEntries(
    String folder,
    String project,
  ) => [
    _item(
      Icons.insert_drive_file_outlined,
      'New file…',
      _inTree(
        () =>
            unawaited(_files.startNew(FilesEditKind.newFile, folder, project)),
      ),
    ),
    _item(
      Icons.folder_outlined,
      'New folder…',
      _inTree(
        () => unawaited(
          _files.startNew(FilesEditKind.newFolder, folder, project),
        ),
      ),
    ),
    _item(Icons.upload_outlined, 'Upload here…', _upload(folder, project)),
  ];

  /// Picks files and sends them into [folder] of [project].
  VoidCallback _upload(String folder, String project) => _inTree(
    () => unawaited(
      pickAndUpload(
        context,
        _files,
        folder,
        project: project,
        sheet: widget.phone,
      ),
    ),
  );

  /// What is made shows in the tree, so a content search gives way to it: the
  /// name field and a transfer's progress are its rows.
  VoidCallback _inTree(VoidCallback make) => () {
    _files.openTree();
    _files.setMode(FilesSearchMode.name);
    make();
  };

  Future<void> _rootMenu(Offset at) async {
    // One project has no root row to hold its menu.
    if (!_many && !_files.loose) return _projectMenu(_files.project!, at);
    final root = _files.root;
    if (root == null) return;
    await _menu(at, title: _files.said(root), [
      ..._newEntries(root, _files.project!.id),
      ..._shellEntries(root),
    ]);
  }

  /// A project's root row: everything a folder's has but what would rename,
  /// delete or re-root the project.
  Future<void> _projectMenu(AgentProject project, Offset at) async {
    final root = await _files.folderOf(project.id);
    if (root == null || !mounted) return;
    await _menu(at, title: project.name, [
      ..._newEntries(root, project.id),
      const TuiMenuDivider(),
      ..._projectActions(project, root),
    ]);
  }

  /// What a project's menu offers for its folder [root] besides making things
  /// in it.
  List<TuiMenuEntry<VoidCallback>> _projectActions(
    AgentProject project,
    String root,
  ) => [
    ..._folderDownloads(root, project.name, project.id),
    ..._shellEntries(root),
    _copyPath(root),
  ];

  /// A deleted file's: its path is all there is left of it.
  Future<void> _goneMenu(RemoteEntry entry, Offset at) =>
      _menu(at, title: entry.name, [_copyPath(entry.path)]);

  TuiMenuItem<VoidCallback> _copyPath(String path) =>
      _item(Icons.copy_outlined, 'Copy path', () {
        unawaited(Clipboard.setData(ClipboardData(text: path)));
        showToast(context, 'Path copied', type: TuiToastType.success);
      });

  void _download(String path, String name, String project, {bool? zip}) =>
      unawaited(
        runDownload(
          context,
          _files,
          FilesJob(
            upload: false,
            anchor: path,
            name: name,
            zip: zip,
            project: project,
          ),
          sheet: widget.phone,
        ),
      );

  /// A folder's download entries, and the line under them.
  List<TuiMenuEntry<VoidCallback>> _folderDownloads(
    String path,
    String name,
    String project,
  ) {
    final FileBrowser browser;
    try {
      browser = _files.host.browser();
    } on FileBrowserException {
      // Not connected: nothing to download, and the menu still opens.
      return const [];
    }
    final zip = canArchive(browser);
    if (!zip && !desktopDownloads) return const [];
    return [
      if (zip)
        _item(
          Icons.folder_zip_outlined,
          'Download as zip',
          _inTree(() => _download(path, name, project, zip: true)),
        ),
      if (desktopDownloads)
        _item(
          Icons.download_outlined,
          'Download folder',
          _inTree(() => _download(path, name, project, zip: false)),
        ),
      const TuiMenuDivider(),
    ];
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
  Future<void> _entryMenu(
    RemoteEntry entry,
    AgentProject project,
    Offset at,
  ) async {
    final folder = entry.isTraversable;
    // A file, or a link to one.
    final isFile =
        entry.kind == RemoteEntryKind.file ||
        (entry.kind == RemoteEntryKind.symlink &&
            entry.targetIsDirectory == false);
    final html = widget.onOpenHtml;
    _files.focused = entry.path;
    setState(() => _menuFor = entry.path);

    final rename = _item(
      Icons.edit_outlined,
      'Rename…',
      () => _files.startRename(entry, project.id),
    );
    final delete = _item(
      Icons.delete_outline,
      'Delete…',
      () => unawaited(_delete(entry, project.id)),
      // Red in the phone's sheet; the desktop's menu keeps it plain.
      destructive: widget.phone,
    );

    await _menu(at, title: entry.name, [
      if (folder) ...[
        ..._newEntries(entry.path, project.id),
        _item(
          Icons.layers_outlined,
          'Set as root',
          () => unawaited(_setRoot(entry.path, project.id)),
        ),
        const TuiMenuDivider(),
        ..._folderDownloads(entry.path, entry.name, project.id),
        ..._shellEntries(entry.path),
      ] else ...[
        _item(
          Icons.insert_drive_file_outlined,
          'Open',
          () => _openEntry(entry, project),
        ),
        if (isFile)
          _item(
            Icons.download_outlined,
            'Download',
            () => _download(entry.path, entry.name, project.id),
          ),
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
      _copyPath(entry.path),
      const TuiMenuDivider(),
      rename,
      delete,
    ]);
    if (mounted) setState(() => _menuFor = null);
  }

  Future<void> _delete(RemoteEntry entry, String project) async {
    final removed = widget.onRemoved;
    if (await confirmDelete(
      context,
      _files,
      entry,
      project: project,
      sheet: widget.phone,
    )) {
      removed?.call(entry.path);
    }
  }

  void _openEntry(RemoteEntry entry, AgentProject project) {
    _files.focused = entry.path;
    if (entry.isTraversable) {
      unawaited(_files.toggle(entry.path, project.id));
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
                      '${_files.loose
                          ? _files.project!.name
                          : _many
                          ? 'any project of ${_files.workspaceName}'
                          : _files.project!.name}.',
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
    final projects = _files.shown.length;
    final capNote = _note(
      'Showing first $searchCap results · refine your search',
      color: _p.yellow,
    );
    final count = '$total ${total == 1 ? 'result' : 'results'}';
    return _list([
      if (_files.searching)
        _status(
          _busy(
            _files.loose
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
          '${_files.loose ? '' : ' in ${groups.length} '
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
    final names = [for (final p in _files.projects) p.name];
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
