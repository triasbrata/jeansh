import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../agent/agent_sign_in.dart';
import '../../agent/workspace.dart';
import '../terminal_page.dart' show openUrl;
import '../toast.dart';
import '../tui.dart';

/// A sign-in while it runs: the address the CLI gives, to open or copy, what it
/// says, and the field its code goes back through.
class SignInFlow extends StatefulWidget {
  const SignInFlow({
    super.key,
    required this.signIn,
    this.backend = AgentBackend.defaultId,
  });

  final AgentSignIn signIn;
  final String backend;

  @override
  State<SignInFlow> createState() => _SignInFlowState();
}

class _SignInFlowState extends State<SignInFlow> {
  final _code = TextEditingController();

  @override
  void dispose() {
    _code.dispose();
    super.dispose();
  }

  void _send() {
    // Gone from the field once it has gone: it is never shown again.
    if (widget.signIn.send(_code.text)) _code.clear();
  }

  @override
  Widget build(BuildContext context) {
    final signIn = widget.signIn;
    final url = signIn.url;
    final isAgy = widget.backend == AgentBackend.agy;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (url == null)
          Row(
            children: [
              const TuiSpinner(size: 12),
              const SizedBox(width: 8),
              Flexible(
                child: TuiText(
                  isAgy ? 'Starting agy login…' : 'Starting claude auth login…',
                  tone: TuiTextTone.muted,
                ),
              ),
            ],
          )
        else ...[
          const TuiText(
            'Open this address and sign in. If the page gives a code, paste it '
            'here.',
            tone: TuiTextTone.muted,
            size: 12,
          ),
          const SizedBox(height: 6),
          TuiText(
            '$url',
            size: 11,
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            key: const ValueKey('sign-in-url'),
          ),
          const SizedBox(height: 8),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              TuiButton(
                label: 'Open link',
                logName: 'Agent sign in open link',
                onPressed: () => openUrl(context, url),
              ),
              TuiButton(
                label: 'Copy link',
                variant: TuiButtonVariant.secondary,
                logName: 'Agent sign in copy link',
                onPressed: () {
                  unawaited(Clipboard.setData(ClipboardData(text: '$url')));
                  showToast(context, 'Link copied');
                },
              ),
            ],
          ),
        ],
        if (signIn.said.isNotEmpty) ...[
          const SizedBox(height: 8),
          TuiText(
            signIn.said,
            tone: TuiTextTone.dim,
            size: 11,
            key: const ValueKey('sign-in-said'),
          ),
        ],
        const SizedBox(height: 8),
        TuiField(
          label: 'Code from the browser',
          controller: _code,
          obscure: true,
          autocorrect: false,
          enableSuggestions: false,
          enableIMEPersonalizedLearning: false,
          hint: isAgy
              ? 'Paste it here; it goes to agy only'
              : 'Paste it here; it goes to claude only',
          onSubmitted: (_) => _send(),
        ),
        const SizedBox(height: 6),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            TuiButton(
              label: 'Send code',
              logName: 'Agent sign in send code',
              onPressed: _send,
            ),
            TuiButton(
              label: 'Cancel',
              variant: TuiButtonVariant.secondary,
              logName: 'Agent sign in cancel',
              onPressed: signIn.cancel,
            ),
          ],
        ),
      ],
    );
  }
}
