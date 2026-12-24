import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart';

import '../core/models.dart';
import '../core/practice_controller.dart';
import 'material.dart';
import 'study_ui.dart';
import 'tv_ui.dart' show TvColors, isTvActivateKey;

enum PracticeExit { again, home }

/// 随机看图练习：先看图试说，翻面自动发音，再跟读进入下一张 (12.6).
class PracticePage extends StatefulWidget {
  const PracticePage({
    super.key,
    required this.controller,
    this.onKeepScreenOn,
  });

  final PracticeController controller;
  final Future<void> Function(bool enabled)? onKeepScreenOn;

  @override
  State<PracticePage> createState() => _PracticePageState();
}

class _PracticePageState extends State<PracticePage> {
  final _focus = FocusNode(debugLabel: 'tv-practice');
  final _summaryFocus = FocusNode(debugLabel: 'tv-practice-summary');

  late final List<TvCard> _cards = widget.controller.cards;
  int _index = 0;
  bool _revealed = false;
  bool _replaySelected = false;
  bool _finished = false;
  bool _confirmingExit = false;

  TvCard get _card => _cards[_index];

  @override
  void initState() {
    super.initState();
    unawaited(widget.onKeepScreenOn?.call(true));
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _focus.requestFocus();
    });
  }

  @override
  void dispose() {
    unawaited(widget.controller.audio.stop());
    unawaited(widget.onKeepScreenOn?.call(false));
    _focus.dispose();
    _summaryFocus.dispose();
    super.dispose();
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
    if (_finished || _confirmingExit) return KeyEventResult.ignored;
    if (isTvActivateKey(key)) {
      if (!_revealed) {
        _reveal();
      } else if (_replaySelected) {
        unawaited(widget.controller.playAudio(_card));
      } else {
        _next();
      }
      return KeyEventResult.handled;
    }
    if (!_revealed) return KeyEventResult.ignored;
    if (key == LogicalKeyboardKey.arrowLeft ||
        key == LogicalKeyboardKey.arrowRight) {
      setState(() => _replaySelected = key == LogicalKeyboardKey.arrowLeft);
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.mediaPlayPause ||
        key == LogicalKeyboardKey.mediaPlay ||
        key == LogicalKeyboardKey.arrowUp) {
      unawaited(widget.controller.playAudio(_card));
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  void _reveal() {
    if (_revealed) return;
    setState(() => _revealed = true);
    unawaited(widget.controller.playAudio(_card));
  }

  void _next() {
    unawaited(widget.controller.audio.stop());
    if (_index + 1 >= _cards.length) {
      setState(() => _finished = true);
      _summaryFocus.requestFocus();
      return;
    }
    setState(() {
      _index++;
      _revealed = false;
      _replaySelected = false;
    });
  }

  void _back() {
    if (_finished) {
      Navigator.of(context).pop(PracticeExit.home);
      return;
    }
    if (_confirmingExit) return;
    unawaited(_confirmExit());
  }

  Future<void> _confirmExit() async {
    _confirmingExit = true;
    final confirmed = await showStudyConfirm(
      context,
      title: '先练到这里？',
      message: '这一轮练习不改变复习进度，随时可以再抽一轮。',
      cancelLabel: '继续练习',
      confirmLabel: '回首页',
    );
    if (!mounted) return;
    _confirmingExit = false;
    if (confirmed) {
      Navigator.of(context).pop(PracticeExit.home);
    } else {
      _focus.requestFocus();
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
        child: StudyPage(child: _finished ? _summaryView() : _practiceView()),
      ),
    );
  }

  Widget _practiceView() {
    final card = _card;
    final image = widget.controller.imageFileFor(card);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            const Text(
              '看图练习',
              style: TextStyle(
                color: TvColors.ink,
                fontSize: 25,
                fontWeight: FontWeight.w800,
              ),
            ),
            const SizedBox(width: 16),
            if (widget.controller.skippedCount > 0)
              const Text(
                '已跳过图片或发音加载失败的图卡',
                style: TextStyle(color: TvColors.amber, fontSize: 16),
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
                  _revealed ? '跟着读一遍' : '看图，说出英文',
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
                      : _picture(card, image),
                ),
              ],
            ),
          ),
        ),
        const SizedBox(height: 16),
        _controls(),
        const SizedBox(height: 8),
        Text(
          _revealed ? '左右选择 · 中键确认 · 上键重播发音' : '中键翻面并听发音 · 返回键休息',
          maxLines: 2,
          overflow: TextOverflow.ellipsis,
          textAlign: TextAlign.center,
          style: const TextStyle(color: TvColors.inkSoft, fontSize: 16),
        ),
      ],
    );
  }

  Widget _controls() {
    if (!_revealed) {
      return Center(
        child: StudyButton(
          label: '翻面听发音',
          icon: Icons.volume_up_outlined,
          primary: true,
          highlighted: true,
          focusable: false,
          onPressed: _reveal,
        ),
      );
    }
    final hasAudio = widget.controller.audioFileFor(_card) != null;
    return Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 630),
        child: Row(
          children: [
            if (hasAudio)
              StudyButton(
                label: '重播发音',
                icon: Icons.volume_up_outlined,
                compact: true,
                highlighted: _replaySelected,
                focusable: false,
                onPressed: () => unawaited(widget.controller.playAudio(_card)),
              )
            else
              const Text(
                '暂无发音',
                style: TextStyle(color: TvColors.amber, fontSize: 18),
              ),
            const SizedBox(width: 14),
            Expanded(
              child: StudyButton(
                label: _index + 1 >= _cards.length ? '完成本轮' : '下一张',
                icon: Icons.arrow_forward_rounded,
                primary: true,
                primaryColor: TvColors.green,
                highlighted: !_replaySelected,
                focusable: false,
                onPressed: _next,
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _answer(TvCard card, File? image) {
    final words = Column(
      mainAxisAlignment: MainAxisAlignment.center,
      children: [
        Text(
          card.term,
          maxLines: 2,
          overflow: TextOverflow.ellipsis,
          textAlign: TextAlign.center,
          style: const TextStyle(
            color: TvColors.ink,
            fontSize: 69,
            height: 1.12,
            fontWeight: FontWeight.w800,
          ),
        ),
        if (card.hasReading)
          Padding(
            padding: const EdgeInsets.only(top: 4),
            child: Text(
              card.reading!,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              textAlign: TextAlign.center,
              style: const TextStyle(fontSize: 24, color: TvColors.ink),
            ),
          ),
        if (card.hasMeaning)
          Padding(
            padding: const EdgeInsets.only(top: 12),
            child: Text(
              card.meaningZh!,
              maxLines: 3,
              overflow: TextOverflow.ellipsis,
              textAlign: TextAlign.center,
              style: TextStyle(
                fontSize: card.meaningZh!.length > 45 ? 23 : 33,
                height: 1.2,
                color: TvColors.inkSoft,
              ),
            ),
          ),
      ],
    );
    final fittedWords = LayoutBuilder(
      builder: (context, constraints) => FittedBox(
        fit: BoxFit.scaleDown,
        child: SizedBox(width: constraints.maxWidth, child: words),
      ),
    );
    return LayoutBuilder(
      builder: (context, constraints) {
        if (constraints.maxWidth < 470 || (image == null && !card.hasEmoji)) {
          return fittedWords;
        }
        return Row(
          children: [
            Expanded(flex: 2, child: _picture(card, image)),
            const SizedBox(width: 18),
            const VerticalDivider(width: 1, color: TvColors.backgroundDeep),
            const SizedBox(width: 18),
            Expanded(flex: 3, child: fittedWords),
          ],
        );
      },
    );
  }

  Widget _picture(TvCard card, File? image) =>
      StudyPicture(file: image, emoji: card.hasEmoji ? card.imageEmoji : null);

  Widget _summaryView() {
    return SingleChildScrollView(
      padding: const EdgeInsets.all(8),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          const Icon(Icons.image_outlined, color: TvColors.green, size: 54),
          const SizedBox(height: 12),
          const Text(
            '本轮练习完成',
            textAlign: TextAlign.center,
            style: TextStyle(
              color: TvColors.ink,
              fontSize: 43,
              fontWeight: FontWeight.w800,
            ),
          ),
          const SizedBox(height: 8),
          Text(
            '练了 ${_cards.length} 张图卡',
            style: const TextStyle(
              color: TvColors.green,
              fontSize: 27,
              fontWeight: FontWeight.w700,
            ),
          ),
          const SizedBox(height: 8),
          const Text(
            '练习不改变复习进度。',
            textAlign: TextAlign.center,
            style: TextStyle(color: TvColors.inkSoft, fontSize: 20),
          ),
          const SizedBox(height: 28),
          Wrap(
            alignment: WrapAlignment.center,
            spacing: 16,
            runSpacing: 16,
            children: [
              StudyButton(
                label: '再练一轮',
                primary: true,
                focusNode: _summaryFocus,
                icon: Icons.refresh_rounded,
                onPressed: () => Navigator.of(context).pop(PracticeExit.again),
              ),
              StudyButton(
                label: '回首页',
                icon: Icons.home_outlined,
                onPressed: () => Navigator.of(context).pop(PracticeExit.home),
              ),
            ],
          ),
        ],
      ),
    );
  }
}
