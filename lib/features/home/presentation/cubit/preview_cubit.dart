import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:injectable/injectable.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:video_toolkit/core/utils/app_logger.dart';
import 'package:video_toolkit/features/video_encoding/data/datasources/ffmpeg_datasource.dart';
import 'package:video_toolkit/features/video_encoding/data/models/encode_settings.dart';
import 'package:video_toolkit/features/home/data/models/video_file.dart';
import 'package:video_toolkit/app/base/base_cubit.dart';

import 'preview_state.dart';

/// Latest context the live preview loop should target.
class _LiveContext {
  _LiveContext(this.file, this.settings, this.percent);
  final VideoFile file;
  final EncodeSettings settings;
  final double percent;
}

@lazySingleton
class PreviewCubit extends BaseCubit<PreviewState> {
  PreviewCubit(this._ffmpeg)
    : _debounce = _defaultDebounce,
      _liveInterval = _defaultLiveInterval,
      super.normal(const PreviewState());

  @visibleForTesting
  PreviewCubit.forTest(
    this._ffmpeg, {
    Duration debounce = _defaultDebounce,
    Duration liveInterval = _defaultLiveInterval,
    Directory? tempDir,
  }) : _debounce = debounce,
       _liveInterval = liveInterval,
       _tempDir = tempDir,
       super.normal(const PreviewState());

  final FfmpegDatasource _ffmpeg;
  final Duration _debounce;
  final Duration _liveInterval;

  static const _defaultDebounce = Duration(milliseconds: 300);
  static const _defaultLiveInterval = Duration(seconds: 2);

  Timer? _debounceTimer;
  Timer? _liveTimer;
  bool _extracting = false;
  int _jobSeq = 0;
  bool _encodeRunning = false;
  _LiveContext? _liveCtx;
  Directory? _tempDir;

  VideoFile? _selectedFile;
  EncodeSettings? _selectedSettings;
  String? _renderedStaticPath;
  EncodeSettings? _renderedStaticSettings;
  String? _displayedFilePath;
  int _fileCounter = 0;

  bool get _shouldBeLive =>
      _encodeRunning &&
      _liveCtx != null &&
      _selectedFile != null &&
      _selectedFile!.path == _liveCtx!.file.path;

  Future<Directory> _ensureTempDir() async {
    if (_tempDir != null) return _tempDir!;
    final root = await getTemporaryDirectory();
    final dir = Directory(p.join(root.path, 'video_toolkit_preview'));
    if (!await dir.exists()) {
      await dir.create(recursive: true);
    }
    _tempDir = dir;
    return dir;
  }

  /// Schedule a static-frame extraction for [file] with [settings]. Debounced
  /// to avoid thrashing when the user is sliding sliders. No-op when the
  /// inputs match the last request (so unrelated rebuilds don't re-run ffmpeg).
  ///
  /// When encoding is running, live mode is active ONLY if [file] matches the
  /// currently encoding file. Selecting another file exits live mode and
  /// displays that file's static frame.
  ///
  /// Callers should pass the effective settings for [file] — i.e.
  /// `file.overrideSettings ?? globalSettings` — so per-file overrides show
  /// up in the preview.
  void requestStaticFrame(VideoFile? file, EncodeSettings settings) {
    final prevSelectedPath = _selectedFile?.path;
    _selectedFile = file;
    _selectedSettings = settings;

    if (_shouldBeLive) {
      if (!currentData.isLive) {
        _enterLiveMode();
      }
      return;
    }

    if (currentData.isLive) {
      _exitLiveMode(clearFrame: file == null || _displayedFilePath != file.path);
    }

    if (file == null) {
      _debounceTimer?.cancel();
      ++_jobSeq;
      _renderedStaticPath = null;
      _renderedStaticSettings = null;
      final previous = currentData.framePath;
      _displayedFilePath = null;
      emitNormal(
        currentData.copyWith(
          framePath: null,
          errorMessage: null,
          isLoading: false,
        ),
      );
      if (previous != null) _tryDelete(previous);
      return;
    }

    final unchanged =
        file.path == _renderedStaticPath && settings == _renderedStaticSettings;
    if (unchanged) return;

    _debounceTimer?.cancel();
    _renderedStaticPath = file.path;
    _renderedStaticSettings = settings;

    if (prevSelectedPath != file.path &&
        _displayedFilePath != null &&
        _displayedFilePath != file.path) {
      final previous = currentData.framePath;
      _displayedFilePath = null;
      emitNormal(
        currentData.copyWith(
          framePath: null,
          isLoading: true,
          errorMessage: null,
        ),
      );
      if (previous != null) _tryDelete(previous);
    }

    _debounceTimer = Timer(_debounce, () => _runStatic(file, settings));
  }

  Future<void> _runStatic(VideoFile file, EncodeSettings settings) async {
    if (currentData.isLive ||
        _selectedFile?.path != file.path ||
        _selectedSettings != settings) {
      return;
    }
    if (_extracting) {
      // Retry shortly after the in-flight job completes.
      _debounceTimer = Timer(_debounce, () => _runStatic(file, settings));
      return;
    }
    final jobId = ++_jobSeq;
    _extracting = true;
    emitNormal(currentData.copyWith(isLoading: true, errorMessage: null));

    final durationSec = file.metadata?.duration?.inMilliseconds != null
        ? file.metadata!.duration!.inMilliseconds / 1000.0
        : 0.0;
    final atSec = durationSec > 0 ? durationSec / 2 : 0.0;
    final filterChain = settings.buildVideoFilterChain(
      creationDate: file.metadata?.creationDate,
    );

    try {
      final dir = await _ensureTempDir();
      // Fresh filename per extraction: Flutter's ImageCache keys by path, so
      // reusing the same path would return the stale decoded bitmap.
      final out = p.join(dir.path, 'preview_static_${++_fileCounter}.png');
      await _ffmpeg.extractFrame(
        inputPath: file.path,
        atSeconds: atSec,
        filterChain: filterChain,
        outputPath: out,
      );
      if (jobId != _jobSeq || currentData.isLive) {
        _tryDelete(out);
        return;
      }
      final previous = currentData.framePath;
      _displayedFilePath = file.path;
      emitNormal(
        currentData.copyWith(
          framePath: out,
          frameRevision: currentData.frameRevision + 1,
          isLoading: false,
          errorMessage: null,
        ),
      );
      if (previous != null && previous != out) _tryDelete(previous);
    } catch (e) {
      appLogger.w('PreviewCubit: static extract failed: $e');
      if (jobId != _jobSeq || currentData.isLive) return;
      emitNormal(
        currentData.copyWith(isLoading: false, errorMessage: e.toString()),
      );
    } finally {
      _extracting = false;
      if (currentData.isLive &&
          _shouldBeLive &&
          currentData.framePath == null) {
        unawaited(_liveTick());
      }
    }
  }

  /// Mark encoding as running. Live mode is only entered once the currently
  /// encoding file matches the selected file.
  void startLiveMode() {
    _encodeRunning = true;
    if (_shouldBeLive && !currentData.isLive) {
      _enterLiveMode();
    }
  }

  /// Called by the encode cubit when starting a file and on each progress
  /// update.
  void updateLiveContext({
    required VideoFile file,
    required EncodeSettings settings,
    required double percent,
  }) {
    _liveCtx = _LiveContext(file, settings, percent);
    if (_shouldBeLive) {
      if (!currentData.isLive) {
        _enterLiveMode();
      } else if (currentData.framePath == null && !_extracting) {
        unawaited(_liveTick());
      }
    } else if (currentData.isLive) {
      _exitLiveMode(clearFrame: _displayedFilePath != _selectedFile?.path);
      _scheduleStaticForSelected();
    }
  }

  void stopLiveMode() {
    _encodeRunning = false;
    _liveCtx = null;
    if (currentData.isLive) {
      _exitLiveMode(clearFrame: false);
      _scheduleStaticForSelected();
    } else {
      _liveTimer?.cancel();
      _liveTimer = null;
    }
  }

  void _enterLiveMode() {
    _debounceTimer?.cancel();
    _liveTimer?.cancel();
    ++_jobSeq;
    _renderedStaticPath = null;
    _renderedStaticSettings = null;

    String? previous;
    final liveFilePath = _liveCtx?.file.path;
    final clearStaleFrame =
        _displayedFilePath != null && _displayedFilePath != liveFilePath;
    if (clearStaleFrame) {
      previous = currentData.framePath;
      _displayedFilePath = null;
      emitNormal(
        currentData.copyWith(
          isLive: true,
          framePath: null,
          isLoading: true,
          errorMessage: null,
        ),
      );
      if (previous != null) _tryDelete(previous);
    } else {
      emitNormal(currentData.copyWith(isLive: true, errorMessage: null));
    }

    _liveTimer = Timer.periodic(_liveInterval, (_) => _liveTick());
    if (!_extracting) {
      unawaited(_liveTick());
    }
  }

  void _exitLiveMode({required bool clearFrame}) {
    _liveTimer?.cancel();
    _liveTimer = null;
    ++_jobSeq;

    if (clearFrame) {
      final previous = currentData.framePath;
      _displayedFilePath = null;
      emitNormal(
        currentData.copyWith(
          isLive: false,
          framePath: null,
          isLoading: _selectedFile != null,
          errorMessage: null,
        ),
      );
      if (previous != null) _tryDelete(previous);
    } else {
      emitNormal(currentData.copyWith(isLive: false));
    }
  }

  void _scheduleStaticForSelected() {
    final file = _selectedFile;
    final settings = _selectedSettings;
    if (file == null || settings == null) return;
    _debounceTimer?.cancel();
    _renderedStaticPath = file.path;
    _renderedStaticSettings = settings;
    _debounceTimer = Timer(_debounce, () => _runStatic(file, settings));
  }

  Future<void> _liveTick() async {
    if (!currentData.isLive || !_shouldBeLive) return;
    final ctx = _liveCtx;
    if (ctx == null) return;
    if (_extracting) return;

    final jobId = ++_jobSeq;
    _extracting = true;

    final durationSec = ctx.file.metadata?.duration?.inMilliseconds != null
        ? ctx.file.metadata!.duration!.inMilliseconds / 1000.0
        : 0.0;
    final pct = ctx.percent.clamp(0.0, 0.99);
    final atSec = durationSec > 0 ? durationSec * pct : 0.0;
    final filterChain = ctx.settings.buildVideoFilterChain(
      creationDate: ctx.file.metadata?.creationDate,
    );

    try {
      final dir = await _ensureTempDir();
      final out = p.join(dir.path, 'preview_live_${++_fileCounter}.png');
      await _ffmpeg.extractFrame(
        inputPath: ctx.file.path,
        atSeconds: atSec,
        filterChain: filterChain,
        outputPath: out,
      );
      if (jobId != _jobSeq ||
          !currentData.isLive ||
          !_shouldBeLive ||
          _liveCtx?.file.path != ctx.file.path) {
        _tryDelete(out);
        return;
      }
      final previous = currentData.framePath;
      _displayedFilePath = ctx.file.path;
      emitNormal(
        currentData.copyWith(
          framePath: out,
          frameRevision: currentData.frameRevision + 1,
          isLoading: false,
          errorMessage: null,
        ),
      );
      if (previous != null && previous != out) _tryDelete(previous);
    } catch (e) {
      appLogger.w('PreviewCubit: live extract failed: $e');
      if (jobId == _jobSeq && currentData.isLive && currentData.isLoading) {
        emitNormal(currentData.copyWith(isLoading: false));
      }
    } finally {
      _extracting = false;
    }
  }

  void _tryDelete(String path) {
    try {
      final f = File(path);
      if (f.existsSync()) f.deleteSync();
    } catch (_) {
      // best-effort cleanup
    }
  }

  @override
  Future<void> close() {
    _debounceTimer?.cancel();
    _liveTimer?.cancel();
    return super.close();
  }
}
