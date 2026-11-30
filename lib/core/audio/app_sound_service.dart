import 'dart:async';

import 'package:audioplayers/audioplayers.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import 'web_audio_sfx.dart';

/// Bundled SFX in `assets/sounds/` (`<baseName>.mp3` / `.wav` / `.ogg`).
///
/// Customer cart / order-confirm sounds are intentionally absent — those
/// flows use [HapticFeedback] only.
enum AppSound {
  /// Short rapid SFX — native pool + lowLatency; web uses fresh BufferSources.
  wheelTick('wheel_tick', burst: true, minGapMs: 75),
  scratchTick('scratch_tick', burst: true, minGapMs: 130),
  coinCollect('coin_collect', burst: true, minGapMs: 90),
  beep('beep', burst: true, minGapMs: 80),

  /// Longer one-shots / alerts — media player on native.
  winFanfare('win_fanfare', burst: false, minGapMs: 0),
  newOrder('new_order', burst: false, minGapMs: 0),
  acceptOrder('accept_order', burst: false, minGapMs: 0);

  const AppSound(this.baseName, {required this.burst, required this.minGapMs});

  final String baseName;
  final bool burst;
  final int minGapMs;
}

/// Reliable cross-platform SFX:
/// - **Web:** Web Audio API (decode once → fresh `AudioBufferSourceNode`).
/// - **Mobile:** small `AudioPlayer` pools; always `stop`/`seek(0)` before play.
class AppSoundService {
  AppSoundService._();

  static final AppSoundService instance = AppSoundService._();

  static const _poolSize = 4;
  static const _minAudioBytes = 256;

  /// Media stream, no focus grab — overlapping game SFX must not duck haptics.
  static final AudioContext audioContext = AudioContext(
    android: const AudioContextAndroid(
      isSpeakerphoneOn: false,
      stayAwake: false,
      contentType: AndroidContentType.sonification,
      usageType: AndroidUsageType.assistanceSonification,
      audioFocus: AndroidAudioFocus.none,
    ),
    iOS: AudioContextIOS(category: AVAudioSessionCategory.ambient),
  );

  /// Clearer channel for staff order alerts (`new_order` / `accept_order`).
  static final AudioContext alertAudioContext = AudioContext(
    android: const AudioContextAndroid(
      isSpeakerphoneOn: false,
      stayAwake: false,
      contentType: AndroidContentType.sonification,
      usageType: AndroidUsageType.notificationEvent,
      audioFocus: AndroidAudioFocus.gainTransientMayDuck,
    ),
    iOS: AudioContextIOS(category: AVAudioSessionCategory.playback),
  );

  final _assets = <AppSound, String>{};
  final _pools = <AppSound, List<AudioPlayer>>{};
  final _modes = <AppSound, PlayerMode>{};
  final _cursor = <AppSound, int>{};
  final _lastPlayed = <AppSound, int>{};
  final _clock = Stopwatch()..start();

  AudioPlayer? _loopPlayer;
  AppSound? _loopingSound;
  Future<void>? _initFuture;

  Future<void> init() => _initFuture ??= _init();

  Future<void> _init() async {
    // Resolve every bundled asset path first (shared by web + native).
    for (final sound in AppSound.values) {
      try {
        _assets[sound] = await _resolveSoundAsset(sound.baseName);
      } catch (error) {
        debugPrint('AppSoundService: resolve ${sound.baseName} failed: $error');
      }
    }

    if (kIsWeb) {
      await _initWeb();
      return;
    }
    await _initNative();
  }

  Future<void> _initWeb() async {
    final paths = <String, String>{
      for (final e in _assets.entries) e.key.baseName: e.value,
    };
    await WebAudioSfx.instance.init(paths);
  }

  Future<void> _initNative() async {
    try {
      await AudioPlayer.global.setAudioContext(audioContext);
    } catch (error) {
      debugPrint('AppSoundService: setAudioContext skipped: $error');
    }
    for (final sound in AppSound.values) {
      if (!_assets.containsKey(sound)) continue;
      try {
        await _createPlayers(sound);
      } catch (error) {
        debugPrint('AppSoundService: warm-up ${sound.baseName} failed: $error');
      }
    }
  }

  /// Call from the first user gesture (any tap) so web autoplay unlocks.
  void unlock() {
    if (kIsWeb) {
      WebAudioSfx.instance.unlock();
    }
  }

  Future<String> _resolveSoundAsset(String baseName) async {
    for (final extension in const ['mp3', 'wav', 'ogg']) {
      final path = 'sounds/$baseName.$extension';
      try {
        final data = await rootBundle.load('assets/$path');
        if (data.lengthInBytes >= _minAudioBytes) return path;
      } catch (_) {}
    }
    return 'sounds/$baseName.mp3';
  }

  bool _isAlert(AppSound sound) =>
      sound == AppSound.newOrder || sound == AppSound.acceptOrder;

  Future<void> _createPlayers(AppSound sound) async {
    final alert = _isAlert(sound);
    final effectiveMode =
        sound.burst ? PlayerMode.lowLatency : PlayerMode.mediaPlayer;
    final count = sound.burst ? _poolSize : 1;
    final old = _pools.remove(sound);
    if (old != null) {
      for (final player in old) {
        unawaited(player.dispose());
      }
    }
    final players = <AudioPlayer>[];
    for (var i = 0; i < count; i++) {
      final player = AudioPlayer();
      await player.setPlayerMode(effectiveMode);
      await player.setReleaseMode(ReleaseMode.stop);
      await player.setVolume(1.0);
      if (alert) {
        try {
          await player.setAudioContext(alertAudioContext);
        } catch (_) {}
      }
      try {
        await player.setSource(AssetSource(_assets[sound]!));
      } catch (error) {
        debugPrint('AppSoundService: preload ${sound.baseName} failed: $error');
      }
      players.add(player);
    }
    _pools[sound] = players;
    _modes[sound] = effectiveMode;
    _cursor[sound] = 0;
  }

  Future<void> play(AppSound sound) async {
    final now = _clock.elapsedMilliseconds;
    final last = _lastPlayed[sound];
    if (last != null && now - last < sound.minGapMs) return;
    _lastPlayed[sound] = now;

    try {
      await init();
      if (kIsWeb) {
        WebAudioSfx.instance.unlock();
        WebAudioSfx.instance.play(sound.baseName);
        return;
      }
      if (!_pools.containsKey(sound)) {
        _assets[sound] ??= await _resolveSoundAsset(sound.baseName);
        await _createPlayers(sound);
      }
      await _startNative(sound);
    } catch (error, stack) {
      debugPrint('AppSoundService: play ${sound.baseName} failed: $error');
      if (!kIsWeb &&
          sound.burst &&
          _modes[sound] == PlayerMode.lowLatency) {
        try {
          // Rebuild pool in media mode and retry once.
          final old = _pools.remove(sound);
          if (old != null) {
            for (final p in old) {
              unawaited(p.dispose());
            }
          }
          final players = <AudioPlayer>[];
          for (var i = 0; i < _poolSize; i++) {
            final player = AudioPlayer();
            await player.setPlayerMode(PlayerMode.mediaPlayer);
            await player.setReleaseMode(ReleaseMode.stop);
            await player.setVolume(1.0);
            try {
              await player.setSource(AssetSource(_assets[sound]!));
            } catch (_) {}
            players.add(player);
          }
          _pools[sound] = players;
          _modes[sound] = PlayerMode.mediaPlayer;
          _cursor[sound] = 0;
          await _startNative(sound);
        } catch (retryError) {
          debugPrint(
            'AppSoundService: fallback ${sound.baseName} failed: '
            '$retryError\n$stack',
          );
        }
      }
    }
  }

  Future<void> _startNative(AppSound sound) async {
    final players = _pools[sound];
    if (players == null || players.isEmpty) return;
    final index = (_cursor[sound] ?? 0) % players.length;
    _cursor[sound] = index + 1;
    final player = players[index];
    final asset = _assets[sound];
    if (asset == null) return;

    try {
      await player.stop();
    } catch (_) {}
    try {
      await player.seek(Duration.zero);
    } catch (_) {}

    try {
      await player.resume();
    } catch (_) {
      // Source missing / player cold — full play path.
      await player.play(AssetSource(asset), volume: 1.0);
    }
  }

  /// Loop `new_order` until [stopLoop] (staff pending-order alarm).
  Future<void> playNewOrderLoop() async {
    try {
      await init();
      if (kIsWeb) {
        WebAudioSfx.instance.unlock();
        WebAudioSfx.instance.playLoop(AppSound.newOrder.baseName);
        _loopingSound = AppSound.newOrder;
        return;
      }
      await stopLoop();
      final asset = _assets[AppSound.newOrder] ??
          await _resolveSoundAsset(AppSound.newOrder.baseName);
      _assets[AppSound.newOrder] = asset;
      final player = AudioPlayer();
      await player.setPlayerMode(PlayerMode.mediaPlayer);
      await player.setReleaseMode(ReleaseMode.loop);
      await player.setVolume(1.0);
      try {
        await player.setAudioContext(alertAudioContext);
      } catch (_) {}
      await player.play(AssetSource(asset), volume: 1.0);
      _loopPlayer = player;
      _loopingSound = AppSound.newOrder;
    } catch (error) {
      debugPrint('AppSoundService: new_order loop failed: $error');
    }
  }

  Future<void> stopLoop() async {
    if (kIsWeb) {
      WebAudioSfx.instance.stopLoop();
      _loopingSound = null;
      return;
    }
    final player = _loopPlayer;
    _loopPlayer = null;
    _loopingSound = null;
    if (player == null) return;
    try {
      await player.stop();
    } catch (_) {}
    try {
      await player.dispose();
    } catch (_) {}
  }

  bool get isLooping => _loopingSound != null;

  void playWinFanfare() => unawaited(play(AppSound.winFanfare));

  void playCoinCollect() => unawaited(play(AppSound.coinCollect));

  void playWheelTick() => unawaited(play(AppSound.wheelTick));

  void playScratchTick() => unawaited(play(AppSound.scratchTick));

  void playBeep() => unawaited(play(AppSound.beep));

  void playAcceptOrder() => unawaited(play(AppSound.acceptOrder));

  /// One-shot new-order chime (bell unmute confirmation).
  void playNewOrderChime() => unawaited(play(AppSound.newOrder));

  Future<void> dispose() async {
    await stopLoop();
    if (kIsWeb) {
      WebAudioSfx.instance.dispose();
    }
    for (final players in _pools.values) {
      for (final player in players) {
        await player.dispose();
      }
    }
    _pools.clear();
    _cursor.clear();
    _modes.clear();
    _lastPlayed.clear();
    _initFuture = null;
  }
}
