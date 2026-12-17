import 'dart:js_interop';
import 'dart:js_interop_unsafe';

import 'package:flutter/foundation.dart';

import 'local_cache_storage.dart';

class _WebLocalCacheStorageBackend implements LocalCacheStorageBackend {
  JSObject? get _storage {
    try {
      final raw = globalContext.getProperty('localStorage'.toJS);
      if (raw == null || raw.isUndefinedOrNull) return null;
      return raw as JSObject;
    } catch (_) {
      return null;
    }
  }

  @override
  bool get isSupported => _storage != null;

  @override
  String? getItem(String key) {
    final storage = _storage;
    if (storage == null) return null;
    try {
      final result = storage.callMethod('getItem'.toJS, key.toJS);
      if (result == null || result.isUndefinedOrNull) return null;
      return (result as JSString).toDart;
    } catch (e) {
      debugPrint('⚠️ [LocalCacheStorage] getItem($key) failed: $e');
      return null;
    }
  }

  @override
  bool setItem(String key, String value) {
    final storage = _storage;
    if (storage == null) return false;
    try {
      storage.callMethod('setItem'.toJS, key.toJS, value.toJS);
      return true;
    } catch (e) {
      debugPrint('⚠️ [LocalCacheStorage] setItem($key) failed (quota/etc): $e');
      return false;
    }
  }

  @override
  void removeItem(String key) {
    final storage = _storage;
    if (storage == null) return;
    try {
      storage.callMethod('removeItem'.toJS, key.toJS);
    } catch (e) {
      debugPrint('⚠️ [LocalCacheStorage] removeItem($key) failed: $e');
    }
  }
}

LocalCacheStorageBackend createPlatformBackend() =>
    _WebLocalCacheStorageBackend();
