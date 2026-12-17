import 'dart:io' as io;

abstract class StorageService {
  /// ストレージサービスの認証情報と API クライアントを初期化する。
  Future<void> initialize();

  /// ローカルファイルをストレージへアップロードし、公開またはアクセス可能な URL を返す。
  ///
  /// - [name]: アップロード先でのファイル名・オブジェクト名。
  /// - [file]: アップロード対象のローカルファイル。
  /// 戻り値: アップロードされたファイルのアクセス用 URL。
  Future<String> uploadFile({
    required String name,
    required io.File file,
  });
}
