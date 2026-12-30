import 'dart:io';

import 'package:fluent_ui/fluent_ui.dart' as fluent;
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:macos_ui/macos_ui.dart';
import 'package:video_toolkit/core/navigation/app_navigator.dart';
import 'package:video_toolkit/features/home/domain/queue_completion_action.dart';
import 'package:video_toolkit/generated/l10n/app_localizations.dart';
import 'package:video_toolkit/widgets/app_power_action_countdown_dialog.dart';

void main() {
  testWidgets('countdown executes automatically when it reaches zero', (
    tester,
  ) async {
    bool? result;
    await tester.pumpWidget(
      _TestApp(
        child: Builder(
          builder: (context) => GestureDetector(
            onTap: () async {
              result = await showAppPowerActionCountdownDialog(
                context: context,
                action: QueueCompletionAction.shutdown,
                seconds: 2,
              );
            },
            child: const Text('open', style: TextStyle(fontSize: 14)),
          ),
        ),
      ),
    );

    await tester.tap(find.text('open'));
    await tester.pump();
    expect(find.text('Shut down in 2 seconds.'), findsOneWidget);

    await tester.pump(const Duration(seconds: 1));
    expect(find.text('Shut down in 1 seconds.'), findsOneWidget);

    await tester.pump(const Duration(seconds: 1));
    await tester.pump();
    expect(result, isTrue);
  });

  testWidgets('cancel closes the countdown without executing', (tester) async {
    bool? result;
    await tester.pumpWidget(
      _TestApp(
        child: Builder(
          builder: (context) => GestureDetector(
            onTap: () async {
              result = await showAppPowerActionCountdownDialog(
                context: context,
                action: QueueCompletionAction.restart,
                seconds: 30,
              );
            },
            child: const Text('open', style: TextStyle(fontSize: 14)),
          ),
        ),
      ),
    );

    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();

    expect(result, isFalse);
  });

  testWidgets('execute now skips the remaining countdown', (tester) async {
    bool? result;
    await tester.pumpWidget(
      _TestApp(
        child: Builder(
          builder: (context) => GestureDetector(
            onTap: () async {
              result = await showAppPowerActionCountdownDialog(
                context: context,
                action: QueueCompletionAction.sleep,
                seconds: 30,
              );
            },
            child: const Text('open', style: TextStyle(fontSize: 14)),
          ),
        ),
      ),
    );

    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Execute now'));
    await tester.pumpAndSettle();

    expect(result, isTrue);
  });

  testWidgets(
    'controller completes automatically without mounting dialog while hidden',
    (tester) async {
      final controller = PowerActionCountdownController(seconds: 2)..start();
      addTearDown(controller.dispose);

      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
      addTearDown(
        () => tester.binding.handleAppLifecycleStateChanged(
          AppLifecycleState.resumed,
        ),
      );

      bool? result;
      controller.result.then((value) => result = value);

      await tester.pump(const Duration(seconds: 1));
      expect(controller.remainingSeconds.value, 1);
      expect(controller.isCompleted, isFalse);

      await tester.pump(const Duration(seconds: 1));
      expect(controller.remainingSeconds.value, 0);
      expect(controller.isCompleted, isTrue);
      expect(result, isTrue);
    },
  );

  testWidgets('dialog shows remaining time from an already-running countdown', (
    tester,
  ) async {
    final controller = PowerActionCountdownController(seconds: 5)..start();
    bool? result;

    await tester.pumpWidget(
      _TestApp(
        child: Builder(
          builder: (context) => GestureDetector(
            onTap: () async {
              result = await showAppPowerActionCountdownDialog(
                context: context,
                action: QueueCompletionAction.shutdown,
                controller: controller,
              );
            },
            child: const Text('open', style: TextStyle(fontSize: 14)),
          ),
        ),
      ),
    );

    // Simulate 2 seconds passing before the user restores the window.
    await tester.pump(const Duration(seconds: 2));
    expect(controller.remainingSeconds.value, 3);

    await tester.tap(find.text('open'));
    await tester.pump();
    expect(find.text('Shut down in 3 seconds.'), findsOneWidget);

    await tester.pump(const Duration(seconds: 1));
    expect(find.text('Shut down in 2 seconds.'), findsOneWidget);

    await tester.pump(const Duration(seconds: 2));
    controller.dispose();
    await tester.pumpAndSettle();
    expect(result, isTrue);
  });

  testWidgets('external dismissal cancels the shared countdown controller', (
    tester,
  ) async {
    final controller = PowerActionCountdownController(seconds: 30)..start();
    bool? result;

    await tester.pumpWidget(
      _TestApp(
        child: Builder(
          builder: (context) => GestureDetector(
            onTap: () async {
              result = await showAppPowerActionCountdownDialog(
                context: context,
                action: QueueCompletionAction.sleep,
                controller: controller,
              );
            },
            child: const Text('open', style: TextStyle(fontSize: 14)),
          ),
        ),
      ),
    );

    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();

    NavigatorKey.key.currentState!.pop();
    await tester.pumpAndSettle();
    controller.dispose();

    expect(controller.isCompleted, isTrue);
    expect(await controller.result, isFalse);
    expect(result, isFalse);
  });

  testWidgets('dialog closes immediately if controller already completed', (
    tester,
  ) async {
    final controller = PowerActionCountdownController(seconds: 1)..start();
    bool? result;

    await tester.pumpWidget(
      _TestApp(
        child: Builder(
          builder: (context) => GestureDetector(
            onTap: () async {
              result = await showAppPowerActionCountdownDialog(
                context: context,
                action: QueueCompletionAction.restart,
                controller: controller,
              );
            },
            child: const Text('open', style: TextStyle(fontSize: 14)),
          ),
        ),
      ),
    );

    await tester.pump(const Duration(seconds: 1));
    expect(controller.isCompleted, isTrue);

    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    controller.dispose();

    expect(result, isTrue);
  });
}

class _TestApp extends StatelessWidget {
  const _TestApp({required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) {
    if (Platform.isWindows) {
      return fluent.FluentApp(
        navigatorKey: NavigatorKey.key,
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: Center(child: child),
      );
    }
    return MacosApp(
      navigatorKey: NavigatorKey.key,
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      home: MacosScaffold(
        children: [ContentArea(builder: (_, _) => Center(child: child))],
      ),
    );
  }
}
