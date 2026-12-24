import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:wordsprout_study/review_clock.dart';

import '../core/models.dart';
import '../core/review_controller.dart';
import 'material.dart';
import 'study_ui.dart';
import 'records_page.dart';
import '../core/api_client.dart';
import '../core/host_heartbeat.dart';
import 'tv_ui.dart' show TvColors, isTvActivateKey;

enum ReviewExit { another, home, practice }

class ReviewPage extends StatefulWidget {
  const ReviewPage({super.key, required this.session, this.api, this.heartbeat, this.onKeepScreenOn});

  final ReviewSession session;
  final DesktopApi Function()? api;
  final HostHeartbeat? heartbeat;
  final Future<void> Function(bool enabled)? onKeepScreenOn;

  @override
  State<ReviewPage> createState() => _ReviewPageState();
}

class _ReviewPageState extends State<ReviewPage> {
  final _focus = FocusNode(debugLabel: 'tv-review');
  final _summaryFocus = FocusNode(debugLabel: 'tv-review-summary');
  final _scroll = ScrollController();

  late final List<TvCard> _cards = widget.session.cards;
  int _index = 0;
  bool _revealed = false;
  int? _ratingIndex;
  bool _busy = false;
  bool _finishing = false;
  bool _confirmingExit = false;
  BatchSummary? _summary;
  String? _error;
  DateTime _shownAt = DateTime.now();

  TvCard get _card => _cards[_index];

  late final ReviewClock _clock;

  @override
  void initState() {
    super.initState();
    _clock = ReviewClock();
    widget.session.addListener(_onSessionChanged);
    unawaited(widget.onKeepScreenOn?.call(true));
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _focus.requestFocus();
    });
  }

  @override
  void dispose() {
    _clock.dispose();
    widget.session.removeListener(_onSessionChanged);
    unawaited(widget.onKeepScreenOn?.call(false));
    _focus.dispose();
    _summaryFocus.dispose();
    _scroll.dispose();
    super.dispose();
  }

  void _onSessionChanged() {
    if (_summary == null &&
        !_busy &&
        !_confirmingExit &&
        (widget.session.rejected || widget.session.unauthorized)) {
      unawaited(_finish());
    }
  }

  KeyEventResult _onKey(FocusNode node, KeyEvent event) {
    if (event is! KeyDownEvent) return KeyEventResult.ignored;
    final key = event.logicalKey;
    if (key == LogicalKeyboardKey.escape ||
        key == LogicalKeyboardKey.gameButtonB ||
        key == LogicalKeyboardKey.browserBack) {
      _back();
      return KeyEventResult.handled;
    }
    if (_summary != null || _confirmingExit || _busy) {
      return KeyEventResult.ignored;
    }

    if (key == LogicalKeyboardKey.arrowUp ||
        key == LogicalKeyboardKey.arrowDown) {
      final up = key == LogicalKeyboardKey.arrowUp;
      if (_scrollText(up ? -1 : 1)) return KeyEventResult.handled;
      if (_revealed && up) {
        unawaited(widget.session.playAudio(_card));
        return KeyEventResult.handled;
      }
    }
    if (isTvActivateKey(key)) {
      final rating = _ratingIndex;
      if (!_revealed) {
        _reveal();
      } else if (rating != null) {
        unawaited(_rate(rating == 0 ? 'again' : 'good'));
      }
      return KeyEventResult.handled;
    }
    if (!_revealed) return KeyEventResult.ignored;
    if (key == LogicalKeyboardKey.mediaPlayPause ||
        key == LogicalKeyboardKey.mediaPlay) {
      unawaited(widget.session.playAudio(_card));
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.arrowLeft ||
        key == LogicalKeyboardKey.arrowRight) {
      setState(
        () => _ratingIndex = key == LogicalKeyboardKey.arrowLeft ? 0 : 1,
      );
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  bool _scrollText(int direction) {
    if (!_scroll.hasClients) return false;
    final position = _scroll.position;
    final next = (position.pixels + direction * 110).clamp(
      position.minScrollExtent,
      position.maxScrollExtent,
    );
    if (next == position.pixels) return false;
    unawaited(
      _scroll.animateTo(
        next,
        duration: const Duration(milliseconds: 130),
        curve: Curves.easeOut,
      ),
    );
    return true;
  }

  void _resetScroll() {
    if (_scroll.hasClients) _scroll.jumpTo(0);
  }

  void _reveal() {
    if (_revealed || _busy) return;
    _resetScroll();
    setState(() {
      _clock.reveal();
      _revealed = true;
      _ratingIndex = null;
      _shownAt = DateTime.now();
    });
    unawaited(widget.session.playAudio(_card));
  }

  Future<void> _rate(String rating) async {
    if (_busy || !_revealed) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    _clock.suspend();
    final elapsed = DateTime.now().difference(_shownAt).inMilliseconds;
    try {
      await widget.session.rate(_card, rating, elapsed, recallMs: _clock.recallMs, answerMs: _clock.answerMs);
      if (!mounted) return;
      if (widget.session.rejected ||
          widget.session.unauthorized ||
          _index + 1 >= _cards.length) {
        await _finish();
        return;
      }
      _resetScroll();
      setState(() {
        _index++;
        _clock.prompt();
        _revealed = false;
        _ratingIndex = null;
        _busy = false;
        _shownAt = DateTime.now();
      });
    } on Object catch (error, stack) {
      if (!mounted) return;
      _clock.resume();
      debugPrint('Failed to save TV rating: $error\n$stack');
      setState(() {
        _busy = false;
        _error = '评分暂时无法保存，请再试一次。';
      });
    }
  }

  Future<void> _finish() async {
    if (_finishing) return;
    setState(() {
      _busy = true;
      _finishing = true;
      _error = null;
    });
    try {
      final summary = await widget.session.finish();
      if (!mounted) return;
      setState(() {
        _summary = summary;
        _busy = false;
      });
      _summaryFocus.requestFocus();
    } on Object catch (error, stack) {
      if (!mounted) return;
      debugPrint('Failed to finish TV review: $error\n$stack');
      setState(() {
        _busy = false;
        _finishing = false;
        _error = '结束本批时出现问题，可以先返回首页。';
      });
    }
  }

  void _back() {
    if (_summary != null) {
      Navigator.of(context).pop(ReviewExit.home);
    } else if (!_busy && !_confirmingExit) {
      unawaited(_confirmExit());
    }
  }

  Future<void> _confirmExit() async {
    _clock.suspend();
    _confirmingExit = true;
    final confirmed = await showStudyConfirm(
      context,
      title: '先休息一下？',
      message: '已经提交的评分会保留。未复习的卡片可稍后再学。',
      cancelLabel: '继续复习',
      confirmLabel: '回首页',
    );
    if (!mounted) return;
    _confirmingExit = false;
    if (confirmed) {
      Navigator.of(context).pop(ReviewExit.home);
    } else {
      _clock.resume();
      _focus.requestFocus();
      _onSessionChanged();
    }
  }

  @override
  Widget build(BuildContext context) {
    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) _back();
      },
      child: Focus(
        focusNode: _focus,
        autofocus: true,
        onKeyEvent: _onKey,
        child: StudyPage(
          child: AnimatedBuilder(
            animation: widget.session,
            builder: (context, _) {
              final summary = _summary;
              return summary == null ? _review() : _summaryView(summary);
            },
          ),
        ),
      ),
    );
  }

  Widget _review() {
    final card = _card;
    final image = widget.session.imageFileFor(card);
    final hasAudio = widget.session.audioFileFor(card) != null;
    final imagePrompt =
        card.prompt == PromptKind.imageToWord &&
        (image != null || card.hasEmoji);
    final meaningPrompt =
        card.hasMeaning &&
        (card.prompt == PromptKind.meaningToWord ||
            (card.prompt == PromptKind.imageToWord && !imagePrompt));
    final instruction = _revealed
        ? '答案'
        : imagePrompt
        ? '看图，说英文'
        : meaningPrompt
        ? '看释义，说英文'
        : '想想它的意思';
    final session = widget.session;
    final state = session.pendingCount > 0
        ? '待同步 ${session.pendingCount} 条'
        : session.offline
        ? '离线复习'
        : null;
    final notice =
        _error ?? (session.mediaFailureCount > 0 ? session.notice : null);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            const Text(
              '复习',
              style: TextStyle(
                color: TvColors.ink,
                fontSize: 25,
                fontWeight: FontWeight.w800,
              ),
            ),
            const SizedBox(width: 16),
            if (state != null)
              Text(
                state,
                style: const TextStyle(color: TvColors.amber, fontSize: 16),
              ),
            const Spacer(),
            Text(
              '${_index + 1} / ${_cards.length}',
              style: const TextStyle(
                color: TvColors.ink,
                fontSize: 24,
                fontWeight: FontWeight.w700,
              ),
            ),
          ],
        ),
        const SizedBox(height: 9),
        LinearProgressIndicator(
          value: (_index + 1) / _cards.length,
          minHeight: 4,
          borderRadius: BorderRadius.circular(3),
          color: TvColors.primary,
          backgroundColor: TvColors.backgroundDeep,
        ),
        const SizedBox(height: 16),
        Expanded(
          child: Container(
            padding: const EdgeInsets.fromLTRB(24, 13, 24, 14),
            decoration: BoxDecoration(
              color: TvColors.surface,
              borderRadius: BorderRadius.circular(24),
              border: Border.all(color: TvColors.backgroundDeep),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text(
                  instruction,
                  textAlign: TextAlign.center,
                  style: const TextStyle(
                    color: TvColors.ink,
                    fontSize: 21,
                    fontWeight: FontWeight.w700,
                  ),
                ),
                const SizedBox(height: 6),
                Expanded(
                  child: _revealed
                      ? _answer(card, image)
                      : imagePrompt
                      ? _picture(card, image, prompt: true)
                      : _centeredText([
                          _term(
                            meaningPrompt ? card.meaningZh! : card.term,
                            chinese: meaningPrompt,
                          ),
                        ]),
                ),
              ],
            ),
          ),
        ),
        const SizedBox(height: 16),
        _controls(hasAudio),
        const SizedBox(height: 8),
        Text(
          notice ??
              (_revealed
                  ? hasAudio
                      ? '左右选择 · 中键确认 · 上键重播发音'
                      : '暂无发音，可以继续 · 左右选择 · 中键确认'
                  : '中键看答案 · 返回键休息'),
          maxLines: 2,
          overflow: TextOverflow.ellipsis,
          textAlign: TextAlign.center,
          style: TextStyle(
            color: notice == null ? TvColors.inkSoft : TvColors.amber,
            fontSize: 16,
          ),
        ),
      ],
    );
  }

  Widget _controls(bool hasAudio) {
    if (_finishing) {
      return const SizedBox(
        height: 59,
        child: Center(
          child: Text(
            '正在保存本批…',
            style: TextStyle(color: TvColors.ink, fontSize: 24),
          ),
        ),
      );
    }
    if (!_revealed) {
      return Center(
        child: StudyButton(
          label: '看答案',
          icon: Icons.visibility_outlined,
          primary: true,
          highlighted: true,
          focusable: false,
          onPressed: _reveal,
        ),
      );
    }
    return Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 630),
        child: Row(
          children: [
            Expanded(
              child: StudyButton(
                label: '再想想',
                icon: Icons.arrow_back_rounded,
                highlighted: _ratingIndex == 0,
                focusable: false,
                onPressed: _busy ? null : () => unawaited(_rate('again')),
              ),
            ),
            if (hasAudio) ...[
              const SizedBox(width: 14),
              StudyButton(
                label: '发音',
                icon: Icons.volume_up_outlined,
                compact: true,
                focusable: false,
                onPressed: _busy
                    ? null
                    : () => unawaited(widget.session.playAudio(_card)),
              ),
            ],
            const SizedBox(width: 14),
            Expanded(
              child: StudyButton(
                label: '记住了',
                icon: Icons.arrow_forward_rounded,
                primary: _ratingIndex == 1,
                primaryColor: TvColors.green,
                highlighted: _ratingIndex == 1,
                focusable: false,
                onPressed: _busy ? null : () => unawaited(_rate('good')),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _answer(TvCard card, File? image) {
    final words = _centeredText([
      _term(card.term),
      if (card.hasReading)
        Padding(
          padding: const EdgeInsets.only(top: 4),
          child: Text(
            card.reading!,
            textAlign: TextAlign.center,
            style: const TextStyle(fontSize: 24, color: TvColors.ink),
          ),
        ),
      if (card.hasMeaning)
        Padding(
          padding: const EdgeInsets.only(top: 12),
          child: Text(
            card.meaningZh!,
            textAlign: TextAlign.center,
            style: TextStyle(
              fontSize: card.meaningZh!.length > 45 ? 23 : 33,
              height: 1.2,
              color: TvColors.ink,
            ),
          ),
        ),
    ]);
    if (image == null && !card.hasEmoji) return words;
    return LayoutBuilder(
      builder: (context, constraints) {
        if (constraints.maxWidth < 470) return words;
        return Row(
          children: [
            Expanded(flex: 2, child: _picture(card, image, prompt: false)),
            const SizedBox(width: 18),
            const VerticalDivider(width: 1, color: TvColors.backgroundDeep),
            const SizedBox(width: 18),
            Expanded(flex: 3, child: words),
          ],
        );
      },
    );
  }

  Widget _centeredText(List<Widget> children) {
    return LayoutBuilder(
      builder: (context, constraints) => SingleChildScrollView(
        controller: _scroll,
        padding: const EdgeInsets.symmetric(horizontal: 3),
        child: ConstrainedBox(
          constraints: BoxConstraints(minHeight: constraints.maxHeight),
          child: SizedBox(
            width: double.infinity,
            child: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              children: children,
            ),
          ),
        ),
      ),
    );
  }

  Widget _term(String text, {bool chinese = false}) {
    return Text(
      text,
      textAlign: TextAlign.center,
      style: TextStyle(
        color: TvColors.ink,
        fontWeight: FontWeight.w800,
        height: 1.12,
        fontSize: text.length > (chinese ? 24 : 32)
            ? 31
            : chinese
            ? 57
            : 69,
      ),
    );
  }

  Widget _picture(TvCard card, File? image, {required bool prompt}) {
    return StudyPicture(
      file: image,
      emoji: card.hasEmoji ? card.imageEmoji : null,
      missingImage: prompt && card.hasMeaning
          ? _centeredText([_term(card.meaningZh!, chinese: true)])
          : null,
    );
  }

  Widget _summaryView(BatchSummary summary) {
    final interrupted = summary.unauthorized || summary.rejected;
    final garden = summary.garden;
    final hasMoreDue =
        summary.remainingDue == null || summary.remainingDue! > 0;
    final canPractice = !interrupted && summary.remainingDue == 0;
    final canContinue = !summary.unauthorized && hasMoreDue;
    return SingleChildScrollView(
      padding: const EdgeInsets.all(8),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(
            interrupted ? Icons.info_outline_rounded : Icons.eco_rounded,
            color: interrupted ? TvColors.amber : TvColors.green,
            size: 54,
          ),
          const SizedBox(height: 12),
          Text(
            summary.unauthorized
                ? '连接已失效'
                : summary.rejected
                ? '本批已暂停'
                : '本批完成',
            textAlign: TextAlign.center,
            style: const TextStyle(
              color: TvColors.ink,
              fontSize: 43,
              fontWeight: FontWeight.w800,
            ),
          ),
          const SizedBox(height: 8),
          Text(
            '已复习 ${summary.ratedCount} 张',
            style: const TextStyle(
              color: TvColors.green,
              fontSize: 27,
              fontWeight: FontWeight.w700,
            ),
          ),
          if (summary.unauthorized)
            _summaryNote('请回首页重新配对。')
          else if (summary.rejected)
            _summaryNote('主机上的卡片有变动，刷新后可以继续。')
          else if (summary.historyOnly)
            _summaryNote('部分评分仅记入复习历史。'),
          if (summary.pendingCount > 0)
            _summaryNote('${summary.pendingCount} 条评分保存在电视上，等待同步。')
          else if (canPractice)
            _summaryNote('今天的复习做完了，可以随机看图跟读。')
          else if (garden != null)
            _summaryNote('分组花园 · ${garden.bloomingCount} 张已开花'),
          const SizedBox(height: 28),
          Wrap(
            alignment: WrapAlignment.center,
            spacing: 16,
            runSpacing: 16,
            children: [
              if (canPractice)
                StudyButton(
                  label: '随机练习',
                  primary: true,
                  focusNode: _summaryFocus,
                  icon: Icons.image_outlined,
                  onPressed: () =>
                      Navigator.of(context).pop(ReviewExit.practice),
                )
              else if (canContinue)
                StudyButton(
                  label: '再来一批',
                  primary: !interrupted,
                  focusNode: interrupted ? null : _summaryFocus,
                  icon: Icons.play_arrow_rounded,
                  onPressed: () =>
                      Navigator.of(context).pop(ReviewExit.another),
                ),
              if (!interrupted && summary.statsSession != null && widget.api != null)
                StudyButton(
                  label: '学习记录',
                  icon: Icons.bar_chart_rounded,
                  onPressed: () => Navigator.of(context).push(MaterialPageRoute<void>(
                    builder: (_) => RecordsPage(session:summary.statsSession!,api:widget.api!,heartbeat:widget.heartbeat,pending:summary.pendingCount),
                  )),
                ),
              StudyButton(
                label: '回首页',
                focusNode: canPractice || (!interrupted && canContinue)
                    ? null
                    : _summaryFocus,
                icon: Icons.home_outlined,
                onPressed: () => Navigator.of(context).pop(ReviewExit.home),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _summaryNote(String text) {
    return Padding(
      padding: const EdgeInsets.only(top: 8),
      child: Text(
        text,
        textAlign: TextAlign.center,
        style: const TextStyle(color: TvColors.inkSoft, fontSize: 20),
      ),
    );
  }
}
