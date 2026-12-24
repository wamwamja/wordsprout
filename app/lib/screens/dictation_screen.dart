import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../core/core_client.dart';
import '../models/models.dart';
import '../services/platform_service.dart';
import '../state/app_state.dart';
import '../theme/theme.dart';
import '../widgets/card_visual.dart';
import '../widgets/common.dart';
import '../widgets/layout.dart';

class DictationScreen extends StatefulWidget {
  const DictationScreen({
    super.key,
    required this.profile,
    required this.groupId,
    required this.groupName,
    required this.initialPlan,
  });

  final Profile profile;
  final String groupId;
  final String groupName;
  final DictationPlan initialPlan;

  @override
  State<DictationScreen> createState() => _DictationScreenState();
}

class _DictationAttempt {
  const _DictationAttempt({
    required this.card,
    required this.answer,
    required this.correct,
  });

  final WordCard card;
  final String answer;
  final bool correct;
}

class _DictationScreenState extends State<DictationScreen> {
  final _controller = TextEditingController();
  final _focus = FocusNode();
  final List<_DictationAttempt> _attempts = [];

  late List<WordCard> _cards = widget.initialPlan.cards;
  int _index = 0;
  bool _answered = false;
  bool _correct = false;
  String _answer = '';
  bool _completed = false;
  bool _loading = false;
  String? _error;
  bool _allowPop = false;

  CoreClient get _client => AppScope.of(context).client;
  WordCard get _card => _cards[_index];
  int get _correctCount => _attempts.where((attempt) => attempt.correct).length;

  @override
  void initState() {
    super.initState();
    if (PlatformService.isAndroid) {
      unawaited(SystemChrome.setEnabledSystemUIMode(
          SystemUiMode.immersiveSticky));
      unawaited(PlatformService.setKeepScreenOn(true));
    }
    WidgetsBinding.instance.addPostFrameCallback((_) => _playCurrent());
  }

  @override
  void dispose() {
    if (PlatformService.isAndroid) {
      unawaited(SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge));
      unawaited(PlatformService.setKeepScreenOn(false));
    }
    _controller.dispose();
    _focus.dispose();
    super.dispose();
  }

  void _popAfterUnlock() {
    setState(() => _allowPop = true);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) Navigator.of(context).pop();
    });
  }

  Future<void> _playCurrent() async {
    if (!mounted || _completed || _cards.isEmpty) {
      return;
    }
    await playCardAudio(
      _card,
      allowTts: widget.profile.settings.systemTts,
      showMessage: false,
    );
  }

  void _submit() {
    if (_answered || _completed || _loading) {
      return;
    }
    final answer = _controller.text.trim();
    if (answer.isEmpty) {
      setState(() => _error = '先写下你听到的单词');
      _focus.requestFocus();
      return;
    }
    final correct = dictationAnswerMatches(_card.term, answer);
    FocusScope.of(context).unfocus();
    setState(() {
      _answered = true;
      _correct = correct;
      _answer = answer;
      _error = null;
      _attempts.add(
        _DictationAttempt(card: _card, answer: answer, correct: correct),
      );
    });
  }

  void _next() {
    if (!_answered) {
      return;
    }
    if (_index >= _cards.length - 1) {
      setState(() => _completed = true);
      return;
    }
    setState(() {
      _index += 1;
      _answered = false;
      _correct = false;
      _answer = '';
      _controller.clear();
      _error = null;
    });
    _focus.requestFocus();
    _playCurrent();
  }

  Future<void> _restart() async {
    if (_loading) {
      return;
    }
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final plan = _client.dictation(
        widget.profile.id,
        widget.groupId,
        _cards.length,
      );
      if (!mounted) {
        return;
      }
      if (plan.cards.isEmpty) {
        setState(() {
          _loading = false;
          _error = '现在没有可以听写的卡了。';
        });
        return;
      }
      setState(() {
        _cards = plan.cards;
        _index = 0;
        _attempts.clear();
        _answered = false;
        _correct = false;
        _answer = '';
        _completed = false;
        _loading = false;
        _controller.clear();
      });
      _focus.requestFocus();
      _playCurrent();
    } catch (error) {
      if (mounted) {
        setState(() {
          _loading = false;
          _error = describeError(error);
        });
      }
    }
  }

  Future<void> _exit() async {
    if (_completed || _attempts.isEmpty) {
      _popAfterUnlock();
      return;
    }
    final leave = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('结束这一轮听写？'),
        content: const Text('听写只用来练习拼写，不会改变卡片的复习进度、到期时间和新卡额度。'),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(false),
            child: const Text('继续听写'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(context).pop(true),
            child: const Text('结束'),
          ),
        ],
      ),
    );
    if (leave == true && mounted) {
      _popAfterUnlock();
    }
  }

  @override
  Widget build(BuildContext context) {
    if (_cards.isEmpty) {
      return Scaffold(
        appBar: AppBar(title: const Text('听写')),
        body: const Center(child: Text('这一轮没有可以听写的卡。')),
      );
    }
    return PopScope(
      canPop: _allowPop || _completed,
      onPopInvokedWithResult: (didPop, result) {
        if (!didPop) {
          _exit();
        }
      },
      child: Scaffold(
      appBar: AppBar(
        leading: IconButton(
          onPressed: _exit,
          icon: const Icon(Icons.arrow_back_rounded),
          tooltip: '结束听写',
        ),
        title: Text(
          '听写 · ${widget.groupName}',
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
        ),
        actions: [
          if (!_completed)
            Padding(
              padding: const EdgeInsets.only(right: 16),
              child: Center(
                child: Text(
                  '${_index + 1} / ${_cards.length}',
                  style: const TextStyle(
                    fontSize: 14,
                    fontWeight: FontWeight.w600,
                    color: SproutColors.inkSoft,
                  ),
                ),
              ),
            ),
        ],
      ),
      body: SafeArea(
        child: Center(
          child: SingleChildScrollView(
            padding: context.isCompact
                ? const EdgeInsets.fromLTRB(16, 8, 16, 24)
                : const EdgeInsets.fromLTRB(24, 12, 24, 32),
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 620),
              child: _completed ? _summaryView(context) : _roundView(context),
            ),
          ),
        ),
      ),
      ),
    );
  }

  Widget _roundView(BuildContext context) {
    final compact = context.isCompact;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(
          '听发音，写出这个单词',
          style: Theme.of(context).textTheme.bodyMedium,
          textAlign: TextAlign.center,
        ),
        const SizedBox(height: 18),
        SoftCard(
          padding: EdgeInsets.symmetric(
            horizontal: compact ? 18 : 24,
            vertical: compact ? 26 : 34,
          ),
          child: Column(
            children: [
              Container(
                width: 96,
                height: 96,
                decoration: const BoxDecoration(
                  color: SproutColors.leafWash,
                  shape: BoxShape.circle,
                ),
                child: IconButton(
                  onPressed: _answered ? null : _playCurrent,
                  iconSize: 44,
                  color: SproutColors.leafDark,
                  tooltip: '再听一次',
                  icon: const Icon(Icons.volume_up_rounded),
                ),
              ),
              const SizedBox(height: 14),
              Text('点喇叭可以重听', style: Theme.of(context).textTheme.bodyMedium),
            ],
          ),
        ),
        const SizedBox(height: 18),
        TextField(
          contextMenuBuilder: sproutTextSelectionMenu,
          controller: _controller,
          focusNode: _focus,
          autofocus: true,
          enabled: !_answered && !_loading,
          textAlign: TextAlign.center,
          textInputAction: TextInputAction.done,
          autocorrect: false,
          enableSuggestions: false,
          onSubmitted: (_) => _submit(),
          style: const TextStyle(
            fontSize: 28,
            fontWeight: FontWeight.w700,
            letterSpacing: 0.5,
          ),
          decoration: const InputDecoration(
            hintText: '写下你听到的单词',
            hintStyle: TextStyle(
              fontSize: 18,
              fontWeight: FontWeight.w400,
              letterSpacing: 0,
            ),
          ),
        ),
        if (_error != null) ...[
          const SizedBox(height: 12),
          Text(
            _error!,
            textAlign: TextAlign.center,
            style: const TextStyle(color: SproutColors.danger),
          ),
        ],
        const SizedBox(height: 18),
        if (!_answered)
          SizedBox(
            height: 54,
            child: FilledButton(
              onPressed: _loading ? null : _submit,
              child: const Text('提交'),
            ),
          )
        else
          _answerResult(context),
      ],
    );
  }

  Widget _answerResult(BuildContext context) {
    final correct = _correct;
    final last = _index >= _cards.length - 1;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Container(
          padding: const EdgeInsets.fromLTRB(18, 16, 18, 18),
          decoration: BoxDecoration(
            color: correct ? SproutColors.leafWash : const Color(0xFFFFEFEA),
            borderRadius: BorderRadius.circular(18),
            border: Border.all(
              color: correct
                  ? SproutColors.leaf.withValues(alpha: 0.28)
                  : SproutColors.coral.withValues(alpha: 0.28),
            ),
          ),
          child: Column(
            children: [
              Row(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  Icon(
                    correct ? Icons.check_circle_rounded : Icons.cancel_rounded,
                    color: correct ? SproutColors.leaf : SproutColors.coral,
                  ),
                  const SizedBox(width: 8),
                  Text(
                    correct ? '答对了' : '写错了',
                    style: TextStyle(
                      fontSize: 16,
                      fontWeight: FontWeight.w700,
                      color: correct
                          ? SproutColors.leafDark
                          : SproutColors.coral,
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 12),
              FittedBox(
                fit: BoxFit.scaleDown,
                child: Text(
                  _card.term,
                  textAlign: TextAlign.center,
                  style: const TextStyle(
                    fontSize: 36,
                    fontWeight: FontWeight.w700,
                    color: SproutColors.ink,
                    letterSpacing: -0.5,
                  ),
                ),
              ),
              if (_card.reading.isNotEmpty) ...[
                const SizedBox(height: 4),
                Text(
                  _card.reading,
                  style: const TextStyle(color: SproutColors.inkSoft),
                ),
              ],
              if (!correct) ...[
                const SizedBox(height: 8),
                Text(
                  '你写的是「$_answer」',
                  textAlign: TextAlign.center,
                  style: Theme.of(context).textTheme.bodyMedium,
                ),
              ],
            ],
          ),
        ),
        const SizedBox(height: 18),
        SizedBox(
          height: 54,
          child: FilledButton(
            onPressed: _next,
            child: Text(last ? '查看结果' : '下一个'),
          ),
        ),
      ],
    );
  }

  Widget _summaryView(BuildContext context) {
    final wrong = _attempts.where((attempt) => !attempt.correct).toList();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        SoftCard(
          padding: const EdgeInsets.fromLTRB(28, 30, 28, 26),
          child: Column(
            children: [
              const Text('🎧', style: TextStyle(fontSize: 48)),
              const SizedBox(height: 12),
              Text(
                '这一轮听写完成',
                style: Theme.of(context).textTheme.headlineMedium,
              ),
              const SizedBox(height: 10),
              Text(
                '答对 $_correctCount / ${_attempts.length} 个',
                style: const TextStyle(
                  fontSize: 24,
                  fontWeight: FontWeight.w700,
                  color: SproutColors.leafDark,
                ),
              ),
              const SizedBox(height: 6),
              const Text(
                '听写不会改变复习进度、到期时间或新卡额度。',
                textAlign: TextAlign.center,
                style: TextStyle(color: SproutColors.inkSoft, fontSize: 13),
              ),
              if (wrong.isNotEmpty) ...[
                const SizedBox(height: 20),
                const Divider(),
                const SizedBox(height: 10),
                Align(
                  alignment: Alignment.centerLeft,
                  child: Text(
                    '写错的词',
                    style: Theme.of(context).textTheme.titleMedium,
                  ),
                ),
                const SizedBox(height: 8),
                for (final attempt in wrong)
                  Padding(
                    padding: const EdgeInsets.symmetric(vertical: 4),
                    child: Row(
                      children: [
                        Expanded(
                          child: Text(
                            attempt.card.term,
                            style: const TextStyle(
                              fontSize: 18,
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                        ),
                        Flexible(
                          child: Text(
                            '你写的是「${attempt.answer}」',
                            textAlign: TextAlign.right,
                            style: Theme.of(context).textTheme.bodyMedium,
                          ),
                        ),
                      ],
                    ),
                  ),
              ],
            ],
          ),
        ),
        if (_error != null) ...[
          const SizedBox(height: 12),
          Text(
            _error!,
            textAlign: TextAlign.center,
            style: const TextStyle(color: SproutColors.danger),
          ),
        ],
        const SizedBox(height: 18),
        Row(
          children: [
            Expanded(
              child: OutlinedButton(
                onPressed: _loading ? null : () => Navigator.of(context).pop(),
                child: const Text('结束'),
              ),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: FilledButton(
                onPressed: _loading ? null : _restart,
                child: _loading
                    ? const SizedBox(
                        width: 18,
                        height: 18,
                        child: CircularProgressIndicator(
                          strokeWidth: 2,
                          color: Colors.white,
                        ),
                      )
                    : const Text('再来一轮'),
              ),
            ),
          ],
        ),
      ],
    );
  }
}
