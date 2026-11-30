/// Non-web stub — Web Audio lives in [web_audio_sfx_web.dart].
class WebAudioSfx {
  WebAudioSfx._();
  static final WebAudioSfx instance = WebAudioSfx._();

  bool get isReady => false;

  Future<void> init(Map<String, String> assetPaths) async {}

  void unlock() {}

  void play(String key, {double volume = 1.0}) {}

  void playLoop(String key, {double volume = 1.0}) {}

  void stopLoop() {}

  void dispose() {}
}
