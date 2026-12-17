import 'dart:js_interop';
import 'dart:js_interop_unsafe';

import 'package:flutter/foundation.dart';

import 'local_cache_storage.dart';

class _WebLocalCacheStorageBackend implements LocalCacheStorageBackend {
  /// ブラウザの `window.localStorage` オブジェクトを取得する。
  ///
  /// 戻り値: 利用可能な場合は `localStorage` の [JSObject]、取得できない場合は `null`。
  JSObject? get _storage {
    try {
      final raw = globalContext.getProperty('localStorage'.toJS);
      if (raw == null || raw.isUndefinedOrNull) return null;
      return raw as JSObject;
    } catch (_) {
      return null;
    }
  }

  /// ブラウザの `localStorage` が利用可能かどうかを返す。
  @override
  bool get isSupported => _storage != null;

  /// ブラウザの `localStorage` から指定キーの文字列を取得する。
  ///
  /// - [key]: 取得対象のストレージキー。
  ///
  /// 戻り値: 保存されている文字列。未存在・非対応・例外発生時は `null`。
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

  /// ブラウザの `localStorage` へ指定キーと文字列値を保存する。
  ///
  /// - [key]: 保存先のストレージキー。
  /// - [value]: 保存する文字列値。
  ///
  /// 戻り値: 保存に成功した場合は `true`、容量超過や例外発生時は `false`。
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

  /// ブラウザの `localStorage` から指定キーのエントリを削除する。
  ///
  /// - [key]: 削除対象のストレージキー。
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

/// Web プラットフォーム向けの `localStorage` バックエンドを生成する。
///
/// 戻り値: [_WebLocalCacheStorageBackend] インスタンス。
LocalCacheStorageBackend createPlatformBackend() =>
    _WebLocalCacheStorageBackend();
