import 'local_cache_storage.dart';

class _StubLocalCacheStorageBackend implements LocalCacheStorageBackend {
  /// 非 Web 環境のため常に `false` を返す。
  @override
  bool get isSupported => false;

  /// スタブ実装のため常に `null` を返す。
  ///
  /// - [key]: 取得対象のストレージキー（未使用）。
  ///
  /// 戻り値: 常に `null`。
  @override
  String? getItem(String key) => null;

  /// スタブ実装のため常に `false` を返す。
  ///
  /// - [key]: 保存先のストレージキー（未使用）。
  /// - [value]: 保存する文字列値（未使用）。
  ///
  /// 戻り値: 常に `false`。
  @override
  bool setItem(String key, String value) => false;

  /// スタブ実装のため何も行わない。
  ///
  /// - [key]: 削除対象のストレージキー（未使用）。
  @override
  void removeItem(String key) {}
}

/// 非 Web プラットフォーム向けのスタブバックエンドを生成する。
///
/// 戻り値: [_StubLocalCacheStorageBackend] インスタンス。
LocalCacheStorageBackend createPlatformBackend() =>
    _StubLocalCacheStorageBackend();
