import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:wordsprout_study/review_clock.dart';

import '../core/core_client.dart';
import '../models/models.dart';
import '../services/platform_service.dart';
import '../state/app_state.dart';
import '../theme/theme.dart';
import '../widgets/card_visual.dart';
import '../widgets/common.dart';
import '../widgets/layout.dart';

class ReviewScreen extends StatefulWidget {
  const ReviewScreen({
    super.key,
    required this.plan,
    required this.profile,
    required this.groupId,
    this.explicitExtra = false,
  });

  final SessionPlan plan;
  final Profile profile;
  final String groupId;
  final bool explicitExtra;

  @override
  State<ReviewScreen> createState() => _ReviewScreenState();
}

class _ReviewScreenState extends State<ReviewScreen> {
  late String _sessionId = widget.plan.sessionId;
  late SessionItem _item = widget.plan.current;
  late int _total = widget.plan.totalStart;
  int _position = 1;
  WordCard? _answer;
  bool _revealed = false;
  bool _submitting = false;
  bool _completed = false;
  bool _finishing = false;
  bool _canUndo = false;
  bool _undoing = false;
  int _positionBeforeSubmit = 1;
  ReviewOutcome? _summary;
  String? _error;
  DateTime? _revealedAt;
  bool _autoPlayed = false;
  bool _allowPop = false;
  AppState? _editingApp;

  CoreClient get _client => AppScope.of(context).client;

  bool get _child => widget.profile.isChild;
  bool get _twoButtons => _child && !widget.profile.settings.extraGrades;

  late final ReviewClock _clock;

  @override
  void initState() {
    super.initState();
    _clock = ReviewClock();
    // Phones should not lock mid-review; Android honours this, macOS ignores it.
    unawaited(PlatformService.setKeepScreenOn(true));
    if (PlatformService.isAndroid) {
      // Immersive review: hide the status bar, keep the system back gesture.
      unawaited(SystemChrome.setEnabledSystemUIMode(
          SystemUiMode.immersiveSticky));
    }
    WidgetsBinding.instance.addPostFrameCallback((_) => _maybeAutoPlay());
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_editingApp == null) {
      _editingApp = AppScope.of(context);
      _editingApp!.beginLocalEditing();
    }
  }

  @override
  void dispose() {
    _clock.dispose();
    _editingApp?.endLocalEditing();
    unawaited(PlatformService.setKeepScreenOn(false));
    if (PlatformService.isAndroid) {
      unawaited(SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge));
    }
    super.dispose();
  }

  /// Pops after letting PopScope's `canPop` update reach the route.
  void _popAfterUnlock() {
    setState(() => _allowPop = true);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) Navigator.of(context).pop();
    });
  }

  Future<void> _maybeAutoPlay() async {
    if (!mounted || !_revealed || _autoPlayed) {
      return;
    }
    final card = _answer;
    if (card == null) {
      return;
    }
    if (!widget.profile.settings.autoPlayAudio) {
      return;
    }
    if (card.audioAbsolutePath == null && !widget.profile.settings.systemTts) {
      return;
    }
    _autoPlayed = true;
    await playCardAudio(
      card,
      allowTts: widget.profile.settings.systemTts,
      showMessage: false,
    );
  }

  Future<void> _reveal() async {
    if (_revealed || _submitting || _completed) {
      return;
    }
    try {
      final item = _client.reveal(_sessionId, _item.itemId);
      _clock.reveal(sameItem: item.itemId == _item.itemId);
      setState(() {
        // A stale item is skipped server-side; follow the item we got back.
        _item = item;
        _answer = item.card;
        _revealed = true;
        _revealedAt = DateTime.now();
        _autoPlayed = false;
        _error = null;
      });
      _maybeAutoPlay();
    } catch (error) {
      setState(() => _error = describeError(error));
    }
  }

  Future<void> _rate(String rating) async {
    if (!_revealed || _submitting || _completed) {
      return;
    }
    _positionBeforeSubmit = _position;
    setState(() {
      _submitting = true;
      _error = null;
    });
    try {
      _clock.suspend();
      final elapsed = _revealedAt == null
          ? null
          : DateTime.now().difference(_revealedAt!).inMilliseconds;
      final outcome = _client.submit(
        _sessionId,
        _item.itemId,
        newUuid(),
        rating,
        explicitExtra: widget.explicitExtra,
        elapsedMs: elapsed,
        recallMs: _clock.recallMs,
        answerMs: _clock.answerMs,
      );
      if (!mounted) {
        return;
      }
      if (outcome.next != null) {
        setState(() {
          _item = outcome.next!;
          _answer = null;
          _revealed = false;
          _revealedAt = null;
          _clock.prompt();
          _autoPlayed = false;
          if (_position < _total) {
            _position += 1;
          }
          _submitting = false;
          _canUndo = true;
        });
      } else {
        setState(() {
          _summary = outcome;
          _completed = true;
          _submitting = false;
          _canUndo = true;
        });
      }
    } catch (error) {
      if (!mounted) {
        return;
      }
      final coreError = error is CoreException ? error : null;
      if (coreError != null &&
          coreError.isLimitExceeded &&
          !widget.explicitExtra) {
        final retry = await _askExtra(coreError);
        if (!mounted) return;
        if (retry) {
          setState(() => _submitting = false);
          await _submitExtra(rating);
          return;
        }
      }
      _clock.resume();
      setState(() {
        _submitting = false;
        _error = describeError(error);
      });
    }
  }

  Future<void> _submitExtra(String rating) async {
    if (!_revealed) {
      return;
    }
    _positionBeforeSubmit = _position;
    setState(() {
      _submitting = true;
      _error = null;
    });
    try {
      _clock.suspend();
      final elapsed = _revealedAt == null
          ? null
          : DateTime.now().difference(_revealedAt!).inMilliseconds;
      final outcome = _client.submit(
        _sessionId,
        _item.itemId,
        newUuid(),
        rating,
        explicitExtra: true,
        elapsedMs: elapsed,
        recallMs: _clock.recallMs,
        answerMs: _clock.answerMs,
      );
      if (!mounted) {
        return;
      }
      setState(() {
        _summary = outcome;
        _completed = outcome.next == null;
        _submitting = false;
        _canUndo = true;
        if (outcome.next != null) {
          _item = outcome.next!;
          _answer = null;
          _revealed = false;
          _revealedAt = null;
          _clock.prompt();
          _completed = false;
        }
      });
    } catch (error) {
      _clock.resume();
      setState(() {
        _submitting = false;
        _error = describeError(error);
      });
    }
  }

  /// Reverts the last saved rating of this batch. The core parks the item back
  /// on its answer side, so the user can rate it again right away.
  Future<void> _undo() async {
    if (!_canUndo || _undoing || _submitting || _finishing) {
      return;
    }
    setState(() {
      _undoing = true;
      _error = null;
    });
    try {
      final outcome = _client.undoLastReview(_sessionId);
      _clock.undo(outcome.log.recallMs);
      if (!mounted) {
        return;
      }
      setState(() {
        _completed = false;
        _summary = null;
        _item = outcome.item;
        _answer = outcome.card;
        _revealed = true;
        _revealedAt = DateTime.now();
        _autoPlayed = false;
        _position = _positionBeforeSubmit;
        _canUndo = false;
        _undoing = false;
        _submitting = false;
      });
      _maybeAutoPlay();
    } on CoreException catch (error) {
      if (!mounted) {
        return;
      }
      setState(() {
        _undoing = false;
        // A rejected undo cannot become valid by trying again in this batch.
        _canUndo = false;
        _error = describeError(error);
      });
    } catch (error) {
      if (!mounted) {
        return;
      }
      setState(() {
        _undoing = false;
        _canUndo = false;
        _error = describeError(error);
      });
    }
  }

  Future<bool> _askExtra(CoreException error) async {
    final result = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('今天的新内容已经学完了'),
        content: Text('${error.message}\n\n要额外再学这一张吗？'),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(false),
            child: const Text('明天继续'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(context).pop(true),
            child: const Text('现在再学一张'),
          ),
        ],
      ),
    );
    return result ?? false;
  }

  Future<void> _exit() async {
    if (_completed) {
      _popAfterUnlock();
      return;
    }
    _clock.suspend();
    final leave = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('现在结束吗？'),
        content: const Text('已经完成的评分会保存，没有评分的这张不会记录。'),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(false),
            child: const Text('继续复习'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(context).pop(true),
            child: const Text('结束'),
          ),
        ],
      ),
    );
    if (!mounted) return;
    if (leave != true) _clock.resume();
    if (leave == true) {
      try {
        _client.abandonSession(_sessionId);
      } catch (_) {}
      _popAfterUnlock();
    }
  }

  Future<void> _againBatch() async {
    setState(() {
      _finishing = true;
      _error = null;
    });
    try {
      final plan = _client.buildSession(widget.profile.id, widget.groupId);
      if (!mounted) {
        return;
      }
      setState(() {
        _sessionId = plan.sessionId;
        _item = plan.current;
        _total = plan.totalStart;
        _position = 1;
        _positionBeforeSubmit = 1;
        _answer = null;
        _revealed = false;
        _completed = false;
        _summary = null;
        _revealedAt = null;
        _clock.prompt();
        _autoPlayed = false;
        _finishing = false;
        _canUndo = false;
        _undoing = false;
      });
    } catch (error) {
      if (mounted) {
        setState(() {
          _finishing = false;
          _error = describeError(error);
        });
      }
    }
  }

  KeyEventResult _onKey(FocusNode node, KeyEvent event) {
    if (event is! KeyDownEvent) {
      return KeyEventResult.ignored;
    }
    final key = event.logicalKey;
    if (key == LogicalKeyboardKey.escape) {
      _exit();
      return KeyEventResult.handled;
    }
    final keyboard = HardwareKeyboard.instance;
    if (_canUndo &&
        key == LogicalKeyboardKey.keyZ &&
        (keyboard.isMetaPressed || keyboard.isControlPressed)) {
      _undo();
      return KeyEventResult.handled;
    }
    if (!_revealed) {
      if (key == LogicalKeyboardKey.space ||
          key == LogicalKeyboardKey.enter ||
          key == LogicalKeyboardKey.numpadEnter) {
        _reveal();
        return KeyEventResult.handled;
      }
      return KeyEventResult.ignored;
    }
    if (key == LogicalKeyboardKey.space || key == LogicalKeyboardKey.enter) {
      return KeyEventResult.ignored;
    }
    if (key == LogicalKeyboardKey.keyR) {
      final card = _answer;
      if (card != null) {
        playCardAudio(
          card,
          allowTts: widget.profile.settings.systemTts,
          context: context,
        );
      }
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.digit1 || key == LogicalKeyboardKey.numpad1) {
      _rate('again');
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.digit2 || key == LogicalKeyboardKey.numpad2) {
      _rate(_twoButtons ? 'good' : 'hard');
      return KeyEventResult.handled;
    }
    if (!_twoButtons &&
        (key == LogicalKeyboardKey.digit3 ||
            key == LogicalKeyboardKey.numpad3)) {
      _rate('good');
      return KeyEventResult.handled;
    }
    if (!_twoButtons &&
        (key == LogicalKeyboardKey.digit4 ||
            key == LogicalKeyboardKey.numpad4)) {
      _rate('easy');
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  @override
  Widget build(BuildContext context) {
    return PopScope(
      canPop: _allowPop || _completed,
      onPopInvokedWithResult: (didPop, result) {
        if (!didPop) {
          _exit();
        }
      },
      child: Scaffold(
      body: Focus(
        autofocus: true,
        onKeyEvent: _onKey,
        child: SafeArea(
          child: Column(
            children: [
              _topBar(context),
              Expanded(
                child: LayoutBuilder(
                  builder: (context, constraints) {
                    // The picture never takes the whole phone screen: the
                    // available height caps it, and the answer face can still
                    // scroll (plan 4.4 replaced the fixed 360 dp square).
                    final imageSize = math.max(
                      120.0,
                      math.min(
                        360.0,
                        math.min(
                          constraints.maxWidth - 48,
                          constraints.maxHeight *
                              (context.isCompact ? 0.42 : 0.5),
                        ),
                      ),
                    );
                    return _completed
                        ? _summaryView(context)
                        : _studyView(context, imageSize);
                  },
                ),
              ),
            ],
          ),
        ),
      ),
      ),
    );
  }

  Widget _topBar(BuildContext context) {
    final back = TextButton.icon(
      onPressed: _finishing ? null : _exit,
      icon: const Icon(Icons.arrow_back_rounded, size: 20),
      label: const Text('休息一下'),
    );
    final undo = _canUndo
        ? TextButton.icon(
            onPressed: _undoing || _submitting || _finishing ? null : _undo,
            icon: _undoing
                ? const SizedBox(
                    width: 16,
                    height: 16,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  )
                : const Icon(Icons.undo_rounded, size: 18),
            label: const Text('撤销上一张'),
          )
        : null;
    final counter = !_completed ? _counterChip() : null;
    if (context.isCompact) {
      // Two short rows: back + progress, then undo. One wider row of three
      // controls would overflow a 360 dp phone at enlarged text.
      return Padding(
        padding: const EdgeInsets.fromLTRB(12, 8, 12, 0),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(children: [back, const Spacer(), if (counter != null) counter]),
            if (undo != null)
              Align(alignment: Alignment.centerRight, child: undo),
          ],
        ),
      );
    }
    return Padding(
      padding: const EdgeInsets.fromLTRB(18, 14, 22, 8),
      child: Row(
        children: [
          back,
          const Spacer(),
          if (undo != null) ...[undo, const SizedBox(width: 8)],
          if (counter != null) counter,
        ],
      ),
    );
  }

  Widget _counterChip() {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 7),
      decoration: BoxDecoration(
        color: Colors.white.withValues(alpha: 0.7),
        borderRadius: BorderRadius.circular(20),
        border: Border.all(color: SproutColors.border),
      ),
      child: Text(
        '$_position / ${_total == 0 ? 1 : _total}',
        style: const TextStyle(
          fontSize: 14,
          fontWeight: FontWeight.w600,
          color: SproutColors.inkSoft,
        ),
      ),
    );
  }

  String _promptLabel(String prompt) {
    switch (prompt) {
      case 'image_to_word':
        return '看图说词';
      case 'meaning_to_word':
        return '读中文，说英文';
      default:
        return '看词回忆含义';
    }
  }

  Widget _studyView(BuildContext context, double imageSize) {
    final card = _revealed ? (_answer ?? _item.card) : _item.card;
    final compact = context.isCompact;
    return Center(
      child: SingleChildScrollView(
        padding: compact
            ? const EdgeInsets.fromLTRB(16, 4, 16, 20)
            : const EdgeInsets.fromLTRB(24, 8, 24, 28),
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 720),
          child: Column(
            children: [
              Text(
                _promptLabel(_item.prompt),
                style: Theme.of(context).textTheme.bodyMedium,
              ),
              const SizedBox(height: 18),
              AnimatedSwitcher(
                duration: widget.profile.settings.reduceMotion
                    ? Duration.zero
                    : const Duration(milliseconds: 200),
                child: _revealed
                    ? _AnswerPanel(
                        key: const ValueKey('answer'),
                        card: card,
                        // Image-first answers follow the actual prompt, not the
                        // profile mode: a child profile can switch direction.
                        child: _item.prompt == 'image_to_word',
                        settings: widget.profile.settings,
                        maxImageSize: imageSize,
                        onPlay: () => playCardAudio(
                          card,
                          allowTts: widget.profile.settings.systemTts,
                          context: context,
                        ),
                      )
                    : _PromptPanel(
                        key: const ValueKey('prompt'),
                        card: card,
                        prompt: _item.prompt,
                        maxImageSize: imageSize,
                      ),
              ),
              const SizedBox(height: 22),
              if (_error != null) ...[
                Container(
                  padding: const EdgeInsets.all(12),
                  decoration: BoxDecoration(
                    color: const Color(0xFFFFEFEA),
                    borderRadius: BorderRadius.circular(12),
                  ),
                  child: Text(
                    _error!,
                    style: const TextStyle(color: SproutColors.danger),
                  ),
                ),
                const SizedBox(height: 14),
              ],
              if (!_revealed)
                SizedBox(
                  width: double.infinity,
                  height: 58,
                  child: FilledButton(
                    onPressed: _reveal,
                    child: const Text('看答案'),
                  ),
                )
              else
                _ratingBar(context),
              const SizedBox(height: 12),
              Text(
                // Phones get touch wording; the keyboard cheat sheet only
                // makes sense on the desktop (plan 4.4).
                compact
                    ? (_revealed ? '点一个按钮评分 · 可以随时休息' : '准备好后，点“看答案”')
                    : (_revealed
                          ? '按 1–${_twoButtons ? 2 : 4} 评分 · R 重听'
                                '${_canUndo ? ' · ⌘Z 撤销上一张' : ''} · Esc 结束'
                          : '空格 / 回车看答案 · Esc 结束'),
                textAlign: TextAlign.center,
                style: Theme.of(context).textTheme.bodyMedium,
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _ratingBar(BuildContext context) {
    final ratings = _twoButtons
        ? const ['again', 'good']
        : const ['again', 'hard', 'good', 'easy'];
    Widget button(String rating) {
      return _RatingButton(
        rating: rating,
        child: _child,
        enabled: !_submitting,
        onTap: () => _rate(rating),
      );
    }

    if (ratings.length == 4 && context.isCompact) {
      // Four adult grades become touch-sized 2x2 buttons on a phone; the
      // two-button child face stays a single row (plan 4.4).
      return Column(
        children: [
          Row(
            children: [
              Expanded(child: button(ratings[0])),
              const SizedBox(width: 10),
              Expanded(child: button(ratings[1])),
            ],
          ),
          const SizedBox(height: 10),
          Row(
            children: [
              Expanded(child: button(ratings[2])),
              const SizedBox(width: 10),
              Expanded(child: button(ratings[3])),
            ],
          ),
          if (_submitting) ...[
            const SizedBox(height: 12),
            const LinearProgressIndicator(minHeight: 2),
          ],
        ],
      );
    }
    return Column(
      children: [
        Row(
          children: [
            for (var i = 0; i < ratings.length; i++) ...[
              if (i > 0) const SizedBox(width: 10),
              Expanded(child: button(ratings[i])),
            ],
          ],
        ),
        if (_submitting) ...[
          const SizedBox(height: 12),
          const LinearProgressIndicator(minHeight: 2),
        ],
      ],
    );
  }

  Widget _summaryView(BuildContext context) {
    final summary = _summary;
    final distinct = summary?.distinctCards ?? 0;
    final bloomed = summary?.bloomedCards ?? 0;
    final compact = context.isCompact;
    return Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 560),
        child: Padding(
          padding: EdgeInsets.all(compact ? 16 : 32),
          child: SoftCard(
            padding: EdgeInsets.all(compact ? 22 : 32),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                const Text('🌼', style: TextStyle(fontSize: 56)),
                const SizedBox(height: 18),
                Text(
                  distinct == 0 ? '这一批结束了' : '这一批和 $distinct 个内容见了面',
                  textAlign: TextAlign.center,
                  style: Theme.of(context).textTheme.headlineMedium,
                ),
                if (bloomed > 0) ...[
                  const SizedBox(height: 8),
                  Text(
                    '$bloomed 个内容开花了',
                    style: Theme.of(context).textTheme.bodyLarge,
                  ),
                ],
                const SizedBox(height: 10),
                Text(
                  '今天见过面的内容，会在合适的时间再出现。',
                  textAlign: TextAlign.center,
                  style: Theme.of(context).textTheme.bodyMedium,
                ),
                const SizedBox(height: 26),
                Row(
                  children: [
                    Expanded(
                      child: OutlinedButton(
                        onPressed: () => Navigator.of(context).pop(),
                        child: const Text('结束'),
                      ),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: FilledButton(
                        onPressed: _finishing ? null : _againBatch,
                        child: const Text('再来一批'),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 4),
                TextButton(
                  // 6.3: finish for now, or go straight to the garden.
                  onPressed: () => Navigator.of(context).pop('garden'),
                  child: const Text('去花园看看'),
                ),
                if (_error != null) ...[
                  const SizedBox(height: 12),
                  Text(
                    _error!,
                    style: const TextStyle(color: SproutColors.danger),
                  ),
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _PromptPanel extends StatelessWidget {
  const _PromptPanel({
    super.key,
    required this.card,
    required this.prompt,
    required this.maxImageSize,
  });

  final WordCard card;
  final String prompt;
  final double maxImageSize;

  @override
  Widget build(BuildContext context) {
    if (prompt == 'image_to_word') {
      return Column(
        children: [
          CardVisual(
            card: card,
            size: math.min(360.0, maxImageSize),
            radius: 28,
            preferThumbnail: false,
          ),
          const SizedBox(height: 22),
          Text('这是什么？', style: Theme.of(context).textTheme.headlineMedium),
        ],
      );
    }
    if (prompt == 'meaning_to_word') {
      return Column(
        children: [
          SoftCard(
            padding: EdgeInsets.symmetric(
              horizontal: context.isCompact ? 20 : 28,
              vertical: context.isCompact ? 30 : 48,
            ),
            child: Text(
              card.meaningZh,
              textAlign: TextAlign.center,
              style: const TextStyle(
                fontSize: 42,
                height: 1.3,
                fontWeight: FontWeight.w600,
                color: SproutColors.ink,
              ),
            ),
          ),
          const SizedBox(height: 18),
          Text(
            '请家长读中文提示，让孩子说出英文。',
            textAlign: TextAlign.center,
            style: Theme.of(context).textTheme.bodyMedium,
          ),
        ],
      );
    }
    return Column(
      children: [
        const SizedBox(height: 55),
        FittedBox(
          fit: BoxFit.scaleDown,
          child: Text(
            card.term,
            style: const TextStyle(
              fontSize: 68,
              fontWeight: FontWeight.w700,
              letterSpacing: -1,
              color: SproutColors.ink,
            ),
          ),
        ),
        const SizedBox(height: 18),
        Text('想想它的意思', style: Theme.of(context).textTheme.bodyLarge),
        const SizedBox(height: 55),
      ],
    );
  }
}

class _AnswerPanel extends StatelessWidget {
  const _AnswerPanel({
    super.key,
    required this.card,
    required this.child,
    required this.settings,
    required this.maxImageSize,
    required this.onPlay,
  });

  final WordCard card;
  final bool child;
  final ProfileSettings settings;
  final double maxImageSize;
  final VoidCallback onPlay;

  @override
  Widget build(BuildContext context) {
    final showImage = card.hasImage;
    final compact = context.isCompact;
    return SoftCard(
      padding: compact
          ? const EdgeInsets.fromLTRB(18, 20, 18, 18)
          : const EdgeInsets.fromLTRB(28, 26, 28, 22),
      child: Column(
        children: [
          if (child && showImage) ...[
            CardVisual(
              card: card,
              size: math.min(220.0, maxImageSize),
              radius: 22,
              preferThumbnail: false,
            ),
            const SizedBox(height: 16),
          ],
          Text(
            card.term,
            textAlign: TextAlign.center,
            style: const TextStyle(
              fontSize: 52,
              fontWeight: FontWeight.w700,
              letterSpacing: -0.8,
              color: SproutColors.ink,
            ),
          ),
          if (card.reading.isNotEmpty) ...[
            const SizedBox(height: 6),
            Text(
              card.reading,
              style: const TextStyle(fontSize: 18, color: SproutColors.inkSoft),
            ),
          ],
          if (card.meaningZh.isNotEmpty) ...[
            const SizedBox(height: 14),
            Text(
              card.meaningZh,
              textAlign: TextAlign.center,
              style: const TextStyle(fontSize: 24, height: 1.4),
            ),
          ],
          if (!child && showImage) ...[
            const SizedBox(height: 18),
            CardVisual(
              card: card,
              size: math.min(170.0, maxImageSize),
              radius: 18,
              preferThumbnail: false,
            ),
          ],
          const SizedBox(height: 10),
          AudioAction(card: card, allowTts: settings.systemTts),
          if (card.example.isNotEmpty) ...[
            const SizedBox(height: 6),
            Text(
              '例句：${card.example}',
              textAlign: TextAlign.center,
              style: Theme.of(context).textTheme.bodyLarge,
            ),
          ],
          if (card.source.isNotEmpty) ...[
            const SizedBox(height: 4),
            Text(
              '来源：${card.source}',
              style: Theme.of(context).textTheme.bodyMedium,
            ),
          ],
        ],
      ),
    );
  }
}

class _RatingButton extends StatelessWidget {
  const _RatingButton({
    required this.rating,
    required this.child,
    required this.enabled,
    required this.onTap,
  });

  final String rating;
  final bool child;
  final bool enabled;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final isAgain = rating == 'again';
    final isEasy = rating == 'easy';
    final isHard = rating == 'hard';
    final background = isAgain
        ? const Color(0xFFFFE7DA)
        : isHard
        ? const Color(0xFFFFF1D6)
        : isEasy
        ? const Color(0xFFE5F2FB)
        : const Color(0xFFE5F3E8);
    // All four labels reach 4.5:1 against their wash background (7.4).
    final foreground = isAgain
        ? const Color(0xFF7A3A22)
        : isHard
        ? const Color(0xFF6E4E12)
        : isEasy
        ? const Color(0xFF2F6284)
        : const Color(0xFF2E6B45);
    return SizedBox(
      height: 64,
      child: Material(
        color: background,
        borderRadius: BorderRadius.circular(18),
        child: InkWell(
          borderRadius: BorderRadius.circular(18),
          onTap: enabled ? onTap : null,
          child: Center(
            child: Text(
              ratingLabel(rating, child: child),
              style: TextStyle(
                color: foreground,
                fontSize: 17,
                fontWeight: FontWeight.w700,
              ),
            ),
          ),
        ),
      ),
    );
  }
}
