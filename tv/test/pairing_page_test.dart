import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:wordsprout_tv/src/core/models.dart';
import 'package:wordsprout_tv/src/core/pairing_service.dart';
import 'package:wordsprout_tv/src/ui/material.dart';
import 'package:wordsprout_tv/src/ui/pairing_page.dart';
import 'package:wordsprout_tv/src/ui/tv_ui.dart';

class FakePairingController extends ChangeNotifier
    implements PairingController {
  FakePairingController(this._state);

  PairingViewState _state;
  int refreshes = 0;

  void update(PairingViewState state) {
    _state = state;
    notifyListeners();
  }

  @override
  PairingViewState get state => _state;

  @override
  Future<void> start() async {}

  @override
  Future<void> regenerate() async => refreshes++;

  @override
  Future<void> retry() async {}
}

void main() {
  testWidgets('pairing code and actions fit on the TV and can be refreshed', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(960, 540));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final controller = FakePairingController(
      const PairingViewState(
        phase: PairingPhase.waiting,
        deviceName: '客厅电视',
        code: '042913',
        pairingId: 'pairing-1',
        secondsRemaining: 90,
        serverRunning: true,
      ),
    );
    TvConfig? paired;
    await tester.pumpWidget(
      MaterialApp(
        theme: TvTheme.data,
        home: PairingPage(
          controller: controller,
          onPaired: (config) => paired = config,
          initialNotice: '上次配对已失效，请在 Mac 上重新配对。',
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('042 913'), findsOneWidget);
    expect(find.text('剩余 1:30'), findsOneWidget);
      expect(find.textContaining('打开「电视共享」'), findsOneWidget);
      expect(find.textContaining('选「配对新电视」'), findsOneWidget);
    expect(find.text('换一个配对码').hitTestable(), findsOneWidget);

    controller.update(controller.state.copyWith(phase: PairingPhase.expired));
    await tester.pumpAndSettle();
    expect(find.text('042 913'), findsNothing);
    expect(find.text('配对码已过期'), findsOneWidget);
    expect(find.text('生成新配对码').hitTestable(), findsOneWidget);

    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pumpAndSettle();
    expect(controller.refreshes, 1);
    expect(paired, isNull);
  });
}
