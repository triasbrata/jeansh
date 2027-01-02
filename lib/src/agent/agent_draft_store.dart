import 'package:flutter/widgets.dart';

import '../chat/claude_chat.dart' show ChatPicture;
import '../ui/agent/agent_composer_extras.dart' show ComposerAttachment;

/// Strict key for an agent composer's unsent draft. Never a list index.
typedef AgentDraftKey = ({String hostId, String workspaceId, String agentId});

/// Strict key for a sub-agent composer's unsent draft. Never a list index.
typedef SubAgentDraftKey = ({
  String hostId,
  String workspaceId,
  String agentId,
  String subAgentId,
});

/// Strict key for a legacy chat page's unsent draft.
typedef ChatDraftKey = ({String hostId, String sessionId});

/// Text and attachments held together as one unit.
typedef DraftPiece = ({String text, List<ComposerAttachment> attached});

/// Unsent contents of an agent's message box: text, selection, attachments,
/// and active prompt-history recall state kept together as one unit.
///
/// Memory-only: [toString] redacts content so drafts cannot leak into logs.
class SavedAgentDraft {
  SavedAgentDraft({
    required this.text,
    required this.selection,
    required List<ComposerAttachment> attached,
    this.recall,
    this.underlyingText,
    this.underlyingSelection,
    List<ComposerAttachment>? underlyingAttached,
    Map<int, DraftPiece>? edited,
  }) : attached = List.unmodifiable(attached),
       underlyingAttached = underlyingAttached == null
           ? null
           : List.unmodifiable(underlyingAttached),
       edited = edited == null
           ? const {}
           : Map.unmodifiable({
               for (final entry in edited.entries)
                 entry.key: (
                   text: entry.value.text,
                   attached: List<ComposerAttachment>.unmodifiable(
                     entry.value.attached,
                   ),
                 ),
             });

  final String text;
  final TextSelection selection;
  final List<ComposerAttachment> attached;

  /// Active prompt-history recall index when the user stepped into history.
  final int? recall;

  /// Underlying draft held aside while a recalled prompt is in the box.
  final String? underlyingText;
  final TextSelection? underlyingSelection;
  final List<ComposerAttachment>? underlyingAttached;

  /// Edits made to recalled prompts during this recall session.
  final Map<int, DraftPiece> edited;

  /// Whether anything meaningful is held (for deciding whether to keep the
  /// entry in memory).
  bool get isEmpty =>
      text.trim().isEmpty &&
      attached.isEmpty &&
      (recall == null ||
          ((underlyingText?.trim().isEmpty ?? true) &&
              (underlyingAttached?.isEmpty ?? true)));

  bool get isNotEmpty => !isEmpty;

  /// Whether this draft represents an unsent message worth warning about
  /// before closing the agent (ignoring failed-only attachment chips).
  bool get hasUnsent {
    bool holds(String words, List<ComposerAttachment> items) =>
        words.trim().isNotEmpty || items.any((a) => a.error == null);
    if (recall == null) return holds(text, attached);
    if (underlyingText != null || underlyingAttached != null) {
      if (holds(underlyingText ?? '', underlyingAttached ?? const [])) {
        return true;
      }
    }
    return holds(text, attached);
  }

  /// Plain text + attachments view for close confirmation and Undo restore.
  DraftPiece toPiece() => (text: text, attached: [...attached]);

  @override
  String toString() => 'SavedAgentDraft(redacted)';
}

/// Unsent contents of a sub-agent's message box.
///
/// Memory-only: [toString] redacts content so drafts cannot leak into logs.
class SavedSubAgentDraft {
  const SavedSubAgentDraft({required this.text, required this.selection});

  final String text;
  final TextSelection selection;

  bool get isEmpty => text.trim().isEmpty;
  bool get isNotEmpty => !isEmpty;

  @override
  String toString() => 'SavedSubAgentDraft(redacted)';
}

/// Unsent contents of a legacy chat page's message box.
///
/// Memory-only: [toString] redacts content so drafts cannot leak into logs.
class SavedChatDraft {
  SavedChatDraft({
    required this.text,
    required this.selection,
    required List<ChatPicture> pictures,
  }) : pictures = List.unmodifiable(pictures);

  final String text;
  final TextSelection selection;
  final List<ChatPicture> pictures;

  bool get isEmpty => text.trim().isEmpty && pictures.isEmpty;
  bool get isNotEmpty => !isEmpty;

  @override
  String toString() => 'SavedChatDraft(redacted)';
}

/// Single in-memory owner of unsent drafts for agents, sub-agents, and chat
/// pages. Owned by the app (or a standalone shell in tests) and handed down
/// through [AgentDraftScope] — never a static map, never written to disk, and
/// never logged.
///
/// All reads and mutations flow through this class so a future encrypted
/// persistence layer (#1520) can plug in behind this owner without changing
/// any composer widget.
class AgentDraftStore {
  final Map<AgentDraftKey, SavedAgentDraft> _agents = {};
  final Map<SubAgentDraftKey, SavedSubAgentDraft> _subAgents = {};
  final Map<ChatDraftKey, SavedChatDraft> _chats = {};
  final Map<AgentDraftKey, List<DraftPiece? Function()>> _liveAgents = {};

  // --- Agent composers -------------------------------------------------------

  SavedAgentDraft? getAgent(AgentDraftKey key) => _agents[key];

  void setAgent(AgentDraftKey key, SavedAgentDraft draft) {
    if (draft.isEmpty) {
      _agents.remove(key);
    } else {
      _agents[key] = draft;
    }
  }

  void removeAgent(AgentDraftKey key) => _agents.remove(key);

  /// Registers a mounted composer reader for [key] so close flows can ask
  /// what is currently unsent in an on-screen box.
  void registerAgentBox(AgentDraftKey key, DraftPiece? Function() reader) {
    (_liveAgents[key] ??= []).add(reader);
  }

  void unregisterAgentBox(AgentDraftKey key, DraftPiece? Function() reader) {
    final list = _liveAgents[key];
    if (list == null) return;
    list.remove(reader);
    if (list.isEmpty) _liveAgents.remove(key);
  }

  /// What is written to the agent and not sent, from its live box if mounted
  /// or its saved draft otherwise; null when nothing is unsent.
  DraftPiece? agentDraftForClose(
    String hostId,
    String workspaceId,
    String agentId,
  ) {
    final key = (hostId: hostId, workspaceId: workspaceId, agentId: agentId);
    for (final reader in _liveAgents[key] ?? const <DraftPiece? Function()>[]) {
      if (reader() case final live?) return live;
    }
    final saved = _agents[key];
    if (saved == null || !saved.hasUnsent) return null;
    if (saved.recall != null &&
        (saved.underlyingText != null || saved.underlyingAttached != null)) {
      final under = saved.underlyingAttached ?? const <ComposerAttachment>[];
      final underText = saved.underlyingText ?? '';
      if (underText.trim().isNotEmpty || under.any((a) => a.error == null)) {
        return (text: underText, attached: [...under]);
      }
    }
    return saved.toPiece();
  }

  /// Whether the agent or any of its sub-agents on [hostId] has unsent words
  /// or valid attachments.
  bool hasUnsentForAgent(String hostId, String workspaceId, String agentId) {
    if (agentDraftForClose(hostId, workspaceId, agentId) != null) return true;
    return _subAgents.entries.any(
      (entry) =>
          entry.key.hostId == hostId &&
          entry.key.workspaceId == workspaceId &&
          entry.key.agentId == agentId &&
          entry.value.isNotEmpty,
    );
  }

  /// Puts [draft] back after an Undo of a close, dropping attachments that
  /// were still uploading (their upload ended with the box that started it).
  void giveBackAgent(AgentDraftKey key, DraftPiece draft) {
    final kept = [
      for (final a in draft.attached)
        if (!a.uploading) a,
    ];
    setAgent(
      key,
      SavedAgentDraft(
        text: draft.text,
        selection: TextSelection.collapsed(offset: draft.text.length),
        attached: kept,
      ),
    );
  }

  // --- Sub-agent composers ---------------------------------------------------

  SavedSubAgentDraft? getSubAgent(SubAgentDraftKey key) => _subAgents[key];

  void setSubAgent(SubAgentDraftKey key, SavedSubAgentDraft draft) {
    if (draft.isEmpty) {
      _subAgents.remove(key);
    } else {
      _subAgents[key] = draft;
    }
  }

  void removeSubAgent(SubAgentDraftKey key) => _subAgents.remove(key);

  // --- Legacy chat page composer ---------------------------------------------

  SavedChatDraft? getChat(ChatDraftKey key) => _chats[key];

  void setChat(ChatDraftKey key, SavedChatDraft draft) {
    if (draft.isEmpty) {
      _chats.remove(key);
    } else {
      _chats[key] = draft;
    }
  }

  void removeChat(ChatDraftKey key) => _chats.remove(key);

  // --- Lifecycle cleanup -----------------------------------------------------

  /// Drops the unsent draft of an agent and all of its sub-agents.
  void dropAgent(String hostId, String workspaceId, String agentId) {
    _agents.remove((
      hostId: hostId,
      workspaceId: workspaceId,
      agentId: agentId,
    ));
    _subAgents.removeWhere(
      (key, _) =>
          key.hostId == hostId &&
          key.workspaceId == workspaceId &&
          key.agentId == agentId,
    );
  }

  /// Drops all unsent drafts belonging to a deleted workspace on [hostId].
  void dropWorkspace(String hostId, String workspaceId) {
    _agents.removeWhere(
      (key, _) => key.hostId == hostId && key.workspaceId == workspaceId,
    );
    _subAgents.removeWhere(
      (key, _) => key.hostId == hostId && key.workspaceId == workspaceId,
    );
  }

  /// Removes every draft from memory.
  void clear() {
    _agents.clear();
    _subAgents.clear();
    _chats.clear();
    _liveAgents.clear();
  }
}

/// Provides the owning [AgentDraftStore] to a widget subtree without making
/// drafts global static state.
class AgentDraftScope extends InheritedWidget {
  const AgentDraftScope({super.key, required this.store, required super.child});

  final AgentDraftStore store;

  static AgentDraftStore? maybeOf(BuildContext context) =>
      context.getInheritedWidgetOfExactType<AgentDraftScope>()?.store;

  @override
  bool updateShouldNotify(AgentDraftScope old) => old.store != store;
}
