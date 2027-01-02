import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../chat/chat_ask.dart';
import 'settings_page.dart' show chatEnterSends;
import 'tui.dart';

/// A question Claude asked with AskUserQuestion, as a card: each question
/// under its header chip, its options with what each means, a field of the
/// user's own for the answer none of them is, and Send; or, once there is an
/// answer, the answer, as it was given.
///
/// Everything in it was written by Claude, so it is text here and nothing
/// more. [onAnswer] and [onDecline] answer it here, and [hint] says where
/// else a question nobody here can answer is to be answered.
class ChatAskCard extends StatefulWidget {
  const ChatAskCard({
    super.key,
    required this.ask,
    required this.onAnswer,
    required this.onDecline,
    this.hint,
    this.onAnswerAtTerminal,
  });

  final ChatAsk ask;
  final bool Function(ChatAsk ask, Map<String, String> answers) onAnswer;
  final bool Function(ChatAsk ask) onDecline;

  /// Answers a question no process of this chat's own asked, by typing it
  /// into the dialog of the session that did; null where that cannot be.
  /// Its future gives why it did not land, or null once it did.
  final Future<String?> Function(ChatAsk ask, List<AskPick> picks)?
  onAnswerAtTerminal;

  /// Shown instead of the buttons when this chat cannot answer an open
  /// question: where to.
  final String? hint;

  @override
  State<ChatAskCard> createState() => _ChatAskCardState();
}

class _ChatAskCardState extends State<ChatAskCard> {
  late final List<Set<int>> _picked = [
    for (final _ in widget.ask.questions) <int>{},
  ];
  late final List<TextEditingController> _other = [
    for (final _ in widget.ask.questions) TextEditingController(),
  ];

  @override
  void dispose() {
    for (final controller in _other) {
      controller.dispose();
    }
    super.dispose();
  }

  bool get _complete {
    final questions = widget.ask.questions;
    for (var i = 0; i < questions.length; i++) {
      if (_picked[i].isEmpty && _other[i].text.trim().isEmpty) return false;
    }
    return true;
  }

  /// Whether Send would send: every question has an answer and none is being
  /// typed.
  bool get _ready => _complete && !widget.ask.sending;

  /// Enter in a field of one's own, by the composer's rule: ⌘ (Apple) or Ctrl
  /// with it sends; with "Enter sends" on it sends by itself too, and Shift
  /// makes the new line. Otherwise it is a new line.
  KeyEventResult _enterKey(TextEditingController field, KeyEvent event) {
    if (event is KeyUpEvent) return KeyEventResult.ignored;
    if (event.logicalKey != LogicalKeyboardKey.enter &&
        event.logicalKey != LogicalKeyboardKey.numpadEnter) {
      return KeyEventResult.ignored;
    }
    // A word being composed (an IME) is finished by Enter.
    final composing = field.value.composing;
    if (composing.isValid && !composing.isCollapsed) {
      return KeyEventResult.ignored;
    }
    final keys = HardwareKeyboard.instance;
    final chord = switch (defaultTargetPlatform) {
      TargetPlatform.macOS || TargetPlatform.iOS => keys.isMetaPressed,
      _ => keys.isControlPressed,
    };
    if (chord ||
        (chatEnterSends.value &&
            !keys.isShiftPressed &&
            !keys.isControlPressed &&
            !keys.isMetaPressed &&
            !keys.isAltPressed)) {
      if (event is KeyDownEvent && _ready) _send();
      return KeyEventResult.handled;
    }
    _newLine(field);
    return KeyEventResult.handled;
  }

  /// A new line over the selection, typed as the field's own editing is, so
  /// that it scrolls to the caret.
  void _newLine(TextEditingController field) {
    final editable = FocusManager.instance.primaryFocus?.context
        ?.findAncestorStateOfType<EditableTextState>();
    if (editable == null) return;
    final value = field.value;
    final at = value.selection.isValid
        ? value.selection
        : TextSelection.collapsed(offset: value.text.length);
    editable.userUpdateTextEditingValue(
      TextEditingValue(
        text: value.text.replaceRange(at.start, at.end, '\n'),
        selection: TextSelection.collapsed(offset: at.start + 1),
      ),
      SelectionChangedCause.keyboard,
    );
  }

  void _pick(int q, int option, bool on) => setState(() {
    final question = widget.ask.questions[q];
    if (question.multiSelect) {
      on ? _picked[q].add(option) : _picked[q].remove(option);
    } else {
      _picked[q]
        ..clear()
        ..addAll(on ? [option] : const []);
      // One answer: a pick and words of one's own would be two.
      if (on) _other[q].clear();
    }
  });

  /// Whether this card types its answer into the session's own dialog.
  bool get _atTerminal =>
      !widget.ask.answerable &&
      widget.ask.open &&
      widget.onAnswerAtTerminal != null;

  void _send() {
    final questions = widget.ask.questions;
    if (_atTerminal) {
      final picks = <AskPick>[
        for (var i = 0; i < questions.length; i++)
          (options: _picked[i].toList()..sort(), other: _other[i].text),
      ];
      // What comes of it is on the ask, which the chat redraws.
      widget.onAnswerAtTerminal!(widget.ask, picks);
      return;
    }
    final answers = <String, String>{};
    for (var i = 0; i < questions.length; i++) {
      final labels = [
        for (final index in (_picked[i].toList()..sort()))
          questions[i].options[index].label,
      ];
      answers[questions[i].question] = ChatAsk.answerOf(
        questions[i],
        labels,
        _other[i].text,
      );
    }
    widget.onAnswer(widget.ask, answers);
  }

  @override
  Widget build(BuildContext context) {
    final ask = widget.ask;
    final answered = ask.answers;
    final atTerminal = _atTerminal;
    final asking = ask.answerable || atTerminal;
    final sending = ask.sending;
    final failure = ask.failure;
    final ready = _ready;
    final footer = asking || answered != null
        ? null
        : ask.declined
        ? 'Dismissed without an answer.'
        : widget.hint ?? 'Waiting for an answer.';
    return Semantics(
      container: true,
      label: 'Claude asks a question',
      child: TuiAskFrame(
        waiting: asking,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          mainAxisSize: MainAxisSize.min,
          spacing: 10,
          children: [
            Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              spacing: 12,
              children: [
                for (var q = 0; q < ask.questions.length; q++)
                  _question(context, q, answered, asking),
              ],
            ),
            if (atTerminal && _other.any((c) => c.text.contains('\n')))
              const TuiText(
                'Typed into the session’s terminal as one line.',
                tone: TuiTextTone.dim,
                size: 12,
              ),
            if (asking)
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  TuiButton(
                    label: sending ? 'Typing the answer…' : 'Send answers',
                    logName: 'Send answers',
                    focusable: true,
                    onPressed: ready ? _send : null,
                  ),
                  // Dismissing at the session's own dialog is not known.
                  if (!atTerminal)
                    TuiButton(
                      label: 'Dismiss',
                      logName: 'Dismiss',
                      variant: TuiButtonVariant.secondary,
                      focusable: true,
                      onPressed: () => widget.onDecline(ask),
                    ),
                ],
              ),
            if (failure != null)
              Semantics(
                container: true,
                liveRegion: true,
                child: TuiText(failure, tone: TuiTextTone.red, size: 12),
              ),
            if (footer != null)
              // A node of its own: inside the card's, plain text is merged into
              // one label, and what it says would not be found by itself.
              Semantics(
                container: true,
                child: TuiText(footer, tone: TuiTextTone.dim, size: 12),
              ),
          ],
        ),
      ),
    );
  }

  Widget _question(
    BuildContext context,
    int q,
    Map<String, String>? answered,
    bool asking,
  ) {
    final p = TermulThemeData.of(context).palette;
    final question = widget.ask.questions[q];
    final answer = answered?[question.question];
    final hasHeader = question.header.isNotEmpty || question.multiSelect;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      spacing: 6,
      children: [
        Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          spacing: 4,
          children: [
            if (hasHeader)
              Wrap(
                spacing: 8,
                runSpacing: 4,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  if (question.header.isNotEmpty)
                    TuiBadge(label: question.header, tone: TuiTextTone.accent),
                  if (question.multiSelect)
                    const TuiText(
                      'choose any',
                      tone: TuiTextTone.dim,
                      size: 11,
                    ),
                ],
              ),
            SelectableText(
              question.question,
              style: TermulInputs.row(p)
                  .copyWith(fontSize: 14, fontWeight: TermulButtons.weight),
            ),
          ],
        ),
        if (answer != null)
          // What was given, which may be an option's label or the user's own
          // words.
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const TuiText('→ ', tone: TuiTextTone.accent, size: 13),
              Expanded(
                child: SelectableText(answer, style: TuiText.styleOf(context)),
              ),
            ],
          )
        else
          Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            spacing: 4,
            children: [
              for (var o = 0; o < question.options.length; o++)
                _option(context, q, o, asking),
              if (asking)
                Focus(
                  canRequestFocus: false,
                  skipTraversal: true,
                  onKeyEvent: (_, event) => _enterKey(_other[q], event),
                  child: TuiInput(
                    controller: _other[q],
                    // Wraps and grows with the answer, then scrolls.
                    minLines: 1,
                    maxLines: 6,
                    keyboardType: TextInputType.multiline,
                    // The soft keyboard's Enter: a new line, or Send when
                    // Enter is what sends.
                    textInputAction: chatEnterSends.value
                        ? TextInputAction.send
                        : TextInputAction.newline,
                    hint: 'Other…',
                    onSubmitted: (_) {
                      if (_ready) _send();
                    },
                    onChanged: (text) => setState(() {
                      // One answer: words of one's own let go of a pick.
                      if (!question.multiSelect && text.isNotEmpty) {
                        _picked[q].clear();
                      }
                    }),
                  ),
                ),
            ],
          ),
      ],
    );
  }

  Widget _option(BuildContext context, int q, int o, bool asking) {
    final question = widget.ask.questions[q];
    final option = question.options[o];
    final chosen = _picked[q].contains(o);
    final note = option.description.isEmpty ? null : option.description;
    if (!asking) {
      return Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const TuiText('• ', tone: TuiTextTone.dim, size: 13),
          Expanded(
            child: TuiRowWords(
              title: option.label,
              note: note,
              wrap: true,
              below: option.preview == null ? null : _Preview(option.preview!),
            ),
          ),
        ],
      );
    }
    final preview = option.preview != null && chosen
        ? _Preview(option.preview!)
        : null;
    // The button is named by its label and nothing else: Android reads a
    // node's label and hint as one string, so a description given as the
    // hint made "Red" read "Red, A warm colour." to a screen reader and to
    // an e2e driver matching its text. What it means is read as words of
    // its own inside it.
    return question.multiSelect
        ? TuiCheckboxRow(
            value: chosen,
            onChanged: (on) => _pick(q, o, on ?? false),
            label: option.label,
            button: true,
            child: TuiRowWords(
              title: option.label,
              note: note,
              wrap: true,
              separateNote: true,
              below: preview,
            ),
          )
        : TuiRadioRow(
            selected: chosen,
            onSelected: () => _pick(q, o, !chosen),
            label: option.label,
            note: note,
            button: true,
            below: preview,
          );
  }
}

/// An option's preview, as the text it is.
class _Preview extends StatelessWidget {
  const _Preview(this.text);

  final String text;

  @override
  Widget build(BuildContext context) {
    final p = TermulThemeData.of(context).palette;
    return TuiBlock(
      color: p.surface,
      edge: p.border,
      child: SelectableText(
        text,
        style: TuiText.styleOf(context, code: true, size: 12),
      ),
    );
  }
}
