import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:wordsprout/core/core_client.dart';
import 'package:wordsprout/models/models.dart';
import 'package:wordsprout/screens/review_screen.dart';
import 'package:wordsprout/services/media_service.dart';
import 'package:wordsprout/state/app_state.dart';
import 'package:wordsprout/theme/theme.dart';
import 'package:wordsprout/widgets/card_visual.dart';

Future<void> _expectPlaying(WidgetTester tester) async {
  final finder = find.descendant(
    of: find.byType(CardVisual),
    matching: find.byType(RawImage),
  );
  // File reads and frame decoding run outside the widget test's clock.
  ui.Image? firstFrame;
  try {
    for (var attempt = 0; attempt < 40; attempt++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 20)),
      );
      await tester.pump(const Duration(milliseconds: 40));
      final image = tester.widget<RawImage>(finder).image;
      if (image == null) continue;
      if (firstFrame != null && !image.isCloneOf(firstFrame)) return;
      firstFrame ??= image.clone();
    }
    fail('The review picture did not advance to another GIF frame.');
  } finally {
    firstFrame?.dispose();
  }
}

void main() {
  testWidgets('an imported GIF plays on both faces of a desktop review card', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(1200, 900));
    addTearDown(() => tester.binding.setSurfaceSize(null));

    final source = File('../tests/fixtures/two-frame.gif');
    final prepared = (await tester.runAsync(
      () => MediaService.prepareImage(source.path),
    ))!;
    addTearDown(() => File(prepared).parent.deleteSync(recursive: true));
    expect(prepared, endsWith('.gif'));
    expect(File(prepared).readAsBytesSync(), source.readAsBytesSync());
    final thumb = (await tester.runAsync(
      () => MediaService.prepareThumbnail(prepared),
    ))!;
    addTearDown(() => File(thumb).parent.deleteSync(recursive: true));

    final root = Directory.systemTemp.createTempSync('wordsprout-gif-review-');
    addTearDown(() => root.deleteSync(recursive: true));
    final client = CoreClient.open(
      dataRoot: root.path,
      libraryPath: '../build/core/libwordsprout.dylib',
    );
    final state = AppState(client: client);
    addTearDown(state.dispose);
    final profile = client.createProfile(
      name: '小满',
      avatar: '🌱',
      mode: 'child',
    );
    final group = client.createGroup(profile.id, '英语单词');
    final card = client.addCard(
      profile.id,
      CardDraft(
        groupId: group.id,
        term: 'penguin',
        imageSourcePath: prepared,
        imageThumbSourcePath: thumb,
      ),
    );
    expect(card.imageAbsolutePath, endsWith('.gif'));
    expect(card.imageThumbAbsolutePath, endsWith('.thumb.png'));
    final plan = client.buildSession(profile.id, group.id);

    await tester.pumpWidget(
      AppScope(
        state: state,
        child: MaterialApp(
          theme: buildSproutTheme(),
          home: ReviewScreen(plan: plan, profile: profile, groupId: group.id),
        ),
      ),
    );
    expect(find.text('看图说词'), findsOneWidget);
    await _expectPlaying(tester);

    await tester.tap(find.text('看答案'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 220));
    expect(find.text('penguin'), findsOneWidget);
    await _expectPlaying(tester);
  });
}
