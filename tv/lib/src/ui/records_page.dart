import 'dart:async';

import 'package:wordsprout_study/records.dart';

import '../core/api_client.dart';
import '../core/errors.dart';
import '../core/host_heartbeat.dart';
import '../core/models.dart';
import 'material.dart';
import 'study_ui.dart';

class RecordsPage extends StatefulWidget {
  const RecordsPage({
    super.key,
    required this.session,
    required this.api,
    required this.pending,
    this.heartbeat,
  });
  final SessionSnapshot session;
  final DesktopApi Function() api;
  final HostHeartbeat? heartbeat;
  final int pending;

  @override
  State<RecordsPage> createState() => _RecordsPageState();
}

class _RecordsPageState extends State<RecordsPage> with WidgetsBindingObserver {
  StudyReport? _report;
  String? _error;
  late final Timer _refresh;
  late final DesktopApi _original;
  int _generation = 0;
  bool _revoked = false;

  @override
  void initState() {
    super.initState();
    _original = widget.api();
    WidgetsBinding.instance.addObserver(this);
    widget.heartbeat?.addListener(_onLink);
    _refresh = Timer.periodic(const Duration(seconds: 30), (_) => _load());
    _load();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) _load();
  }

  void _onLink() {
    switch (widget.heartbeat?.value) {
      case HostLink.unauthorized:
        _invalidate('配对已失效，请返回首页重新配对。');
      case HostLink.connected:
        _load();
      case HostLink.offline:
        setState(() => _error = '请连接共享主机后重试');
      default:
        break;
    }
  }

  void _invalidate(String message) {
    ++_generation;
    setState(() {
      _revoked = true;
      _report = null;
      _error = message;
    });
  }

  Future<void> _load() async {
    if (_revoked) return;
    final api = widget.api();
    final original = _original;
    if (!identical(api, original) &&
        !(original is HttpDesktopApi &&
            api is HttpDesktopApi &&
            original.config.hostId == api.config.hostId)) {
      _invalidate('主机已切换，请返回首页。');
      return;
    }
    final generation = ++_generation;
    try {
      final data = await api.fetchStudyStats();
      if (!mounted || generation != _generation) return;
      if (!identical(api, widget.api())) return await _load();
      final report = StudyReport(data);
      if (report.profileId != widget.session.profile.id ||
          report.groupId != widget.session.group.id) {
        _invalidate('共享分组已更改，请返回首页刷新。');
        return;
      }
      setState(() {
        _report = report;
        _error = null;
      });
    } catch (e) {
      if (!mounted || generation != _generation) return;
      if (e is ApiException && (e.unauthorized || e.notConfigured)) {
        _invalidate(e.message);
        return;
      }
      setState(() {
        if (e is! ApiException || !e.isNetwork) _report = null;
        _error = e is ApiException ? e.message : '学习记录暂时不可用';
      });
    }
  }

  @override
  void dispose() {
    _refresh.cancel();
    widget.heartbeat?.removeListener(_onLink);
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final report = _report;
    if (report == null) {
      return Scaffold(
        backgroundColor: sage,
        body: Center(
          child: _error == null
              ? const CircularProgressIndicator()
              : Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      _error!,
                      style: const TextStyle(color: forest, fontSize: 25),
                    ),
                    const SizedBox(height: 24),
                    StudyButton(
                      label: _revoked ? '返回' : '重试',
                      primary: true,
                      autofocus: true,
                      onPressed: _revoked
                          ? () => Navigator.pop(context)
                          : _load,
                    ),
                  ],
                ),
        ),
      );
    }
    final pending = '待同步 ${widget.pending} 次';
    final time = report.generatedAt.toString().substring(11, 16);
    return WeeklyRecords(
      tv: true,
      report: report,
      scope: '${widget.session.profile.name} · ${widget.session.group.name}',
      notice: _error != null
          ? '主机离线 · 截至 $time · $pending'
          : widget.pending > 0
          ? pending
          : null,
    );
  }
}
