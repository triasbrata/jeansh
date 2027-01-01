/// Queued prompts persisted on the host in `outbox.json` while rate-limited
/// (issue #1402), delivered sequentially (FIFO) once the limit resets or when
/// the user triggers "Send now".
library;

/// One queued prompt held in the host-side persistent outbox.
class OutboxItem {
  const OutboxItem({
    required this.id,
    required this.text,
    this.attachments = const [],
    required this.createdAt,
    this.by = '',
  });

  final String id;
  final String text;
  final List<Object?> attachments;
  final DateTime createdAt;
  final String by;

  /// Compact single-line preview for the outbox strip.
  String get preview {
    final trimmed = text.trim();
    if (trimmed.isNotEmpty) {
      return trimmed.replaceAll(RegExp(r'\s+'), ' ');
    }
    if (attachments.isNotEmpty) {
      return attachments.length == 1
          ? '(1 attachment)'
          : '(${attachments.length} attachments)';
    }
    return '(empty)';
  }

  static OutboxItem? parse(Object? raw) {
    if (raw is! Map) return null;
    final id = raw['id'];
    if (id is! String || id.isEmpty) return null;
    final text = raw['text'] is String ? raw['text'] as String : '';
    final atts = raw['attachments'] is List
        ? List<Object?>.unmodifiable(raw['attachments'] as List)
        : const <Object?>[];
    final ms = raw['created_at'];
    final createdAt = ms is int && ms > 0
        ? DateTime.fromMillisecondsSinceEpoch(ms)
        : DateTime.fromMillisecondsSinceEpoch(0);
    final by = raw['by'] is String ? raw['by'] as String : '';
    return OutboxItem(
      id: id,
      text: text,
      attachments: atts,
      createdAt: createdAt,
      by: by,
    );
  }

  static List<OutboxItem> parseList(Object? raw) {
    if (raw is! List) return const [];
    return [for (final item in raw) ?parse(item)];
  }
}
