import 'dart:async';
import 'dart:io';

import 'package:fluent_ui/fluent_ui.dart' as fluent;
import 'package:flutter/cupertino.dart' show CupertinoIcons;
import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:flutter/widgets.dart';
import 'package:macos_ui/macos_ui.dart';
import 'package:video_toolkit/app/languages.dart';
import 'package:video_toolkit/features/home/domain/queue_completion_action.dart';

String queueCompletionActionLabel(QueueCompletionAction action) {
  final l10n = Languages.translate;
  return switch (action) {
    QueueCompletionAction.none => l10n.queueActionNone,
    QueueCompletionAction.shutdown => l10n.queueActionShutdown,
    QueueCompletionAction.restart => l10n.queueActionRestart,
    QueueCompletionAction.sleep => l10n.queueActionSleep,
  };
}

/// Runs the post-queue power action countdown independently of UI frames so it
/// still completes while the desktop window is minimized or hidden.
class PowerActionCountdownController {
  PowerActionCountdownController({int seconds = 30})
    : _remainingSeconds = ValueNotifier<int>(seconds > 0 ? seconds : 0);

  final ValueNotifier<int> _remainingSeconds;
  final Completer<bool> _completer = Completer<bool>();
  Timer? _timer;
  bool _started = false;
  bool _disposeRequested = false;
  bool _disposed = false;
  int _viewCount = 0;

  ValueListenable<int> get remainingSeconds => _remainingSeconds;
  Future<bool> get result => _completer.future;
  bool get isCompleted => _completer.isCompleted;

  void start() {
    if (_started || _disposeRequested || _completer.isCompleted) return;
    _started = true;
    if (_remainingSeconds.value <= 0) {
      _complete(true);
      return;
    }
    _timer = Timer.periodic(const Duration(seconds: 1), (_) {
      if (_disposeRequested || _completer.isCompleted) {
        _timer?.cancel();
        _timer = null;
        return;
      }
      if (_remainingSeconds.value <= 1) {
        _remainingSeconds.value = 0;
        _complete(true);
        return;
      }
      _remainingSeconds.value = _remainingSeconds.value - 1;
    });
  }

  void executeNow() => _complete(true);

  void cancel() => _complete(false);

  void attachView() {
    _viewCount++;
  }

  void detachView() {
    if (_viewCount > 0) _viewCount--;
    if (_disposeRequested && _viewCount == 0 && !_disposed) {
      _disposed = true;
      _remainingSeconds.dispose();
    }
  }

  void _complete(bool shouldExecute) {
    _timer?.cancel();
    _timer = null;
    if (!_completer.isCompleted) {
      _completer.complete(shouldExecute);
    }
  }

  void dispose() {
    _disposeRequested = true;
    _timer?.cancel();
    _timer = null;
    if (_viewCount == 0 && !_disposed) {
      _disposed = true;
      _remainingSeconds.dispose();
    }
  }
}

Future<bool> showAppPowerActionCountdownDialog({
  required BuildContext context,
  required QueueCompletionAction action,
  String? logPath,
  int seconds = 30,
  PowerActionCountdownController? controller,
}) async {
  final ownsController = controller == null;
  final activeController =
      controller ?? PowerActionCountdownController(seconds: seconds);
  if (ownsController) {
    activeController.start();
  }
  try {
    final dialog = _PowerActionCountdownDialog(
      action: action,
      logPath: logPath,
      controller: activeController,
    );
    final bool? dialogResult;
    if (Platform.isWindows) {
      dialogResult = await fluent.showDialog<bool>(
        context: context,
        builder: (_) => dialog,
      );
    } else {
      dialogResult = await showMacosAlertDialog<bool>(
        context: context,
        builder: (_) => dialog,
      );
    }
    // Treat external dismissal (e.g. Esc on Windows) as cancelling the action.
    if (!activeController.isCompleted) {
      activeController.cancel();
    }
    return dialogResult ?? await activeController.result;
  } finally {
    if (ownsController) {
      activeController.dispose();
    }
  }
}

class _PowerActionCountdownDialog extends StatefulWidget {
  const _PowerActionCountdownDialog({
    required this.action,
    required this.logPath,
    required this.controller,
  });

  final QueueCompletionAction action;
  final String? logPath;
  final PowerActionCountdownController controller;

  @override
  State<_PowerActionCountdownDialog> createState() =>
      _PowerActionCountdownDialogState();
}

class _PowerActionCountdownDialogState
    extends State<_PowerActionCountdownDialog> {
  bool _popped = false;

  @override
  void initState() {
    super.initState();
    widget.controller.attachView();
    widget.controller.remainingSeconds.addListener(_onRemainingChanged);
    if (widget.controller.isCompleted) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        widget.controller.result.then(_onResolved);
      });
    } else {
      widget.controller.result.then(_onResolved);
    }
  }

  void _onRemainingChanged() {
    if (mounted) setState(() {});
  }

  void _onResolved(bool result) {
    if (!mounted || _popped) return;
    _popped = true;
    final route = ModalRoute.of(context);
    final navigator = Navigator.of(context);
    if (route == null) {
      navigator.pop(result);
      return;
    }
    if (!route.isActive) return;
    if (route.isCurrent) {
      navigator.pop(result);
    } else {
      navigator.removeRoute(route);
    }
  }

  void _closeWith(bool execute) {
    if (_popped) return;
    _popped = true;
    if (execute) {
      widget.controller.executeNow();
    } else {
      widget.controller.cancel();
    }
    Navigator.of(context).pop(execute);
  }

  @override
  void dispose() {
    widget.controller.remainingSeconds.removeListener(_onRemainingChanged);
    widget.controller.detachView();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final l10n = Languages.translate;
    final remainingSeconds = widget.controller.remainingSeconds.value;
    final actionLabel = queueCompletionActionLabel(widget.action);
    if (Platform.isWindows) {
      final theme = fluent.FluentTheme.of(context);
      return fluent.ContentDialog(
        title: Row(
          children: [
            const fluent.Icon(fluent.FluentIcons.power_button),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                l10n.powerCountdownTitle,
                style: theme.typography.subtitle,
              ),
            ),
          ],
        ),
        content: _DialogMessage(
          message: l10n.powerCountdownMessage(actionLabel, remainingSeconds),
          logPath: widget.logPath,
          bodyStyle: theme.typography.body ?? const TextStyle(),
          captionStyle: theme.typography.caption ?? const TextStyle(),
        ),
        actions: [
          fluent.Button(
            onPressed: () => _closeWith(false),
            child: Text(l10n.cancel, style: theme.typography.body),
          ),
          fluent.FilledButton(
            onPressed: () => _closeWith(true),
            child: Text(l10n.executeNow, style: theme.typography.body),
          ),
        ],
      );
    }

    final theme = MacosTheme.of(context);
    return MacosAlertDialog(
      appIcon: const MacosIcon(CupertinoIcons.power, size: 56),
      title: Text(l10n.powerCountdownTitle, style: theme.typography.title3),
      message: _DialogMessage(
        message: l10n.powerCountdownMessage(actionLabel, remainingSeconds),
        logPath: widget.logPath,
        bodyStyle: theme.typography.body,
        captionStyle: theme.typography.caption1,
      ),
      primaryButton: PushButton(
        controlSize: ControlSize.large,
        onPressed: () => _closeWith(true),
        child: Text(l10n.executeNow, style: theme.typography.body),
      ),
      secondaryButton: PushButton(
        controlSize: ControlSize.large,
        secondary: true,
        onPressed: () => _closeWith(false),
        child: Text(l10n.cancel, style: theme.typography.body),
      ),
    );
  }
}

class _DialogMessage extends StatelessWidget {
  const _DialogMessage({
    required this.message,
    required this.logPath,
    required this.bodyStyle,
    required this.captionStyle,
  });

  final String message;
  final String? logPath;
  final TextStyle bodyStyle;
  final TextStyle captionStyle;

  @override
  Widget build(BuildContext context) {
    final l10n = Languages.translate;
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(message, textAlign: TextAlign.center, style: bodyStyle),
        if (logPath != null) ...[
          const SizedBox(height: 12),
          Text(l10n.powerCountdownLogPath(logPath!), style: captionStyle),
        ],
      ],
    );
  }
}
