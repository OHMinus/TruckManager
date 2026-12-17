import 'local_cache_storage.dart';

class _StubLocalCacheStorageBackend implements LocalCacheStorageBackend {
  @override
  bool get isSupported => false;

  @override
  String? getItem(String key) => null;

  @override
  bool setItem(String key, String value) => false;

  @override
  void removeItem(String key) {}
}

LocalCacheStorageBackend createPlatformBackend() =>
    _StubLocalCacheStorageBackend();
