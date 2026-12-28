import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../core/audio/app_sound_service.dart';
import '../core/backend/hub_backend.dart';
import 'order_voice_announcement_formatter.dart';
import 'voice_speech.dart';

enum VoiceAlertMode { voice, beep, mute }

/// Picks the best Arabic male voice from the browser list.
class ArabicVoicePicker {
  const ArabicVoicePicker._();

  static const _maleHints = <String>[
    'shakir',
    'شاكر',
    'naayf',
    'نايف',
    'hamed',
    'حامد',
    'hamdan',
    'حمدان',
    'maged',
    'ماجد',
    'tarik',
    'طارق',
    'bassel',
    'fahed',
    'jamal',
    'laith',
    'omar',
    'salman',
    'male',
    'رجل',
  ];

  static const _femaleHints = <String>[
    'hoda',
    'salma',
    'zariyah',
    'fatima',
    'mariam',
    'female',
    'امرأة',
  ];

  static bool isArabic(DetectedVoice voice) {
    final lang = voice.lang.toLowerCase();
    final name = voice.name.toLowerCase();
    return lang.startsWith('ar') || name.contains('arabic') || name.contains('عرب');
  }

  static bool looksFemale(DetectedVoice voice) {
    final hay = '${voice.name} ${voice.id}'.toLowerCase();
    return _femaleHints.any(hay.contains);
  }

  static bool looksMale(DetectedVoice voice) {
    final hay = '${voice.name} ${voice.id}'.toLowerCase();
    return _maleHints.any(hay.contains);
  }

  static bool isEgyptian(DetectedVoice voice) =>
      voice.lang.toLowerCase().startsWith('ar-eg') ||
      voice.name.toLowerCase().contains('egypt');

  /// Higher is better. Female voices score lowest when any male exists.
  static int score(DetectedVoice voice, {required bool anyMale}) {
    if (!isArabic(voice)) return -1;
    final hay = '${voice.name} ${voice.id}'.toLowerCase();
    var score = 0;
    if (hay.contains('shakir') || hay.contains('شاكر')) {
      score += 1000;
    } else {
      for (var i = 0; i < _maleHints.length; i++) {
        if (hay.contains(_maleHints[i])) {
          score += 800 - i;
          break;
        }
      }
    }
    if (isEgyptian(voice)) score += 80;
    if (looksMale(voice)) score += 40;
    if (looksFemale(voice)) score += anyMale ? -200 : 5;
    return score;
  }

  static DetectedVoice? best(List<DetectedVoice> voices) {
    final arabic = [for (final v in voices) if (isArabic(v)) v];
    if (arabic.isEmpty) return null;
    final anyMale = arabic.any(looksMale);
    arabic.sort((a, b) => score(b, anyMale: anyMale).compareTo(score(a, anyMale: anyMale)));
    return arabic.first;
  }

  static String label(DetectedVoice voice) {
    final tags = <String>[
      if (isEgyptian(voice)) 'مصري',
      if (looksMale(voice)) 'رجل' else if (looksFemale(voice)) 'امرأة',
    ];
    if (tags.isEmpty) return voice.name;
    return '${voice.name} (${tags.join(' - ')})';
  }
}

class _QueuedSpeech {
  _QueuedSpeech(this.key, this.text);
  final String key;
  final String text;
}

/// Device-local spoken order alerts. One utterance at a time.
class VoiceNotificationService extends ChangeNotifier {
  VoiceNotificationService._();

  static final VoiceNotificationService instance = VoiceNotificationService._();

  static const modeKey = 'voice_alert_mode_v1';
  static const rateKey = 'voice_alert_rate_v1';
  static const pitchKey = 'voice_alert_pitch_v1';
  static const chimeKey = 'voice_alert_chime_v1';
  static const voiceKey = 'voice_alert_voice_v1';
  static const hubVoiceKey = 'voice_alert_hub_tts_v1';
  static const prepStartKey = 'voice_alert_prep_start_v1';

  static const hubVoiceId = 'ar-EG-ShakirNeural';
  static const maxQueue = 6;
  static const dedupeWindow = Duration(seconds: 3);

  final VoiceSpeechEngine speech = VoiceSpeechEngine();
  final List<_QueuedSpeech> _queue = [];
  final Map<String, DateTime> _recent = {};

  VoiceAlertMode mode = VoiceAlertMode.voice;
  double rate = 1.0;
  double pitch = 0.90;
  bool chimeBeforeSpeech = true;
  bool useHubVoice = false;
  bool announcePrepStart = false;
  String? selectedVoiceId;
  var speaking = false;
  var needsUnlock = false;
  var _loaded = false;
  var _draining = false;
  var _stopRequested = false;

  List<DetectedVoice> get arabicVoices => [
        for (final voice in speech.voices())
          if (ArabicVoicePicker.isArabic(voice)) voice,
      ];

  DetectedVoice? get activeVoice {
    final voices = speech.voices();
    if (selectedVoiceId != null) {
      for (final voice in voices) {
        if (voice.id == selectedVoiceId) return voice;
      }
    }
    return ArabicVoicePicker.best(voices);
  }

  Future<void> load() async {
    if (_loaded) return;
    _loaded = true;
    try {
      final prefs = await SharedPreferences.getInstance();
      mode = switch (prefs.getString(modeKey)) {
        'beep' => VoiceAlertMode.beep,
        'mute' => VoiceAlertMode.mute,
        _ => VoiceAlertMode.voice,
      };
      rate = (prefs.getDouble(rateKey) ?? 1.0).clamp(0.75, 1.4);
      pitch = (prefs.getDouble(pitchKey) ?? _defaultPitch()).clamp(0.7, 1.15);
      chimeBeforeSpeech = prefs.getBool(chimeKey) ?? true;
      useHubVoice = prefs.getBool(hubVoiceKey) ?? false;
      announcePrepStart = prefs.getBool(prepStartKey) ?? false;
      selectedVoiceId = prefs.getString(voiceKey);
    } catch (_) {}
    await speech.init();
    _applyVoiceDefaults();
    notifyListeners();
  }

  double _defaultPitch() {
    final best = ArabicVoicePicker.best(speech.voices());
    if (best != null && ArabicVoicePicker.looksMale(best)) return 0.90;
    return 0.80;
  }

  void _applyVoiceDefaults() {
    if (selectedVoiceId != null) return;
    final best = ArabicVoicePicker.best(speech.voices());
    if (best == null) return;
    selectedVoiceId = best.id;
  }

  Future<void> _save() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(modeKey, mode.name);
      await prefs.setDouble(rateKey, rate);
      await prefs.setDouble(pitchKey, pitch);
      await prefs.setBool(chimeKey, chimeBeforeSpeech);
      await prefs.setBool(hubVoiceKey, useHubVoice);
      await prefs.setBool(prepStartKey, announcePrepStart);
      if (selectedVoiceId == null) {
        await prefs.remove(voiceKey);
      } else {
        await prefs.setString(voiceKey, selectedVoiceId!);
      }
    } catch (_) {}
  }

  void unlock() {
    AppSoundService.instance.unlock();
    speech.unlock();
    needsUnlock = false;
    notifyListeners();
  }

  Future<void> setMode(VoiceAlertMode next) async {
    mode = next;
    if (next != VoiceAlertMode.voice) stop();
    notifyListeners();
    await _save();
  }

  Future<void> setRate(double value) async {
    rate = value.clamp(0.75, 1.4);
    notifyListeners();
    await _save();
  }

  Future<void> setPitch(double value) async {
    pitch = value.clamp(0.7, 1.15);
    notifyListeners();
    await _save();
  }

  Future<void> setChime(bool value) async {
    chimeBeforeSpeech = value;
    notifyListeners();
    await _save();
  }

  Future<void> setVoice(String? id) async {
    selectedVoiceId = id;
    notifyListeners();
    await _save();
  }

  Future<void> setUseHubVoice(bool value) async {
    useHubVoice = value;
    notifyListeners();
    await _save();
  }

  Future<void> setAnnouncePrepStart(bool value) async {
    announcePrepStart = value;
    notifyListeners();
    await _save();
  }

  /// Enqueue a spoken alert. [force] skips mode checks for «تجربة الصوت».
  void announce(String text, {String? eventKey, bool force = false}) {
    final line = text.trim();
    if (line.isEmpty) return;
    if (!force && mode == VoiceAlertMode.mute) return;
    if (!force && mode == VoiceAlertMode.beep) {
      AppSoundService.instance.playBeep();
      return;
    }
    final key = (eventKey ?? line).trim();
    final now = DateTime.now();
    _recent.removeWhere((_, at) => now.difference(at) > dedupeWindow);
    final last = _recent[key];
    if (last != null && now.difference(last) < dedupeWindow) return;
    _recent[key] = now;
    if (_queue.length >= maxQueue) _queue.removeAt(0);
    _queue.add(_QueuedSpeech(key, line));
    unawaited(_drain());
  }

  Future<void> testVoice() async {
    unlock();
    announce(
      OrderVoiceAnnouncementFormatter.testSample,
      eventKey: 'voice-test-${DateTime.now().millisecondsSinceEpoch}',
      force: true,
    );
  }

  void stop() {
    _stopRequested = true;
    _queue.clear();
    speech.stop();
    speaking = false;
    notifyListeners();
  }

  Future<void> _drain() async {
    if (_draining) return;
    _draining = true;
    _stopRequested = false;
    try {
      while (_queue.isNotEmpty && !_stopRequested) {
        final next = _queue.removeAt(0);
        speaking = true;
        notifyListeners();
        if (chimeBeforeSpeech) {
          AppSoundService.instance.playBeep();
          await Future<void>.delayed(const Duration(milliseconds: 240));
        }
        if (_stopRequested) break;
        final spoke = await _speakLine(next.text);
        if (!spoke && !speech.unlocked) {
          needsUnlock = true;
          notifyListeners();
        }
      }
    } finally {
      speaking = false;
      _draining = false;
      notifyListeners();
    }
  }

  Future<bool> _speakLine(String text) async {
    if (useHubVoice && HubApi.instance.usable) {
      final bytes = await _fetchHubAudio(text);
      if (bytes != null && bytes.isNotEmpty) {
        try {
          await speech.playMpeg(bytes);
          return true;
        } catch (error) {
          debugPrint('hub tts playback failed: $error');
        }
      }
    }
    if (!speech.supported) {
      AppSoundService.instance.playBeep();
      return false;
    }
    final voice = activeVoice;
    final lang = (voice?.lang.trim().isNotEmpty ?? false) ? voice!.lang : 'ar-EG';
    try {
      await speech.speak(
        text: text,
        lang: lang.toLowerCase().startsWith('ar') ? lang : 'ar-EG',
        rate: rate,
        pitch: pitch,
        voiceId: voice?.id,
      );
      return speech.unlocked || speech.supported;
    } catch (error) {
      debugPrint('speech failed: $error');
      return false;
    }
  }

  Future<Uint8List?> _fetchHubAudio(String text) async {
    try {
      final bytes = await HubApi.instance.getBytes(
        '/api/tts?text=${Uri.encodeQueryComponent(text)}&voice=$hubVoiceId',
        timeout: const Duration(seconds: 3),
      );
      if (bytes == null || bytes.length < 32) return null;
      return bytes;
    } catch (error) {
      debugPrint('hub tts unavailable: $error');
      return null;
    }
  }
}
