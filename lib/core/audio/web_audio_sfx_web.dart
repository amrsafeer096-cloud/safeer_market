import 'dart:async';
import 'dart:js_interop';
import 'dart:typed_data';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:web/web.dart' as web;

/// Browser Web Audio API player via `package:web` (dart:html AudioContext was
/// removed in recent Flutter/Dart SDKs). Decode once, fire a fresh
/// [web.AudioBufferSourceNode] per play so rapid overlapping SFX never stall.
class WebAudioSfx {
  WebAudioSfx._();
  static final WebAudioSfx instance = WebAudioSfx._();

  web.AudioContext? _ctx;
  final _buffers = <String, web.AudioBuffer>{};
  web.AudioBufferSourceNode? _loopSource;
  var _unlocked = false;
  Future<void>? _initFuture;
  JSFunction? _unlockListener;

  bool get isReady => _buffers.isNotEmpty && _ctx != null;

  Future<void> init(Map<String, String> assetPaths) =>
      _initFuture ??= _doInit(assetPaths);

  Future<void> _doInit(Map<String, String> assetPaths) async {
    try {
      _ctx ??= web.AudioContext();
    } catch (error) {
      debugPrint('WebAudioSfx: AudioContext failed: $error');
      return;
    }
    for (final entry in assetPaths.entries) {
      try {
        final data = await rootBundle.load('assets/${entry.value}');
        final bytes = Uint8List.view(
          data.buffer,
          data.offsetInBytes,
          data.lengthInBytes,
        );
        // Copy so decodeAudioData always gets a clean 0-offset buffer.
        final copy = Uint8List.fromList(bytes);
        final buffer = await _decode(copy);
        if (buffer != null) {
          _buffers[entry.key] = buffer;
        }
      } catch (error) {
        debugPrint('WebAudioSfx: decode ${entry.key} failed: $error');
      }
    }
    _installUnlockListeners();
  }

  Future<web.AudioBuffer?> _decode(Uint8List bytes) async {
    final ctx = _ctx;
    if (ctx == null) return null;
    try {
      final promise = ctx.decodeAudioData(bytes.buffer.toJS);
      return await promise.toDart;
    } catch (error) {
      debugPrint('WebAudioSfx: decodeAudioData failed: $error');
      return null;
    }
  }

  void _installUnlockListeners() {
    if (_unlockListener != null) return;
    void onGesture(web.Event _) {
      unlock();
      if (_unlocked) {
        final listener = _unlockListener;
        if (listener == null) return;
        web.document.removeEventListener('pointerdown', listener);
        web.document.removeEventListener('touchstart', listener);
        web.document.removeEventListener('click', listener);
        web.document.removeEventListener('keydown', listener);
        _unlockListener = null;
      }
    }

    _unlockListener = onGesture.toJS;
    final listener = _unlockListener!;
    web.document.addEventListener('pointerdown', listener);
    web.document.addEventListener('touchstart', listener);
    web.document.addEventListener('click', listener);
    web.document.addEventListener('keydown', listener);
  }

  void unlock() {
    final ctx = _ctx;
    if (ctx == null) return;
    try {
      if (ctx.state == 'suspended') {
        unawaited(ctx.resume().toDart);
      }
      _unlocked = true;
    } catch (error) {
      debugPrint('WebAudioSfx: resume failed: $error');
    }
  }

  Future<void> _ensureRunning() async {
    final ctx = _ctx;
    if (ctx == null) return;
    try {
      if (ctx.state == 'suspended') {
        await ctx.resume().toDart;
      }
    } catch (_) {}
  }

  void play(String key, {double volume = 1.0}) {
    unawaited(_playOnce(key, volume: volume));
  }

  Future<void> _playOnce(String key, {double volume = 1.0}) async {
    final ctx = _ctx;
    final buffer = _buffers[key];
    if (ctx == null || buffer == null) return;
    try {
      await _ensureRunning();
      final source = ctx.createBufferSource();
      source.buffer = buffer;
      final gain = ctx.createGain();
      gain.gain.value = volume.clamp(0.0, 1.0);
      source.connect(gain);
      gain.connect(ctx.destination);
      source.start(0);
    } catch (error) {
      debugPrint('WebAudioSfx: play $key failed: $error');
    }
  }

  void playLoop(String key, {double volume = 1.0}) {
    unawaited(_startLoop(key, volume: volume));
  }

  Future<void> _startLoop(String key, {double volume = 1.0}) async {
    final ctx = _ctx;
    final buffer = _buffers[key];
    if (ctx == null || buffer == null) return;
    try {
      stopLoop();
      await _ensureRunning();
      final source = ctx.createBufferSource();
      source.buffer = buffer;
      source.loop = true;
      final gain = ctx.createGain();
      gain.gain.value = volume.clamp(0.0, 1.0);
      source.connect(gain);
      gain.connect(ctx.destination);
      source.start(0);
      _loopSource = source;
    } catch (error) {
      debugPrint('WebAudioSfx: loop $key failed: $error');
    }
  }

  void stopLoop() {
    final source = _loopSource;
    _loopSource = null;
    if (source == null) return;
    try {
      source.stop();
    } catch (_) {}
    try {
      source.disconnect();
    } catch (_) {}
  }

  void dispose() {
    stopLoop();
    _buffers.clear();
    try {
      unawaited(_ctx?.close().toDart);
    } catch (_) {}
    _ctx = null;
    _initFuture = null;
  }
}
