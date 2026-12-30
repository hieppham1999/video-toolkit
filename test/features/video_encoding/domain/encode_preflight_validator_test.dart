import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:video_toolkit/core/navigation/app_navigator.dart';
import 'package:video_toolkit/features/home/data/models/video_file.dart';
import 'package:video_toolkit/features/video_encoding/data/models/encode_settings.dart';
import 'package:video_toolkit/features/video_encoding/domain/encode_preflight_validator.dart';
import 'package:video_toolkit/features/video_metadata/data/models/video_metadata.dart';
import 'package:video_toolkit/generated/l10n/app_localizations.dart';

void main() {
  for (final locale in ['en', 'vi']) {
    testWidgets(
      'explains bitmap source incompatibility before encoding ($locale)',
      (tester) async {
        await tester.pumpWidget(_TestApp(locale: Locale(locale)));
        final temp = Directory.systemTemp.createTempSync(
          'video-toolkit-pgs-preflight-',
        );
        addTearDown(() => temp.deleteSync(recursive: true));
        final input = File(p.join(temp.path, '00207.MTS'))
          ..writeAsStringSync('x');
        final video = _video(input.path).copyWith(
          metadata: const VideoMetadata(
            subtitleTracks: [
              SubtitleTrack(index: 1, codec: 'subrip'),
              SubtitleTrack(index: 2, codec: 'hdmv_pgs_subtitle'),
            ],
          ),
        );
        final validator = EncodePreflightValidator();
        final outputPaths = {
          video.path: p.join(temp.path, 'out', 'output.mp4'),
        };
        for (final extension in [OutputExtension.mp4, OutputExtension.mov]) {
          final failures = (await tester.runAsync(
            () => validator.validate(
              files: [video],
              outputPaths: outputPaths,
              settingsFor: (_) => EncodeSettings(
                outputExtension: extension,
                preserveSourceSubtitles: true,
                embedTimestampSubtitle: true,
              ),
              ffmpegAvailable: true,
            ),
          ))!;
          expect(failures.single.filePath, video.path);
          expect(failures.single.message, contains('hdmv_pgs_subtitle'));
          expect(
            failures.single.message,
            contains(extension.value.toUpperCase()),
          );
          expect(failures.single.message, contains('MKV'));
          expect(
            failures.single.message,
            contains(locale == 'vi' ? 'bỏ chọn' : 'turn off'),
          );
          expect(Directory(p.join(temp.path, 'out')).existsSync(), isFalse);
        }
      },
    );
  }

  testWidgets(
    'allows MKV with bitmap tracks, MP4 without preservation and text-only MP4',
    (tester) async {
      await tester.pumpWidget(const _TestApp());
      final temp = Directory.systemTemp.createTempSync(
        'video-toolkit-subtitle-preflight-',
      );
      addTearDown(() => temp.deleteSync(recursive: true));
      final input = File(p.join(temp.path, '00207.MTS'))
        ..writeAsStringSync('x');
      final video = _video(input.path).copyWith(
        metadata: const VideoMetadata(
          subtitleTracks: [SubtitleTrack(index: 2, codec: 'hdmv_pgs_subtitle')],
        ),
      );
      final outputPaths = {video.path: p.join(temp.path, 'output.mp4')};
      for (final settings in [
        const EncodeSettings(
          outputExtension: OutputExtension.mkv,
          preserveSourceSubtitles: true,
          embedTimestampSubtitle: true,
        ),
        const EncodeSettings(embedTimestampSubtitle: true),
      ]) {
        final failures = (await tester.runAsync(
          () => EncodePreflightValidator().validate(
            files: [video],
            outputPaths: outputPaths,
            settingsFor: (_) => settings,
            ffmpegAvailable: true,
          ),
        ))!;
        expect(failures, isEmpty);
      }
      final textOnly = video.copyWith(
        metadata: const VideoMetadata(
          subtitleTracks: [SubtitleTrack(index: 1, codec: 'subrip')],
        ),
      );
      final failures = (await tester.runAsync(
        () => EncodePreflightValidator().validate(
          files: [textOnly],
          outputPaths: outputPaths,
          settingsFor: (_) =>
              const EncodeSettings(preserveSourceSubtitles: true),
          ffmpegAvailable: true,
        ),
      ))!;
      expect(failures, isEmpty);
    },
  );

  testWidgets('rejects unavailable FFmpeg and empty inputs before encoding', (
    tester,
  ) async {
    await tester.pumpWidget(const _TestApp());
    final temp = Directory.systemTemp.createTempSync(
      'video-toolkit-preflight-',
    );
    addTearDown(() => temp.deleteSync(recursive: true));
    final input = File(p.join(temp.path, 'empty.mp4'))..createSync();
    final video = _video(input.path);
    final outputPaths = {video.path: p.join(temp.path, 'output.mp4')};
    final validator = EncodePreflightValidator();

    final missingTool = (await tester.runAsync(
      () => validator.validate(
        files: [video],
        outputPaths: outputPaths,
        settingsFor: (_) => const EncodeSettings(),
        ffmpegAvailable: false,
      ),
    ))!;
    expect(missingTool.single.message, contains('FFmpeg'));

    final emptyInput = (await tester.runAsync(
      () => validator.validate(
        files: [video],
        outputPaths: outputPaths,
        settingsFor: (_) => const EncodeSettings(),
        ffmpegAvailable: true,
      ),
    ))!;
    expect(emptyInput.single.message, contains('empty'));
  });

  testWidgets('accepts a readable input and writable output directory', (
    tester,
  ) async {
    await tester.pumpWidget(const _TestApp());
    final temp = Directory.systemTemp.createTempSync(
      'video-toolkit-preflight-',
    );
    addTearDown(() => temp.deleteSync(recursive: true));
    final input = File(p.join(temp.path, 'input.mp4'))..writeAsStringSync('x');
    final outputDir = p.join(temp.path, 'new-output');
    final video = _video(input.path);

    final failures = (await tester.runAsync(
      () => EncodePreflightValidator().validate(
        files: [video],
        outputPaths: {video.path: p.join(outputDir, 'output.mp4')},
        settingsFor: (_) => const EncodeSettings(),
        ffmpegAvailable: true,
      ),
    ))!;

    expect(failures, isEmpty);
  });

  testWidgets('rejects an impossible target size before encoding', (
    tester,
  ) async {
    await tester.pumpWidget(const _TestApp());
    final temp = Directory.systemTemp.createTempSync(
      'video-toolkit-preflight-',
    );
    addTearDown(() => temp.deleteSync(recursive: true));
    final input = File(p.join(temp.path, 'input.mp4'))..writeAsStringSync('x');
    final video = _video(input.path, duration: const Duration(hours: 2));

    final failures = (await tester.runAsync(
      () => EncodePreflightValidator().validate(
        files: [video],
        outputPaths: {video.path: p.join(temp.path, 'output.mp4')},
        settingsFor: (_) => const EncodeSettings(
          qualityMode: QualityMode.targetSize,
          targetSizeMb: 1,
        ),
        ffmpegAvailable: true,
      ),
    ))!;

    expect(failures.single.message, contains('too small'));
  });
}

VideoFile _video(String path, {Duration? duration}) => VideoFile(
  path: path,
  name: p.basename(path),
  sizeInBytes: File(path).lengthSync(),
  importedAt: DateTime(2026),
  metadata: duration == null ? null : VideoMetadata(duration: duration),
);

class _TestApp extends StatelessWidget {
  const _TestApp({this.locale = const Locale('en')});
  final Locale locale;

  @override
  Widget build(BuildContext context) => MaterialApp(
    navigatorKey: NavigatorKey.key,
    locale: locale,
    localizationsDelegates: AppLocalizations.localizationsDelegates,
    supportedLocales: AppLocalizations.supportedLocales,
    home: const SizedBox(),
  );
}
