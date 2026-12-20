import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:get_it/get_it.dart';
import 'package:logger/logger.dart';
import 'package:path/path.dart' as p;
import 'package:video_toolkit/core/cli/bundled_binary_resolver.dart';
import 'package:video_toolkit/core/cli/cli_result.dart';
import 'package:video_toolkit/core/cli/cli_tool_runner.dart';
import 'package:video_toolkit/core/utils/app_logger.dart';
import 'package:video_toolkit/features/home/data/models/video_file.dart';
import 'package:video_toolkit/features/home/presentation/cubit/preview_cubit.dart';
import 'package:video_toolkit/features/video_encoding/data/datasources/ffmpeg_datasource.dart';
import 'package:video_toolkit/features/video_encoding/data/models/encode_settings.dart';
import 'package:video_toolkit/features/video_metadata/data/models/video_metadata.dart';

void main() {
  setUpAll(() {
    GetIt.I.registerSingleton<AppLogger>(AppLogger(Logger(level: Level.off)));
  });

  tearDownAll(GetIt.I.reset);

  const settings = EncodeSettings();
  const debounce = Duration(milliseconds: 20);
  const liveInterval = Duration(milliseconds: 40);
  const settle = Duration(milliseconds: 110);

  late Directory tempDir;
  late _FakeFfmpegDatasource ffmpeg;
  late PreviewCubit cubit;
  late VideoFile fileA;
  late VideoFile fileB;

  setUp(() {
    tempDir = Directory.systemTemp.createTempSync('video-toolkit-preview-');
    ffmpeg = _FakeFfmpegDatasource();
    cubit = PreviewCubit.forTest(
      ffmpeg,
      debounce: debounce,
      liveInterval: liveInterval,
      tempDir: tempDir,
    );
    fileA = _videoFile(p.join(tempDir.path, 'a.mp4'));
    fileB = _videoFile(p.join(tempDir.path, 'b.mp4'));
  });

  tearDown(() async {
    await cubit.close();
    if (tempDir.existsSync()) tempDir.deleteSync(recursive: true);
  });

  test('encoding file A with file A selected runs live preview for A', () async {
    cubit.requestStaticFrame(fileA, settings);
    cubit.startLiveMode();
    cubit.updateLiveContext(file: fileA, settings: settings, percent: 0.2);

    expect(cubit.currentData.isLive, isTrue);

    await Future<void>.delayed(settle);

    expect(cubit.currentData.isLive, isTrue);
    expect(cubit.currentData.framePath, isNotNull);
    expect(cubit.currentData.framePath, contains('preview_live_'));
    final aLiveCalls = ffmpeg.calls.where((c) => c.inputPath == fileA.path);
    expect(aLiveCalls.length, greaterThanOrEqualTo(2));
    expect(aLiveCalls.first.atSeconds, closeTo(20.0, 0.01));
  });

  test(
    'selecting file B while encoding file A exits live mode and loads static B',
    () async {
      cubit.requestStaticFrame(fileA, settings);
      cubit.startLiveMode();
      cubit.updateLiveContext(file: fileA, settings: settings, percent: 0.2);
      await Future<void>.delayed(const Duration(milliseconds: 25));
      expect(cubit.currentData.isLive, isTrue);

      ffmpeg.calls.clear();
      cubit.requestStaticFrame(fileB, settings);

      expect(cubit.currentData.isLive, isFalse);

      await Future<void>.delayed(settle);

      expect(cubit.currentData.isLive, isFalse);
      expect(cubit.currentData.framePath, contains('preview_static_'));
      expect(ffmpeg.calls.map((c) => c.inputPath), [fileB.path]);
      expect(ffmpeg.calls.single.atSeconds, closeTo(50.0, 0.01));
    },
  );

  test(
    'progress updates for file A do not re-enter live mode while file B is selected',
    () async {
      cubit.requestStaticFrame(fileB, settings);
      cubit.startLiveMode();
      await Future<void>.delayed(settle);
      expect(cubit.currentData.isLive, isFalse);
      final staticFrameB = cubit.currentData.framePath;
      expect(staticFrameB, contains('preview_static_'));

      ffmpeg.calls.clear();
      cubit.updateLiveContext(file: fileA, settings: settings, percent: 0.3);
      cubit.updateLiveContext(file: fileA, settings: settings, percent: 0.5);
      await Future<void>.delayed(settle);

      expect(cubit.currentData.isLive, isFalse);
      expect(cubit.currentData.framePath, staticFrameB);
      expect(ffmpeg.calls, isEmpty);
    },
  );

  test(
    're-selecting encoding file A resumes live mode and periodic extraction',
    () async {
      cubit.requestStaticFrame(fileB, settings);
      cubit.startLiveMode();
      cubit.updateLiveContext(file: fileA, settings: settings, percent: 0.4);
      await Future<void>.delayed(settle);
      expect(cubit.currentData.isLive, isFalse);

      ffmpeg.calls.clear();
      cubit.requestStaticFrame(fileA, settings);

      expect(cubit.currentData.isLive, isTrue);
      await Future<void>.delayed(settle);

      expect(cubit.currentData.isLive, isTrue);
      expect(cubit.currentData.framePath, contains('preview_live_'));
      final aCalls = ffmpeg.calls.where((c) => c.inputPath == fileA.path);
      expect(aCalls.length, greaterThanOrEqualTo(2));
      expect(aCalls.first.atSeconds, closeTo(40.0, 0.01));
    },
  );

  test(
    'encoding advancing from A to B enters live mode when B is selected',
    () async {
      cubit.requestStaticFrame(fileB, settings);
      cubit.startLiveMode();
      cubit.updateLiveContext(file: fileA, settings: settings, percent: 0.9);
      await Future<void>.delayed(settle);
      expect(cubit.currentData.isLive, isFalse);

      ffmpeg.calls.clear();
      cubit.updateLiveContext(file: fileB, settings: settings, percent: 0.1);

      expect(cubit.currentData.isLive, isTrue);
      await Future<void>.delayed(settle);

      expect(cubit.currentData.isLive, isTrue);
      expect(cubit.currentData.framePath, contains('preview_live_'));
      expect(ffmpeg.calls.every((c) => c.inputPath == fileB.path), isTrue);
    },
  );

  test(
    'encoding advancing from A to B exits live mode when A is selected and loads static A',
    () async {
      cubit.requestStaticFrame(fileA, settings);
      cubit.startLiveMode();
      cubit.updateLiveContext(file: fileA, settings: settings, percent: 0.8);
      await Future<void>.delayed(const Duration(milliseconds: 25));
      expect(cubit.currentData.isLive, isTrue);

      ffmpeg.calls.clear();
      cubit.updateLiveContext(file: fileB, settings: settings, percent: 0.0);

      expect(cubit.currentData.isLive, isFalse);
      await Future<void>.delayed(settle);

      expect(cubit.currentData.isLive, isFalse);
      expect(cubit.currentData.framePath, contains('preview_static_'));
      expect(ffmpeg.calls.map((c) => c.inputPath), [fileA.path]);
      expect(ffmpeg.calls.single.atSeconds, closeTo(50.0, 0.01));
    },
  );

  test(
    'stopLiveMode while file A is selected exits live mode and refreshes static A',
    () async {
      cubit.requestStaticFrame(fileA, settings);
      cubit.startLiveMode();
      cubit.updateLiveContext(file: fileA, settings: settings, percent: 0.25);
      await Future<void>.delayed(const Duration(milliseconds: 25));
      expect(cubit.currentData.isLive, isTrue);

      ffmpeg.calls.clear();
      cubit.stopLiveMode();

      expect(cubit.currentData.isLive, isFalse);
      await Future<void>.delayed(settle);

      expect(cubit.currentData.isLive, isFalse);
      expect(cubit.currentData.framePath, contains('preview_static_'));
      expect(ffmpeg.calls.map((c) => c.inputPath), [fileA.path]);
      expect(ffmpeg.calls.single.atSeconds, closeTo(50.0, 0.01));
    },
  );

  test(
    'requestStaticFrame(null) during live mode exits live mode and clears framePath',
    () async {
      cubit.requestStaticFrame(fileA, settings);
      cubit.startLiveMode();
      cubit.updateLiveContext(file: fileA, settings: settings, percent: 0.25);
      await Future<void>.delayed(const Duration(milliseconds: 25));
      expect(cubit.currentData.isLive, isTrue);
      expect(cubit.currentData.framePath, isNotNull);

      cubit.requestStaticFrame(null, settings);

      expect(cubit.currentData.isLive, isFalse);
      expect(cubit.currentData.framePath, isNull);
    },
  );
}

VideoFile _videoFile(String path) => VideoFile(
  path: path,
  name: p.basename(path),
  sizeInBytes: 1024,
  importedAt: DateTime(2026),
  metadata: const VideoMetadata(
    duration: Duration(seconds: 100),
    width: 1920,
    height: 1080,
  ),
);

class _ExtractCall {
  _ExtractCall(this.inputPath, this.atSeconds, this.outputPath);

  final String inputPath;
  final double atSeconds;
  final String outputPath;
}

class _FakeFfmpegDatasource extends FfmpegDatasource {
  _FakeFfmpegDatasource() : super(_NoopCliToolRunner(), BundledBinaryResolver());

  final List<_ExtractCall> calls = [];

  @override
  Future<String> extractFrame({
    required String inputPath,
    required double atSeconds,
    required String? filterChain,
    required String outputPath,
  }) async {
    calls.add(_ExtractCall(inputPath, atSeconds, outputPath));
    File(outputPath)
      ..createSync(recursive: true)
      ..writeAsBytesSync(const [0]);
    return outputPath;
  }
}

class _NoopCliToolRunner implements CliToolRunner {
  @override
  Future<bool> isAvailable(String executable) async => true;

  @override
  Future<CliResult> run(
    String executable,
    List<String> args, {
    Duration? timeout,
  }) async => const CliResult(exitCode: 0, stdout: '', stderr: '');
}
