// ignore_for_file: avoid_web_libraries_in_flutter, deprecated_member_use

import 'dart:async';
import 'dart:html' as html;
import 'dart:js_util' as js_util;
import 'dart:typed_data';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

/// Browser Web Audio API player: decode once, fire a fresh
/// [html.AudioBufferSourceNode] per play so rapid overlapping SFX never stall.
class WebAudioSfx {
  WebAudioSfx._();
  static final WebAudioSfx instance = WebAudioSfx._();

  html.AudioContext? _ctx;
  final _buffers = <String, html.AudioBuffer>{};
  html.AudioBufferSourceNode? _loopSource;
  var _unlocked = false;
  Future<void>? _initFuture;

  bool get isReady => _buffers.isNotEmpty && _ctx != null;

  Future<void> init(Map<String, String> assetPaths) =>
      _initFuture ??= _doInit(assetPaths);

  Future<void> _doInit(Map<String, String> assetPaths) async {
    try {
      _ctx ??= html.AudioContext();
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
        final buffer = await _decode(copy.buffer);
        if (buffer != null) {
          _buffers[entry.key] = buffer;
        }
      } catch (error) {
        debugPrint('WebAudioSfx: decode ${entry.key} failed: $error');
      }
    }
    _installUnlockListeners();
  }

  Future<html.AudioBuffer?> _decode(ByteBuffer buffer) async {
    final ctx = _ctx;
    if (ctx == null) return null;
    try {
      // Prefer the JS Promise form — reliable across dart:html versions.
      final promise = js_util.callMethod(ctx, 'decodeAudioData', [buffer]);
      return await js_util.promiseToFuture<html.AudioBuffer>(promise);
    } catch (error) {
      try {
        return await ctx.decodeAudioData(buffer);
      } catch (error2) {
        debugPrint('WebAudioSfx: decodeAudioData failed: $error / $error2');
        return null;
      }
    }
  }

  void _installUnlockListeners() {
    void onGesture(html.Event _) {
      unlock();
      if (_unlocked) {
        html.document.removeEventListener('pointerdown', onGesture, true);
        html.document.removeEventListener('touchstart', onGesture, true);
        html.document.removeEventListener('click', onGesture, true);
        html.document.removeEventListener('keydown', onGesture, true);
      }
    }

    html.document.addEventListener('pointerdown', onGesture, true);
    html.document.addEventListener('touchstart', onGesture, true);
    html.document.addEventListener('click', onGesture, true);
    html.document.addEventListener('keydown', onGesture, true);
  }

  void unlock() {
    final ctx = _ctx;
    if (ctx == null) return;
    try {
      if (ctx.state == 'suspended') {
        unawaited(ctx.resume());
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
        await ctx.resume();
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
      final gain = ctx.createGain()..gain.value = volume.clamp(0.0, 1.0);
      source.connectNode(gain);
      gain.connectNode(ctx.destination!);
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
      final gain = ctx.createGain()..gain.value = volume.clamp(0.0, 1.0);
      source.connectNode(gain);
      gain.connectNode(ctx.destination!);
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
      _ctx?.close();
    } catch (_) {}
    _ctx = null;
    _initFuture = null;
  }
}
