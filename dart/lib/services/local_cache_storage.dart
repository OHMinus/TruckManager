import 'local_cache_storage_stub.dart'
    if (dart.library.js_interop) 'local_cache_storage_web.dart' as platform;

/// ローカルストレージ読み書きの抽象インターフェース（テスト差し替え可能）。
abstract class LocalCacheStorageBackend {
  /// このバックエンドがローカルストレージ操作に対応しているかどうかを返す。
  bool get isSupported;

  /// 指定されたキーに対応する保存済み文字列を取得する。
  ///
  /// - [key]: 取得対象のストレージキー。
  ///
  /// 戻り値: 保存されている文字列。存在しない場合は `null`。
  String? getItem(String key);

  /// 指定されたキーと文字列値をローカルストレージへ保存する。
  ///
  /// - [key]: 保存先のストレージキー。
  /// - [value]: 保存する文字列値。
  ///
  /// 戻り値: 保存に成功した場合は `true`、失敗した場合は `false`。
  bool setItem(String key, String value);

  /// 指定されたキーのエントリをローカルストレージから削除する。
  ///
  /// - [key]: 削除対象のストレージキー。
  void removeItem(String key);
}

class LocalCacheStorage {
  static LocalCacheStorageBackend _backend = platform.createPlatformBackend();

  /// 現在のバックエンドがローカルストレージに対応しているかどうかを返す。
  static bool get isSupported => _backend.isSupported;

  /// 指定されたキーに対応する保存済み文字列を安全に取得する。
  ///
  /// - [key]: 取得対象のストレージキー。
  ///
  /// 戻り値: 保存されている文字列。未保存または例外発生時は `null`。
  static String? getItem(String key) {
    try {
      return _backend.getItem(key);
    } catch (_) {
      return null;
    }
  }

  /// 指定されたキーと文字列値をローカルストレージへ安全に保存する。
  ///
  /// - [key]: 保存先のストレージキー。
  /// - [value]: 保存する文字列値。
  ///
  /// 戻り値: 保存成功時は `true`、容量超過・非対応・例外発生時は `false`。
  static bool setItem(String key, String value) {
    try {
      return _backend.setItem(key, value);
    } catch (_) {
      return false;
    }
  }

  /// 指定されたキーのエントリをローカルストレージから安全に削除する。
  ///
  /// - [key]: 削除対象のストレージキー。
  static void removeItem(String key) {
    try {
      _backend.removeItem(key);
    } catch (_) {
      // ignore
    }
  }

  /// テスト用にローカルストレージのバックエンド実装を差し替える。
  ///
  /// - [backend]: テストで使用する [LocalCacheStorageBackend] 実装。
  static void setBackendForTest(LocalCacheStorageBackend backend) {
    _backend = backend;
  }

  /// テスト用に差し替えたバックエンドをプラットフォーム既定の実装へ戻す。
  static void resetBackendForTest() {
    _backend = platform.createPlatformBackend();
  }
}
