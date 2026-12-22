import 'dart:async';

import 'package:flutter/foundation.dart' show defaultTargetPlatform;
import 'package:flutter/material.dart';

import '../../files/file_browser.dart';
import '../../files/project_search.dart' show searchCap;
import '../../telemetry/app_log.dart';
import '../../telemetry/tap_log.dart';
import '../settings_page.dart' show showDotfiles;
import '../termul/components.dart';
import '../termul/termul_palette.dart';
import '../termul/termul_theme.dart';
import '../toast.dart';
import 'files_controller.dart';
import 'sidebar_row.dart';

export 'files_controller.dart';

/// The sidebar's Files mode: the selected project's tree on the host, a
/// filter on its file names, and a search through every project of the
/// workspace.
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
  });

  final FilesModeController controller;

  /// Opens a file in the main area: at a line, with a word marked there, for
  /// a search result.
  final void Function(String path, {int? line, String? highlight}) onOpenFile;

  /// The file the main area shows, whose row is drawn selected.
  final String? activePath;

  /// A project picked from the header's menu.
  final void Function(String projectId)? onSelectProject;

  @override
  State<FilesMode> createState() => _FilesModeState();
}

class _FilesModeState extends State<FilesMode> {
  FilesModeController get _files => widget.controller;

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

  @override
  Widget build(BuildContext context) => Material(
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
              ] else
                Expanded(child: _results()),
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
      constraints: const BoxConstraints(minHeight: 36),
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
          padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 3),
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

  Widget _iconButton(IconData icon, String name, VoidCallback onTap) => Tooltip(
    message: name,
    child: InkResponse(
      radius: 14,
      onTap: () {
        logTap(context, name, 'button');
        onTap();
      },
      child: Padding(
        padding: const EdgeInsets.all(5),
        child: Icon(icon, size: 14, color: _p.dim),
      ),
    ),
  );

  // --- the tree ---------------------------------------------------------

  /// The project's name, which switches project, its folder, and refresh.
  Widget _header() {
    final project = _files.project;
    if (project == null) return const SizedBox.shrink();
    return Padding(
      padding: const EdgeInsets.only(left: 6),
      child: Row(
        children: [
          ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 110),
            child: Builder(
              builder: (button) => Semantics(
                container: true,
                button: true,
                child: InkWell(
                  onTap: () => unawaited(_pickProject(button)),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Flexible(
                        child: Text(
                          project.name,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: _text(12, weight: FontWeight.w700),
                        ),
                      ),
                      Icon(Icons.keyboard_arrow_down, size: 14, color: _p.dim),
                    ],
                  ),
                ),
              ),
            ),
          ),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              _files.shownPath(project),
              textAlign: TextAlign.right,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: _text(
                10,
                color: _p.dim,
              ).copyWith(fontFamily: TermulFonts.mono),
            ),
          ),
          if (_files.reading)
            const Padding(padding: EdgeInsets.all(5), child: SidebarSpinner())
          else
            _iconButton(
              Icons.refresh,
              'Refresh',
              () => unawaited(_files.refresh()),
            ),
        ],
      ),
    );
  }

  Future<void> _pickProject(BuildContext button) async {
    logTap(context, 'Switch project', 'menu');
    final id = await showTuiMenu<String>(
      context,
      anchor: button,
      entries: [
        for (final project in _files.projects)
          TuiMenuItem(
            value: project.id,
            label: project.name,
            logName: 'Project',
            checked: project.id == _files.project?.id,
          ),
      ],
    );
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
    if (_files.nameText.text.isNotEmpty) return _filtered(project.name);
    final rows = _files.rows(dotfiles: showDotfiles.value);
    if (rows.isEmpty) return _list([_note('This folder is empty')]);
    return ListView.builder(
      padding: EdgeInsets.zero,
      itemCount: rows.length,
      itemBuilder: (context, i) => _row(rows[i], filtering: false),
    );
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
    if (found.count == 0) {
      return _list([_note("No files match '$needle' in $projectName")]);
    }
    final count = found.count == 1
        ? '1 file matches'
        : '${found.count} files match';
    return ListView.builder(
      padding: EdgeInsets.zero,
      itemCount: found.rows.length + 1,
      itemBuilder: (context, i) => i == found.rows.length
          ? _note("$count '$needle' in $projectName")
          : _row(found.rows[i], filtering: true),
    );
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
              : 'This folder is empty',
          style: _text(12, color: row.unreadable ? _p.red : _p.dim),
        ),
      );
    }
    final folder = entry.isTraversable;
    final mark = _files.markOf(entry.path);
    return SidebarRow(
      key: ValueKey(entry.path),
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
      selected: !folder && entry.path == (widget.activePath ?? _files.selected),
      logName: folder ? 'Folder' : 'File',
      // A filtered tree is every match, all open.
      onTap: folder && filtering ? null : () => _openEntry(entry),
    );
  }

  void _openEntry(RemoteEntry entry) {
    if (entry.isTraversable) {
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
    if (!_files.searching && total == 0) {
      return _list([
        Padding(
          padding: const EdgeInsets.fromLTRB(10, 8, 6, 0),
          child: Row(
            children: [
              Icon(Icons.search, size: 15, color: _p.dim),
              const SizedBox(width: 8),
              Text('No results', style: _text(13, weight: FontWeight.w600)),
            ],
          ),
        ),
        Padding(
          padding: const EdgeInsets.only(left: 4),
          child: _note(
            "Nothing matches '${_files.searched}' in any project of "
            '${_files.workspaceName}.',
          ),
        ),
      ]);
    }
    final projects = _files.projects.length;
    return _list([
      if (_files.searching)
        _busy('Searching $projects ${projects == 1 ? 'project' : 'projects'}…')
      else if (_files.capped)
        _note(
          'Showing first $searchCap results · refine your search',
          color: _p.yellow,
        )
      else
        _note(
          '$total ${total == 1 ? 'result' : 'results'} in ${groups.length} '
          '${groups.length == 1 ? 'project' : 'projects'}',
        ),
      for (final group in groups) ...[
        SidebarRow(
          key: ValueKey(group.project.id),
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
          for (final hit in group.hits) _hit(hit),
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
      _note('$chord focuses this field from anywhere.'),
      _note('Search runs across $where as you type, ignoring case.'),
    ];
  }

  Widget _hit(SearchHit hit) => SidebarRow(
    key: ValueKey('${hit.path}:${hit.line}'),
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

  Widget _busy(String text) => Padding(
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
            style: _text(12, color: _p.dim),
          ),
        ),
      ],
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
            TuiButton(
              label: 'Retry',
              logName: 'Retry',
              variant: TuiButtonVariant.ghost,
              onPressed: () => unawaited(retry()),
            ),
          ],
        ),
      );
}
