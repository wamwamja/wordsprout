import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';

import 'screens/home_screen.dart';
import 'screens/onboarding_screen.dart';
import 'screens/profile_select_screen.dart';
import 'screens/recovery_screen.dart';
import 'state/app_state.dart';
import 'theme/theme.dart';
import 'widgets/sprout_logo.dart';

class WordSproutApp extends StatelessWidget {
  const WordSproutApp({super.key, required this.state});

  final AppState state;

  @override
  Widget build(BuildContext context) {
    final theme = buildSproutTheme();
    final isWindows = theme.platform == TargetPlatform.windows;
    return AppScope(
      state: state,
      child: MaterialApp(
        title: '词芽',
        debugShowCheckedModeBanner: false,
        theme: theme,
        supportedLocales: isWindows
            ? const [Locale('zh', 'CN')]
            : const [Locale('en', 'US')],
        localizationsDelegates: isWindows
            ? GlobalMaterialLocalizations.delegates
            : null,
        home: const _RootScreen(),
      ),
    );
  }
}

class _RootScreen extends StatelessWidget {
  const _RootScreen();

  @override
  Widget build(BuildContext context) {
    final state = AppScope.of(context);
    return ListenableBuilder(
      listenable: state,
      builder: (context, _) {
        final child = switch (state.phase) {
          AppPhase.loading => const _SplashScreen(),
          AppPhase.error => _ErrorScreen(message: state.fatalError ?? '未知错误'),
          AppPhase.recovery => const RecoveryScreen(),
          AppPhase.onboarding => const OnboardingScreen(),
          AppPhase.profiles => const ProfileSelectScreen(),
          AppPhase.home => const HomeScreen(),
        };
        final reduceMotion = state.profile?.settings.reduceMotion ?? false;
        final content = AnimatedSwitcher(
          duration: reduceMotion
              ? Duration.zero
              : const Duration(milliseconds: 260),
          child: KeyedSubtree(
            key: ValueKey(state.phase),
            child: child,
          ),
        );
        return MediaQuery(
          data: MediaQuery.of(context)
              .copyWith(disableAnimations: reduceMotion),
          child: content,
        );
      },
    );
  }
}

class _SplashScreen extends StatelessWidget {
  const _SplashScreen();

  @override
  Widget build(BuildContext context) {
    return const Scaffold(
      body: Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            SproutLogo(size: 84),
            SizedBox(height: 24),
            Text('正在打开你的记忆花园…', style: TextStyle(fontSize: 16)),
          ],
        ),
      ),
    );
  }
}

class _ErrorScreen extends StatelessWidget {
  const _ErrorScreen({required this.message});

  final String message;

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 460),
          child: Padding(
            padding: const EdgeInsets.all(32),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                const SproutLogo(size: 72),
                const SizedBox(height: 24),
                Text('暂时打不开',
                    style: Theme.of(context).textTheme.headlineMedium),
                const SizedBox(height: 12),
                Text(message, textAlign: TextAlign.center),
                const SizedBox(height: 28),
                FilledButton(
                  onPressed: () async {
                    await AppScope.of(context).bootstrap();
                  },
                  child: const Text('再试一次'),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
