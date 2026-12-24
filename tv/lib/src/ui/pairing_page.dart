import 'dart:async';

import '../core/models.dart';
import '../core/pairing_service.dart';
import 'material.dart';
import 'tv_ui.dart';

/// 首次启动 / 重新配对页。6 位码只显示在电视上，桌面输入后回调 [onPaired]。
class PairingPage extends StatefulWidget {
  const PairingPage({
    super.key,
    required this.controller,
    required this.onPaired,
    this.onCancel,
    this.initialNotice,
  });

  final PairingController controller;
  final ValueChanged<TvConfig> onPaired;
  final VoidCallback? onCancel;
  final String? initialNotice;

  @override
  State<PairingPage> createState() => _PairingPageState();
}

class _PairingPageState extends State<PairingPage> {
  bool _notifiedPaired = false;
  bool _busy = false;

  @override
  void initState() {
    super.initState();
    widget.controller.addListener(_onChanged);
    unawaited(widget.controller.start());
  }

  @override
  void dispose() {
    widget.controller.removeListener(_onChanged);
    super.dispose();
  }

  void _onChanged() {
    final state = widget.controller.state;
    if (!_notifiedPaired &&
        state.phase == PairingPhase.paired &&
        state.config != null) {
      _notifiedPaired = true;
      final config = state.config!;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) widget.onPaired(config);
      });
    }
  }

  Future<void> _refresh(PairingPhase phase) async {
    if (_busy || phase == PairingPhase.starting) return;
    setState(() => _busy = true);
    try {
      if (phase == PairingPhase.error) {
        await widget.controller.retry();
      } else {
        await widget.controller.regenerate();
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return PopScope(
      canPop: widget.onCancel == null,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) widget.onCancel?.call();
      },
      child: TvPage(
        child: AnimatedBuilder(
          animation: widget.controller,
          builder: (context, _) => _buildBody(widget.controller.state),
        ),
      ),
    );
  }

  Widget _buildBody(PairingViewState state) {
    final instructions = _instructions(state);
    final code = Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        _PairingCard(state: state),
        if (state.phase != PairingPhase.paired &&
            (state.phase != PairingPhase.starting || _busy)) ...[
          const SizedBox(height: 18),
          TvButton(
            label: switch (state.phase) {
              _ when _busy => '正在准备…',
              PairingPhase.error => '重试配对',
              PairingPhase.expired || PairingPhase.invalidated => '生成新配对码',
              _ => '换一个配对码',
            },
            minHeight: 64,
            primary: state.phase != PairingPhase.waiting,
            autofocus: true,
            onPressed: () => _refresh(state.phase),
          ),
        ],
      ],
    );

    return Center(
      child: SingleChildScrollView(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 1080),
          child: LayoutBuilder(
            builder: (context, constraints) {
              return Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  _PairingHeader(deviceName: state.deviceName),
                  const SizedBox(height: 18),
                  const Divider(height: 1, color: TvColors.backgroundDeep),
                  const SizedBox(height: 28),
                  if (constraints.maxWidth >= 720)
                    Row(
                      children: [
                        Expanded(child: instructions),
                        const SizedBox(width: 36),
                        Expanded(child: code),
                      ],
                    )
                  else ...[
                    code,
                    const SizedBox(height: 24),
                    instructions,
                  ],
                ],
              );
            },
          ),
        ),
      ),
    );
  }

  Widget _instructions(PairingViewState state) {
    final notice = state.warning ?? state.message ?? widget.initialNotice;
    final title = switch (state.phase) {
      PairingPhase.error => '暂时无法配对',
      PairingPhase.paired => '配对成功',
      _ => '配对这台电视',
    };
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(title, style: TvText.heading.copyWith(fontSize: 38)),
        const SizedBox(height: 14),
        switch (state.phase) {
          PairingPhase.error => Text(
            state.message ?? '请确认电视已联网，再重试配对。',
            style: TvText.bodySoft.copyWith(fontSize: 22),
          ),
          PairingPhase.paired => Text(
            '正在加载共享的复习内容…',
            style: TvText.bodySoft.copyWith(fontSize: 22),
          ),
          _ => Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                '让电视和手机或电脑连上同一网络。',
                style: TvText.bodySoft.copyWith(fontSize: 22),
              ),
              const SizedBox(height: 14),
              Text(
                '在手机或电脑的词芽里打开「电视共享」。',
                style: TvText.body.copyWith(fontSize: 24),
              ),
              const SizedBox(height: 5),
              Text(
                '选「配对新电视」，把电视上的 6 位码输进去。',
                style: TvText.body.copyWith(fontSize: 24),
              ),
            ],
          ),
        },
        if (state.phase == PairingPhase.waiting && notice != null) ...[
          const SizedBox(height: 14),
          Semantics(
            liveRegion: true,
            child: Text(
              notice,
              style: TvText.bodySoft.copyWith(
                color: TvColors.amber,
                fontSize: 20,
              ),
            ),
          ),
        ],
        if (widget.onCancel != null && state.phase != PairingPhase.paired) ...[
          const SizedBox(height: 18),
          TvButton(
            label: '取消配对',
            minWidth: 0,
            minHeight: 60,
            onPressed: widget.onCancel,
          ),
        ],
      ],
    );
  }
}

class _PairingHeader extends StatelessWidget {
  const _PairingHeader({required this.deviceName});

  final String deviceName;

  @override
  Widget build(BuildContext context) {
    return Row(
      children: [
        const Icon(Icons.eco_rounded, size: 27, color: TvColors.green),
        const SizedBox(width: 10),
        const Text(
          '词芽',
          style: TextStyle(
            color: TvColors.ink,
            fontSize: 25,
            fontWeight: FontWeight.w800,
          ),
        ),
        const SizedBox(width: 20),
        Expanded(
          child: Text(
            deviceName,
            style: TvText.bodySoft.copyWith(fontSize: 21),
            textAlign: TextAlign.end,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
          ),
        ),
      ],
    );
  }
}

class _PairingCard extends StatelessWidget {
  const _PairingCard({required this.state});

  final PairingViewState state;

  @override
  Widget build(BuildContext context) {
    final seconds = state.secondsRemaining;
    final urgency = seconds <= 20 ? TvColors.red : TvColors.green;
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.fromLTRB(24, 20, 24, 22),
      decoration: BoxDecoration(
        color: TvColors.surface,
        borderRadius: BorderRadius.circular(24),
        border: Border.all(color: TvColors.backgroundDeep, width: 2),
      ),
      child: state.phase == PairingPhase.waiting
          ? Column(
              children: [
                Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    Text('配对码', style: TvText.body.copyWith(fontSize: 21)),
                    Text(
                      '剩余 ${formatCountdown(seconds)}',
                      style: TvText.reading.copyWith(
                        color: urgency,
                        fontSize: 20,
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 11),
                SizedBox(
                  height: 86,
                  width: double.infinity,
                  child: FittedBox(
                    fit: BoxFit.scaleDown,
                    child: Text(
                      state.formattedCode,
                      style: TvText.code.copyWith(
                        fontSize: 78,
                        letterSpacing: 4,
                      ),
                    ),
                  ),
                ),
                const SizedBox(height: 12),
                LinearProgressIndicator(
                  value: (seconds / 120).clamp(0.0, 1.0),
                  color: urgency,
                  backgroundColor: TvColors.backgroundDeep,
                  minHeight: 5,
                  borderRadius: BorderRadius.circular(3),
                ),
              ],
            )
          : _status(),
    );
  }

  Widget _status() {
    final (icon, text, color) = switch (state.phase) {
      PairingPhase.expired => (
        Icons.timer_off_outlined,
        '配对码已过期',
        TvColors.red,
      ),
      PairingPhase.invalidated => (
        Icons.lock_outline,
        '输错次数过多，配对码已失效',
        TvColors.red,
      ),
      PairingPhase.error => (Icons.wifi_off, '配对服务未启动', TvColors.red),
      PairingPhase.paired => (
        Icons.check_circle_outline,
        '电视已连接',
        TvColors.green,
      ),
      _ => (Icons.sync, '正在准备配对…', TvColors.inkSoft),
    };
    return SizedBox(
      height: 139,
      child: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          Icon(icon, color: color, size: 46),
          const SizedBox(height: 12),
          Text(
            text,
            textAlign: TextAlign.center,
            style: TvText.subheading.copyWith(color: color, fontSize: 24),
          ),
        ],
      ),
    );
  }
}

String formatCountdown(int seconds) {
  final safe = seconds < 0 ? 0 : seconds;
  return '${safe ~/ 60}:${(safe % 60).toString().padLeft(2, '0')}';
}
