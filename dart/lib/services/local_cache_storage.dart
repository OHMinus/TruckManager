import 'local_cache_storage_stub.dart'
    if (dart.library.js_interop) 'local_cache_storage_web.dart' as platform;

/// ローカルストレージ読み書きの抽象インターフェース（テスト差し替え可能）
abstract class LocalCacheStorageBackend {
  bool get isSupported;
  String? getItem(String key);
  bool setItem(String key, String value);
  void removeItem(String key);
}

class LocalCacheStorage {
  static LocalCacheStorageBackend _backend = platform.createPlatformBackend();

  static bool get isSupported => _backend.isSupported;

  static String? getItem(String key) {
    try {
      return _backend.getItem(key);
    } catch (_) {
      return null;
    }
  }

  /// 保存成功時 true、容量超過・非対応・例外時は false を返す
  static bool setItem(String key, String value) {
    try {
      return _backend.setItem(key, value);
    } catch (_) {
      return false;
    }
  }

  static void removeItem(String key) {
    try {
      _backend.removeItem(key);
    } catch (_) {
      // ignore
    }
  }

  static void setBackendForTest(LocalCacheStorageBackend backend) {
    _backend = backend;
  }

  static void resetBackendForTest() {
    _backend = platform.createPlatformBackend();
  }
}
