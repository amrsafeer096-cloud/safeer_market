import 'dart:async';
import 'dart:typed_data';

/// One browser / platform voice.
class DetectedVoice {
  const DetectedVoice({
    required this.id,
    required this.name,
    required this.lang,
  });

  final String id;
  final String name;
  final String lang;
}

/// Non-web fallback: speech is unavailable, callers fall back to the beep.
class VoiceSpeechEngine {
  VoiceSpeechEngine();

  bool get supported => false;
  bool get unlocked => true;

  Future<void> init() async {}

  void unlock() {}

  List<DetectedVoice> voices() => const [];

  Future<void> speak({
    required String text,
    required String lang,
    required double rate,
    required double pitch,
    String? voiceId,
  }) async {}

  Future<void> playMpeg(Uint8List bytes, {double playbackRate = 1}) async {}

  void stop() {}
}
