import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';

import '../core/audio/app_sound_service.dart';
import '../core/backend/hub_backend.dart';
import 'order_voice_announcement_formatter.dart';
import 'voice_speech.dart';

enum VoiceAlertMode { voice, beep, mute }

enum VoiceEngine { elevenLabs, hub, browser }

/// Picks a verified Arabic male browser voice. Female voices are never used.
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

  static const femaleHints = <String>[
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
    'amira',
    'rana',
    'layla',
    'noura',
    'sana',
    'female',
    'امرأة',
    'أنثى',
  ];

  static bool isArabic(DetectedVoice voice) {
    final lang = voice.lang.toLowerCase();
    final name = voice.name.toLowerCase();
    return lang.startsWith('ar') ||
        name.contains('arabic') ||
        name.contains('عرب');
  }

  static bool looksFemale(DetectedVoice voice) {
    final hay = '${voice.name} ${voice.id}'.toLowerCase();
    return femaleHints.any(hay.contains);
  }

  static bool looksMale(DetectedVoice voice) {
    if (looksFemale(voice)) return false;
    final hay = '${voice.name} ${voice.id}'.toLowerCase();
    return _maleHints.any(hay.contains);
  }

  static bool isEgyptian(DetectedVoice voice) =>
      voice.lang.toLowerCase().startsWith('ar-eg') ||
      voice.name.toLowerCase().contains('egypt');

  static int score(DetectedVoice voice) {
    if (!isArabic(voice) || !looksMale(voice)) return -1;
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
    return score;
  }

  /// Null when the browser has no verified Arabic male voice.
  static DetectedVoice? best(List<DetectedVoice> voices) {
    final males = [
      for (final voice in voices)
        if (isArabic(voice) && looksMale(voice)) voice,
    ];
    if (males.isEmpty) return null;
    males.sort((a, b) => score(b).compareTo(score(a)));
    return males.first;
  }

  static String label(DetectedVoice voice) {
    final tags = <String>[
      if (isEgyptian(voice)) 'مصري',
      'رجل',
    ];
    return '${voice.name} (${tags.join(' - ')})';
  }
}

class _QueuedSpeech {
  _QueuedSpeech(this.key, this.text, {this.reportErrors = false});
  final String key;
  final String text;
  final bool reportErrors;
}

/// Device-local spoken order alerts. One utterance at a time. Never female.
class VoiceNotificationService extends ChangeNotifier {
  VoiceNotificationService._();

  static final VoiceNotificationService instance = VoiceNotificationService._();

  static const modeKey = 'voice_alert_mode_v1';
  static const rateKey = 'voice_alert_rate_v1';
  static const chimeKey = 'voice_alert_chime_v1';
  static const voiceKey = 'voice_alert_voice_v1';
  static const engineKey = 'voice_alert_engine_v1';
  static const prepStartKey = 'voice_alert_prep_start_v1';
  static const orderNumberKey = 'voice_alert_order_number_v1';
  static const maleOnlyKey = 'voice_alert_male_only_v1';
  static const elevenVoiceKey = 'voice_alert_eleven_voice_v1';
  static const elevenKeyKey = 'voice_alert_eleven_key_v1';
  static const elevenModelKey = 'voice_alert_eleven_model_v1';

  static const defaultElevenVoiceId = 'j8wyJ8v7bFg37O0sIkVe';
  static const hubVoiceId = 'ar-EG-ShakirNeural';
  static const flashModel = 'eleven_flash_v2_5';
  static const richModel = 'eleven_multilingual_v2';
  static const maxQueue = 6;
  static const dedupeWindow = Duration(seconds: 3);

  static const missingMaleVoiceNotice =
      'المتصفح الحالي لا يحتوي على صوت عربي رجالي (فقط Hoda النسائي). للحصول على صوت راجل:\n'
      '1) أدخل مفتاح ElevenLabs API أعلاه (الصوت جاهز: j8wyJ8v7bFg37O0sIkVe)\n'
      '2) أو شغّل السيرفر المحلي مع pip install edge-tts (صوت مصري مجاني)\n'
      '3) أو افتح النظام من متصفح Microsoft Edge (يحتوي صوت شاكر المصري تلقائياً)';

  final VoiceSpeechEngine speech = VoiceSpeechEngine();
  final List<_QueuedSpeech> _queue = [];
  final Map<String, DateTime> _recent = {};
  final Map<String, Uint8List> _audioCache = {};

  VoiceAlertMode mode = VoiceAlertMode.voice;
  VoiceEngine engine = VoiceEngine.elevenLabs;
  double rate = 1.0;
  bool chimeBeforeSpeech = true;
  bool announcePrepStart = false;
  bool includeOrderNumberInVoice = false;
  bool maleOnly = true;
  String elevenLabsVoiceId = defaultElevenVoiceId;
  String elevenLabsApiKey = '';
  String elevenLabsModel = flashModel;
  String? selectedVoiceId;
  var speaking = false;
  var needsUnlock = false;
  String? lastError;
  var _loaded = false;
  var _draining = false;
  var _stopRequested = false;

  bool get hubElevenLabsConfigured =>
      HubApi.instance.lastHealth?.ttsElevenLabsConfigured == true;

  bool get hubEdgeAvailable =>
      HubApi.instance.lastHealth?.ttsEdgeAvailable == true ||
      HubApi.instance.lastHealth?.ttsAvailable == true;

  bool get elevenLabsReady =>
      elevenLabsApiKey.trim().isNotEmpty ||
      (HubApi.instance.usable && hubElevenLabsConfigured);

  List<DetectedVoice> get maleArabicVoices => [
        for (final voice in speech.voices())
          if (ArabicVoicePicker.isArabic(voice) &&
              ArabicVoicePicker.looksMale(voice))
            voice,
      ];

  DetectedVoice? get activeMaleVoice {
    final voices = maleArabicVoices;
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
      engine = switch (prefs.getString(engineKey)) {
        'hub' => VoiceEngine.hub,
        'browser' => VoiceEngine.browser,
        _ => VoiceEngine.elevenLabs,
      };
      rate = (prefs.getDouble(rateKey) ?? 1.0).clamp(0.75, 1.4);
      chimeBeforeSpeech = prefs.getBool(chimeKey) ?? true;
      announcePrepStart = prefs.getBool(prepStartKey) ?? false;
      includeOrderNumberInVoice = prefs.getBool(orderNumberKey) ?? false;
      maleOnly = prefs.getBool(maleOnlyKey) ?? true;
      elevenLabsVoiceId =
          (prefs.getString(elevenVoiceKey) ?? defaultElevenVoiceId).trim();
      if (elevenLabsVoiceId.isEmpty) {
        elevenLabsVoiceId = defaultElevenVoiceId;
      }
      elevenLabsApiKey = prefs.getString(elevenKeyKey) ?? '';
      elevenLabsModel = prefs.getString(elevenModelKey) == richModel
          ? richModel
          : flashModel;
      selectedVoiceId = prefs.getString(voiceKey);
    } catch (_) {}
    await speech.init();
    _dropFemaleSelection();
    notifyListeners();
    if (HubApi.instance.enabled) {
      unawaited(HubApi.instance.loadToken().then((_) async {
        await HubApi.instance.health();
        notifyListeners();
      }));
    }
  }

  void _dropFemaleSelection() {
    final id = selectedVoiceId;
    if (id == null) return;
    for (final voice in speech.voices()) {
      if (voice.id == id && ArabicVoicePicker.looksFemale(voice)) {
        selectedVoiceId = null;
        return;
      }
    }
  }

  Future<void> _save() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(modeKey, mode.name);
      await prefs.setString(engineKey, engine.name);
      await prefs.setDouble(rateKey, rate);
      await prefs.setBool(chimeKey, chimeBeforeSpeech);
      await prefs.setBool(prepStartKey, announcePrepStart);
      await prefs.setBool(orderNumberKey, includeOrderNumberInVoice);
      await prefs.setBool(maleOnlyKey, maleOnly);
      await prefs.setString(elevenVoiceKey, elevenLabsVoiceId);
      await prefs.setString(elevenKeyKey, elevenLabsApiKey);
      await prefs.setString(elevenModelKey, elevenLabsModel);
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

  Future<void> setEngine(VoiceEngine next) async {
    engine = next;
    notifyListeners();
    await _save();
  }

  Future<void> setRate(double value) async {
    rate = value.clamp(0.75, 1.4);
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
    _dropFemaleSelection();
    notifyListeners();
    await _save();
  }

  Future<void> setAnnouncePrepStart(bool value) async {
    announcePrepStart = value;
    notifyListeners();
    await _save();
  }

  Future<void> setIncludeOrderNumber(bool value) async {
    includeOrderNumberInVoice = value;
    notifyListeners();
    await _save();
  }

  Future<void> setElevenLabsVoiceId(String value) async {
    final next = value.trim();
    elevenLabsVoiceId = next.isEmpty ? defaultElevenVoiceId : next;
    notifyListeners();
    await _save();
  }

  Future<void> setElevenLabsApiKey(String value) async {
    elevenLabsApiKey = value.trim();
    notifyListeners();
    await _save();
  }

  Future<void> setElevenLabsModel(String value) async {
    elevenLabsModel = value == richModel ? richModel : flashModel;
    notifyListeners();
    await _save();
  }

  /// Enqueue a spoken alert. [force] skips mode checks for «تجربة الصوت».
  void announce(
    String text, {
    String? eventKey,
    bool force = false,
    bool reportErrors = false,
  }) {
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
    if (!force && last != null && now.difference(last) < dedupeWindow) return;
    _recent[key] = now;
    if (_queue.length >= maxQueue) _queue.removeAt(0);
    _queue.add(_QueuedSpeech(key, line, reportErrors: reportErrors));
    unawaited(_drain());
  }

  Future<void> testVoice() async {
    unlock();
    lastError = null;
    if (engine == VoiceEngine.elevenLabs && !elevenLabsReady) {
      lastError =
          'مفتاح ElevenLabs غير موجود. أدخله في إعدادات الإذاعة الصوتية.';
    }
    announce(
      OrderVoiceAnnouncementFormatter.testSample,
      eventKey: 'voice-test-${DateTime.now().millisecondsSinceEpoch}',
      force: true,
      reportErrors: true,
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
        final spoke = await _speakLine(next.text, reportErrors: next.reportErrors);
        if (!spoke) {
          AppSoundService.instance.playBeep();
          if (!speech.unlocked) needsUnlock = true;
          notifyListeners();
        }
      }
    } finally {
      speaking = false;
      _draining = false;
      notifyListeners();
    }
  }

  Future<bool> _speakLine(String text, {required bool reportErrors}) async {
    final missingElevenKey = reportErrors &&
        engine == VoiceEngine.elevenLabs &&
        !elevenLabsReady;
    lastError = missingElevenKey
        ? 'مفتاح ElevenLabs غير موجود. أدخله في إعدادات الإذاعة الصوتية.'
        : null;
    final order = <VoiceEngine>[
      engine,
      if (engine != VoiceEngine.elevenLabs) VoiceEngine.elevenLabs,
      if (engine != VoiceEngine.hub) VoiceEngine.hub,
      if (engine != VoiceEngine.browser) VoiceEngine.browser,
    ];
    // Selected engine first, then the male-only fallback chain.
    for (final candidate in order) {
      if (candidate == VoiceEngine.elevenLabs && elevenLabsReady) {
        final played = await _playElevenLabs(text, reportErrors: reportErrors);
        if (played) return true;
        if (reportErrors && lastError != null && engine == VoiceEngine.elevenLabs) {
          return false;
        }
      } else if (candidate == VoiceEngine.hub && HubApi.instance.usable) {
        final bytes = await _fetchHubEdge(text);
        if (await _playBytes(bytes)) return true;
      } else if (candidate == VoiceEngine.browser) {
        if (await _speakBrowserMale(text)) return true;
      }
    }
    lastError ??= missingMaleVoiceNotice;
    if (reportErrors) notifyListeners();
    return false;
  }

  Future<bool> _playElevenLabs(String text, {required bool reportErrors}) async {
    final cacheKey =
        'eleven|$elevenLabsVoiceId|$elevenLabsModel|$text';
    final cached = _audioCache[cacheKey];
    if (cached != null) return _playBytes(cached);

    Uint8List? bytes;
    if (HubApi.instance.usable) {
      bytes = await _postHubElevenLabs(text);
    }
    if ((bytes == null || bytes.isEmpty) && elevenLabsApiKey.trim().isNotEmpty) {
      bytes = await _postElevenLabsDirect(text, reportErrors: reportErrors);
    }
    if (bytes == null || bytes.length < 32) {
      if (reportErrors && lastError == null) {
        lastError = elevenLabsApiKey.trim().isEmpty && !hubElevenLabsConfigured
            ? 'مفتاح ElevenLabs غير موجود. أدخله في إعدادات الإذاعة الصوتية.'
            : 'تعذّر توليد صوت ElevenLabs. تحقق من المفتاح أو الرصيد.';
      }
      return false;
    }
    _audioCache[cacheKey] = bytes;
    return _playBytes(bytes);
  }

  Future<Uint8List?> _postHubElevenLabs(String text) async {
    try {
      return await HubApi.instance.postForBytes(
        '/api/tts/elevenlabs',
        {
          'text': text,
          'voice_id': elevenLabsVoiceId,
          'model_id': elevenLabsModel,
        },
        timeout: const Duration(seconds: 8),
      );
    } catch (error) {
      debugPrint('hub elevenlabs failed: $error');
      return null;
    }
  }

  Future<Uint8List?> _postElevenLabsDirect(
    String text, {
    required bool reportErrors,
  }) async {
    try {
      final response = await http
          .post(
            Uri.parse(
              'https://api.elevenlabs.io/v1/text-to-speech/$elevenLabsVoiceId',
            ),
            headers: {
              'xi-api-key': elevenLabsApiKey,
              'Content-Type': 'application/json',
              'Accept': 'audio/mpeg',
            },
            body: jsonEncode({
              'text': text,
              'model_id': elevenLabsModel,
              'voice_settings': {
                'stability': 0.55,
                'similarity_boost': 0.78,
                'style': 0.2,
                'use_speaker_boost': true,
              },
            }),
          )
          .timeout(const Duration(seconds: 8));
      if (response.statusCode >= 200 && response.statusCode < 300) {
        return response.bodyBytes;
      }
      if (reportErrors) {
        lastError = response.statusCode == 401
            ? 'مفتاح ElevenLabs غير صالح.'
            : response.statusCode == 429
                ? 'رصيد ElevenLabs غير كافٍ أو تم تجاوز الحد.'
                : 'تعذّر توليد صوت ElevenLabs (${response.statusCode}).';
      }
      return null;
    } catch (error) {
      debugPrint('elevenlabs direct failed: $error');
      if (reportErrors) {
        lastError = 'تعذّر الاتصال بـ ElevenLabs من المتصفح.';
      }
      return null;
    }
  }

  Future<Uint8List?> _fetchHubEdge(String text) async {
    final cacheKey = 'edge|$hubVoiceId|$text';
    final cached = _audioCache[cacheKey];
    if (cached != null) return cached;
    try {
      final bytes = await HubApi.instance.getBytes(
        '/api/tts?text=${Uri.encodeQueryComponent(text)}&voice=$hubVoiceId',
        timeout: const Duration(seconds: 3),
      );
      if (bytes == null || bytes.length < 32) return null;
      _audioCache[cacheKey] = bytes;
      return bytes;
    } catch (error) {
      debugPrint('hub tts unavailable: $error');
      return null;
    }
  }

  Future<bool> _playBytes(Uint8List? bytes) async {
    if (bytes == null || bytes.isEmpty) return false;
    try {
      await speech.playMpeg(bytes, playbackRate: rate);
      return true;
    } catch (error) {
      debugPrint('tts playback failed: $error');
      return false;
    }
  }

  Future<bool> _speakBrowserMale(String text) async {
    final voice = activeMaleVoice;
    if (voice == null || ArabicVoicePicker.looksFemale(voice)) return false;
    if (!speech.supported) return false;
    try {
      await speech.speak(
        text: text,
        lang: voice.lang.toLowerCase().startsWith('ar') ? voice.lang : 'ar-EG',
        rate: rate,
        pitch: 0.9,
        voiceId: voice.id,
      );
      return true;
    } catch (error) {
      debugPrint('male browser speech failed: $error');
      return false;
    }
  }
}
