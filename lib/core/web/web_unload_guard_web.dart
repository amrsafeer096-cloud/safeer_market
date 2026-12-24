import 'dart:js_interop';

import 'package:web/web.dart' as web;

/// Browser «Leave site? Changes you made may not be saved» prompt while any
/// owner has unsaved work (refresh / tab close / typing a new URL).
abstract final class WebUnloadGuard {
  static final _owners = <Object>{};
  static JSFunction? _listener;

  static void set(Object owner, bool active) {
    if (active) {
      _owners.add(owner);
    } else {
      _owners.remove(owner);
    }
    if (_owners.isNotEmpty && _listener == null) {
      final listener = ((web.Event event) {
        if (_owners.isEmpty) return;
        event.preventDefault();
        if (event.isA<web.BeforeUnloadEvent>()) {
          (event as web.BeforeUnloadEvent).returnValue = '';
        }
      }).toJS;
      _listener = listener;
      web.window.addEventListener('beforeunload', listener);
    } else if (_owners.isEmpty && _listener != null) {
      web.window.removeEventListener('beforeunload', _listener);
      _listener = null;
    }
  }
}
