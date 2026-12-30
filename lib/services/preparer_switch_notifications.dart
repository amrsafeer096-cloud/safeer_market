import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Per-device switch for preparer order-switch / hold alerts.
/// Only the alerts are muted; order state and action logs are untouched.
class PreparerSwitchNotifications extends ChangeNotifier {
  PreparerSwitchNotifications();

  static final instance = PreparerSwitchNotifications();

  static const prefsKey = 'notify_preparer_order_switch';
  static const label = 'إشعارات تبديل وتعليق الأوردرات (المحضرين)';
  static const subtitle =
      'تنبيه صوتي ومرئي عند قيام المحضر بتعليق أو تبديل طلب';

  var _enabled = true;
  Future<void>? _loading;
  var _changed = false;

  bool get enabled => _enabled;

  Future<void> load() => _loading ??= _load();

  Future<void> _load() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final saved = prefs.getBool(prefsKey) ?? true;
      if (!_changed && saved != _enabled) {
        _enabled = saved;
        notifyListeners();
      }
    } catch (_) {}
  }

  Future<void> setEnabled(bool value) async {
    _changed = true;
    if (_enabled != value) {
      _enabled = value;
      notifyListeners();
    }
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setBool(prefsKey, value);
    } catch (_) {}
  }

  /// Runs the alert channels only while these alerts are on.
  bool dispatch({
    VoidCallback? sound,
    VoidCallback? voice,
    VoidCallback? banner,
  }) {
    if (!_enabled) return false;
    sound?.call();
    voice?.call();
    banner?.call();
    return true;
  }
}
