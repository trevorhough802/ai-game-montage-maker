import 'package:flutter/material.dart';

import '../../core/ai_service.dart';
import '../app_scope.dart';
import '../glass.dart';
import '../theme.dart';

class _Msg {
  _Msg(this.fromUser, this.text);
  final bool fromUser;
  final String text;
}

/// Chat with the user's AI provider to edit the montage in plain language.
class AiPanel extends StatefulWidget {
  const AiPanel({super.key});

  @override
  State<AiPanel> createState() => _AiPanelState();
}

class _AiPanelState extends State<AiPanel> {
  final _input = TextEditingController();
  final _scroll = ScrollController();
  final _msgs = <_Msg>[];
  bool _thinking = false;
  bool? _signedIn;

  static const _examples = [
    'Make it 45 seconds and put the best play last',
    'Blur the kill feed',
    'Slow down the triple elim to half speed',
    'Only keep multi-kills',
  ];

  @override
  void initState() {
    super.initState();
    AppScope.read(context).ai.isSignedIn.then((v) => mounted ? setState(() => _signedIn = v) : null);
  }

  @override
  void dispose() {
    _input.dispose();
    _scroll.dispose();
    super.dispose();
  }

  void _add(_Msg m) {
    if (!mounted) return;
    setState(() => _msgs.add(m));
    // Keep the newest message in view.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (_scroll.hasClients) {
        _scroll.animateTo(_scroll.position.maxScrollExtent,
            duration: const Duration(milliseconds: 200), curve: Curves.easeOut);
      }
    });
  }

  Future<void> _send([String? text]) async {
    final prompt = (text ?? _input.text).trim();
    if (prompt.isEmpty || _thinking) return;
    _input.clear();
    setState(() => _thinking = true);
    _add(_Msg(true, prompt));
    final state = AppScope.read(context);
    try {
      _add(_Msg(false, await state.askAi(prompt)));
    } catch (e) {
      _add(_Msg(false, 'Something went wrong: $e'));
    } finally {
      if (mounted) setState(() => _thinking = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    if (_signedIn == false) return _SignIn(onDone: () => setState(() => _signedIn = true));
    return Column(children: [
      Expanded(
        child: _msgs.isEmpty
            ? ListView(children: [
                const Text('Tell the editor what you want. Every change can be undone (Ctrl+Z).',
                    style: TextStyle(color: AppColors.textMuted, fontSize: 12)),
                const SizedBox(height: 8),
                for (final ex in _examples)
                  Padding(
                    padding: const EdgeInsets.only(bottom: 6),
                    child: ActionChip(label: Text(ex), onPressed: () => _send(ex)),
                  ),
              ])
            : ListView(controller: _scroll, children: [
                for (final m in _msgs)
                  Align(
                    alignment: m.fromUser ? Alignment.centerRight : Alignment.centerLeft,
                    child: Container(
                      margin: const EdgeInsets.symmetric(vertical: 4),
                      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                      constraints: const BoxConstraints(maxWidth: 280),
                      decoration: BoxDecoration(
                        color: m.fromUser ? AppColors.accent.withValues(alpha: 0.35) : Colors.white.withValues(alpha: 0.08),
                        borderRadius: BorderRadius.circular(14),
                      ),
                      child: SelectableText(m.text),
                    ),
                  ),
                if (_thinking) const Padding(padding: EdgeInsets.all(8), child: LinearProgressIndicator()),
              ]),
      ),
      TextField(
        controller: _input,
        decoration: InputDecoration(
          hintText: 'e.g. "blur my teammates\' names"',
          suffixIcon: IconButton(icon: const Icon(Icons.send), onPressed: _send),
        ),
        onSubmitted: (_) => _send(),
      ),
    ]);
  }
}

class _SignIn extends StatefulWidget {
  const _SignIn({required this.onDone});
  final VoidCallback onDone;

  @override
  State<_SignIn> createState() => _SignInState();
}

class _SignInState extends State<_SignIn> {
  AiProviderKind _kind = AiProviderKind.anthropic;
  final _key = TextEditingController();
  final _model = TextEditingController(text: AiProviderConfig.defaultAnthropicModel);
  final _url = TextEditingController();

  @override
  void dispose() {
    _key.dispose();
    _model.dispose();
    _url.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return ListView(children: [
      const Text('Connect an AI provider to edit with prompts. Your key is stored in the system keychain on this device only.',
          style: TextStyle(color: AppColors.textMuted, fontSize: 12)),
      const SizedBox(height: 10),
      SegmentedButton<AiProviderKind>(
        showSelectedIcon: false,
        segments: const [
          ButtonSegment(value: AiProviderKind.anthropic, label: Text('Claude')),
          ButtonSegment(value: AiProviderKind.openAiCompatible, label: Text('OpenAI-compatible')),
        ],
        selected: {_kind},
        onSelectionChanged: (s) => setState(() {
          _kind = s.first;
          _model.text = _kind == AiProviderKind.anthropic ? AiProviderConfig.defaultAnthropicModel : '';
        }),
      ),
      const SizedBox(height: 10),
      TextField(controller: _key, obscureText: true, decoration: const InputDecoration(labelText: 'API key')),
      const SizedBox(height: 8),
      TextField(controller: _model, decoration: const InputDecoration(labelText: 'Model')),
      if (_kind == AiProviderKind.openAiCompatible) ...[
        const SizedBox(height: 8),
        TextField(
          controller: _url,
          decoration: const InputDecoration(labelText: 'Base URL (blank = OpenAI)', hintText: 'http://localhost:11434/v1'),
        ),
      ],
      const SizedBox(height: 12),
      GlassButton(
        label: 'Connect',
        primary: true,
        icon: Icons.link,
        onPressed: () async {
          if (_key.text.trim().isEmpty || _model.text.trim().isEmpty) return;
          await AppScope.read(context).ai.signIn(
                AiProviderConfig(kind: _kind, model: _model.text.trim(), baseUrl: _url.text.trim()),
                _key.text,
              );
          if (mounted) widget.onDone();
        },
      ),
    ]);
  }
}
