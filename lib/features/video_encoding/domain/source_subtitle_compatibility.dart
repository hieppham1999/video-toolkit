import 'package:video_toolkit/features/video_encoding/data/models/encode_settings.dart';
import 'package:video_toolkit/features/video_metadata/data/models/video_metadata.dart';

/// MP4/MOV use mov_text, which cannot encode bitmap subtitle streams.
SourceSubtitleCompatibilityException? sourceSubtitleCompatibilityError(
  EncodeSettings settings,
  List<SubtitleTrack>? tracks,
) {
  if (!settings.preserveSourceSubtitles ||
      (settings.outputExtension != OutputExtension.mp4 &&
          settings.outputExtension != OutputExtension.mov)) {
    return null;
  }

  const bitmapCodecs = {
    'hdmv_pgs_subtitle',
    'dvd_subtitle',
    'dvb_subtitle',
    'xsub',
  };
  final incompatibleCodecs = (tracks ?? const <SubtitleTrack>[])
      .map((track) => track.codec)
      .whereType<String>()
      .where(bitmapCodecs.contains)
      .toSet()
      .toList();
  if (incompatibleCodecs.isEmpty) return null;

  return SourceSubtitleCompatibilityException(
    outputFormat: settings.outputExtension.value.toUpperCase(),
    codecs: incompatibleCodecs.join(', '),
  );
}

/// Carries diagnostics without depending on a mounted UI or its locale.
class SourceSubtitleCompatibilityException implements Exception {
  const SourceSubtitleCompatibilityException({
    required this.outputFormat,
    required this.codecs,
  });

  final String outputFormat;
  final String codecs;

  @override
  String toString() =>
      'SourceSubtitleCompatibilityException(outputFormat: $outputFormat, codecs: $codecs)';
}
