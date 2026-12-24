import 'package:flutter/widgets.dart';

/// One monotonic timer per review page. Start each side only once its first
/// frame has been painted. Dialogs and backgrounding can overlap.
class ReviewClock with WidgetsBindingObserver {
  ReviewClock({Stopwatch? watch}) : _watch = watch ?? Stopwatch() {
    WidgetsBinding.instance.addObserver(this);
    final state = WidgetsBinding.instance.lifecycleState;
    _foreground = state == null || state == AppLifecycleState.resumed;
    prompt();
  }

  final Stopwatch _watch;
  late bool _foreground;
  bool _suspended = false;
  bool _visible = false;
  int _generation = 0;
  int? recallMs;
  int? get answerMs => _visible ? _watch.elapsedMilliseconds : null;

  void prompt() {
    recallMs = null;
    _newSide();
  }

  void reveal({bool sameItem = true}) {
    recallMs = sameItem && _visible ? _watch.elapsedMilliseconds : null;
    _newSide();
  }

  void undo(int? previousRecall) {
    recallMs = previousRecall;
    _newSide();
  }

  void _newSide() {
    final generation = ++_generation;
    _visible = false;
    _suspended = false;
    _watch
      ..stop()
      ..reset();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (_generation != generation) return;
      _visible = true;
      _update();
    });
  }

  void suspend() {
    _suspended = true;
    _update();
  }

  void resume() {
    _suspended = false;
    _update();
  }

  void _update() {
    if (_foreground && !_suspended && _visible) {
      _watch.start();
    } else {
      _watch.stop();
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    _foreground = state == AppLifecycleState.resumed;
    _update();
  }

  void dispose() {
    ++_generation;
    _watch.stop();
    WidgetsBinding.instance.removeObserver(this);
  }
}
