import 'dart:async';
import 'dart:js_interop';
import 'dart:typed_data';

import 'package:web/web.dart' as web;

/// One browser voice from `speechSynthesis.getVoices()`.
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

@JS('speechSynthesis')
external _SpeechSynthesis? get _speechSynthesis;

extension type _SpeechSynthesis._(JSObject _) implements JSObject {
  external JSArray<_SpeechSynthesisVoice> getVoices();
  external void speak(_SpeechSynthesisUtterance utterance);
  external void cancel();
  external set onvoiceschanged(JSFunction? handler);
}

extension type _SpeechSynthesisVoice._(JSObject _) implements JSObject {
  external String get name;
  external String get lang;
  external String get voiceURI;
}

@JS('SpeechSynthesisUtterance')
extension type _SpeechSynthesisUtterance._(JSObject _) implements JSObject {
  external factory _SpeechSynthesisUtterance(String text);
  external set lang(String value);
  external set rate(num value);
  external set pitch(num value);
  external set volume(num value);
  external set voice(_SpeechSynthesisVoice? value);
  external set onend(JSFunction? handler);
  external set onerror(JSFunction? handler);
}

/// Web Speech API plus `<audio>` playback for optional hub MP3 clips.
class VoiceSpeechEngine {
  VoiceSpeechEngine();

  final _ready = Completer<void>();
  var _unlocked = false;
  web.HTMLAudioElement? _audio;
  String? _objectUrl;

  bool get supported => _speechSynthesis != null;

  bool get unlocked => _unlocked;

  Future<void> init() async {
    final synth = _speechSynthesis;
    if (synth == null) {
      if (!_ready.isCompleted) _ready.complete();
      return;
    }
    void refresh([web.Event? _]) {
      synth.getVoices();
      if (!_ready.isCompleted) _ready.complete();
    }

    synth.onvoiceschanged = refresh.toJS;
    refresh();
    // Chrome fills the list asynchronously; don't block startup forever.
    unawaited(Future<void>.delayed(const Duration(seconds: 2), () {
      if (!_ready.isCompleted) _ready.complete();
    }));
    await _ready.future;
  }

  void unlock() {
    _unlocked = true;
    final synth = _speechSynthesis;
    if (synth == null) return;
    try {
      final warm = _SpeechSynthesisUtterance(' ')
        ..volume = 0
        ..lang = 'ar-EG';
      synth.speak(warm);
      synth.cancel();
    } catch (_) {}
  }

  List<DetectedVoice> voices() {
    final synth = _speechSynthesis;
    if (synth == null) return const [];
    final list = synth.getVoices().toDart;
    return [
      for (final voice in list)
        DetectedVoice(
          id: voice.voiceURI.isNotEmpty ? voice.voiceURI : voice.name,
          name: voice.name,
          lang: voice.lang,
        ),
    ];
  }

  Future<void> speak({
    required String text,
    required String lang,
    required double rate,
    required double pitch,
    String? voiceId,
  }) async {
    final synth = _speechSynthesis;
    if (synth == null || text.trim().isEmpty) return;
    // Never speak with the browser default: on Windows Chrome that is Hoda.
    final chosen = _voiceById(synth, voiceId);
    if (chosen == null) return;
    final hay = '${chosen.name} ${chosen.voiceURI}'.toLowerCase();
    const blocked = [
      'hoda',
      'هدى',
      'salma',
      'سلمى',
      'zariyah',
      'زارية',
      'fatima',
      'فاطمة',
      'mariam',
      'مريم',
      'female',
      'امرأة',
      'أنثى',
    ];
    if (blocked.any(hay.contains)) return;
    final done = Completer<void>();
    final utterance = _SpeechSynthesisUtterance(text)
      ..lang = lang
      ..rate = rate
      ..pitch = pitch
      ..volume = 1
      ..voice = chosen;
    utterance.onend = ((web.Event _) {
      if (!done.isCompleted) done.complete();
    }).toJS;
    utterance.onerror = ((web.Event _) {
      if (!done.isCompleted) done.complete();
    }).toJS;
    try {
      synth.speak(utterance);
    } catch (_) {
      if (!done.isCompleted) done.complete();
    }
    await done.future.timeout(const Duration(seconds: 10), onTimeout: () {
      try {
        synth.cancel();
      } catch (_) {}
    });
  }

  _SpeechSynthesisVoice? _voiceById(_SpeechSynthesis synth, String? voiceId) {
    if (voiceId == null || voiceId.isEmpty) return null;
    for (final voice in synth.getVoices().toDart) {
      final id = voice.voiceURI.isNotEmpty ? voice.voiceURI : voice.name;
      if (id == voiceId) return voice;
    }
    return null;
  }

  Future<void> playMpeg(Uint8List bytes, {double playbackRate = 1}) async {
    stopAudio();
    final blob = web.Blob(
      [bytes.toJS].toJS,
      web.BlobPropertyBag(type: 'audio/mpeg'),
    );
    final url = web.URL.createObjectURL(blob);
    _objectUrl = url;
    final audio = web.HTMLAudioElement()
      ..src = url
      ..preload = 'auto'
      ..playbackRate = playbackRate.clamp(0.75, 1.4);
    _audio = audio;
    final done = Completer<void>();
    audio.onEnded.listen((_) {
      if (!done.isCompleted) done.complete();
    });
    audio.onError.listen((_) {
      if (!done.isCompleted) done.complete();
    });
    try {
      await audio.play().toDart;
    } catch (_) {
      if (!done.isCompleted) done.complete();
    }
    await done.future.timeout(const Duration(seconds: 10), onTimeout: stopAudio);
    stopAudio();
  }

  void stopAudio() {
    final audio = _audio;
    _audio = null;
    if (audio != null) {
      try {
        audio.pause();
        audio.src = '';
      } catch (_) {}
    }
    final url = _objectUrl;
    _objectUrl = null;
    if (url != null) {
      try {
        web.URL.revokeObjectURL(url);
      } catch (_) {}
    }
  }

  void stop() {
    try {
      _speechSynthesis?.cancel();
    } catch (_) {}
    stopAudio();
  }
}
