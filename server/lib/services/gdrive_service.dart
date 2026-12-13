import 'dart:io' as io;
import 'package:googleapis/drive/v3.dart' as drive;
import 'package:googleapis/oauth2/v2.dart' as oauth2;
import 'package:googleapis_auth/auth_io.dart';
import 'package:truck_manager/services/asset_loader.dart';
import 'package:truck_manager/services/strage.dart';
import 'package:http/http.dart' as http;

class DrivePdfFile {
  final String id;
  final String name;
  final String webViewLink;
  final DateTime? createdTime;
  final DateTime? modifiedTime;
  final List<String> parents;
  final String? md5Checksum;
  final int? size;

  const DrivePdfFile({
    required this.id,
    required this.name,
    required this.webViewLink,
    this.createdTime,
    this.modifiedTime,
    this.parents = const [],
    this.md5Checksum,
    this.size,
  });
}

class GDriveService implements StorageService {
  final drive.DriveApi _api;
  final String? _uploadFolderId;

  // Private constructor
  GDriveService._(this._api, this._uploadFolderId);

  // Static factory method for asynchronous initialization
  static Future<GDriveService> create() async {
    final String clientIdStr = await AssetLoader.readAsset("OAUTH_ID");
    final String clientSecretStr = await AssetLoader.readAsset("OAUTH_SECRET");
    final String refreshTokenStr = await AssetLoader.readAsset("G_REFRESH_TOKEN");
    final uploadFolderId = await AssetLoader.readAsset("GDRIVE_UPLOAD_FOLDER_ID");

    final id = ClientId(clientIdStr, clientSecretStr);
    // Add userinfo.email scope to retrieve user email
    final scopes = [
      drive.DriveApi.driveFileScope,
      'https://www.googleapis.com/auth/userinfo.email',
    ];

    final credentials = AccessCredentials(
      AccessToken(
        'Bearer',
        '',
        DateTime.now().toUtc().subtract(const Duration(hours: 1)),
      ),
      refreshTokenStr,
      scopes,
    );

    final authClient = autoRefreshingClient(id, credentials, http.Client());
    final api = drive.DriveApi(authClient);

    // Retrieve and print logged-in user information for debugging
    try {
      final oauth2Api = oauth2.Oauth2Api(authClient);
      final userinfo = await oauth2Api.userinfo.get();
      print('Google Drive Service ログインユーザー: ${userinfo.email}');
    } catch (e) {
      print('ユーザー情報の取得に失敗しました (デバッグ用): $e');
    }

    return GDriveService._(api, uploadFolderId);
  }

  @override
  Future<void> initialize() async {}

  @override
  Future<String> uploadFile(
      {required String name, required io.File file}) async {
    print('GDriveService: アップロード処理を開始します。ファイル名: $name');
    final driveFile = drive.File()..name = name;
    if (_uploadFolderId != null && _uploadFolderId!.isNotEmpty) {
      driveFile.parents = [_uploadFolderId!];
      print('GDriveService: アップロードフォルダID: $_uploadFolderId に設定します。');
    } else {
      print('GDriveService: アップロードフォルダIDが設定されていないため、ルートにアップロードされます。');
    }

    final media = drive.Media(file.openRead(), await file.length());
    print('GDriveService: ファイルサイズ: ${await file.length()} bytes');

    try {
      final response = await _api.files.create(
        driveFile,
        uploadMedia: media,
      );
      print('GDriveService: ファイルがアップロードされました。ファイルID: ${response.id}');

      // Make the file publicly readable
      await _api.permissions.create(
        drive.Permission()
          ..role = 'reader'
          ..type = 'anyone',
        response.id!,
      );
      print('GDriveService: ファイルの公開設定が完了しました。');

      // Get the web link for the file
      final uploadedFile = await _api.files.get(response.id!, $fields: 'webViewLink') as drive.File;
      print('GDriveService: Web表示リンクを取得しました: ${uploadedFile.webViewLink}');
      return uploadedFile.webViewLink!;
    } catch (e, stackTrace) {
      print('GDriveService: ファイルアップロード中にエラーが発生しました: $e');
      print('GDriveService: スタックトレース: $stackTrace');
      rethrow; // AppServiceでエラーを捕捉できるように再スロー
    }
  }

  /// Google Drive 内の PDF ファイル一覧を取得する（ページネーション対応）
  Future<List<DrivePdfFile>> listPdfFiles({String? folderId}) =>
      _listFilesByMimeQuery(
        mimeQuery: "mimeType = 'application/pdf'",
        folderId: folderId,
      );

  /// Google Drive 内の画像ファイル（JPG/PNG）一覧を取得する（ページネーション対応）
  Future<List<DrivePdfFile>> listImageFiles({String? folderId}) =>
      _listFilesByMimeQuery(
        mimeQuery: "(mimeType = 'image/jpeg' or mimeType = 'image/png')",
        folderId: folderId,
      );

  Future<List<DrivePdfFile>> _listFilesByMimeQuery({
    required String mimeQuery,
    String? folderId,
  }) async {
    final targetFolderId = folderId?.trim();
    final queryParts = <String>[
      mimeQuery,
      'trashed = false',
      if (targetFolderId != null && targetFolderId.isNotEmpty)
        "'${targetFolderId.replaceAll("'", "\\'")}' in parents",
    ];
    final query = queryParts.join(' and ');

    final results = <DrivePdfFile>[];
    String? pageToken;

    do {
      final fileList = await _api.files.list(
        q: query,
        spaces: 'drive',
        pageSize: 100,
        pageToken: pageToken,
        supportsAllDrives: true,
        includeItemsFromAllDrives: true,
        $fields:
            'nextPageToken, files(id, name, webViewLink, createdTime, modifiedTime, parents, md5Checksum, size)',
      );

      for (final file in fileList.files ?? const <drive.File>[]) {
        final id = file.id;
        if (id == null || id.isEmpty) continue;
        results.add(
          DrivePdfFile(
            id: id,
            name: file.name ?? '',
            webViewLink: file.webViewLink ??
                'https://drive.google.com/file/d/$id/view',
            createdTime: file.createdTime,
            modifiedTime: file.modifiedTime,
            parents: file.parents ?? const [],
            md5Checksum: file.md5Checksum,
            size: file.size != null ? int.tryParse(file.size!) : null,
          ),
        );
      }

      pageToken = fileList.nextPageToken;
    } while (pageToken != null && pageToken.isNotEmpty);

    return results;
  }

  /// ファイルの公開読み取り権限と webViewLink を取得・確保する
  Future<String> ensurePublicWebViewLink(String fileId) async {
    try {
      await _api.permissions.create(
        drive.Permission()
          ..role = 'reader'
          ..type = 'anyone',
        fileId,
      );
    } catch (e) {
      // 既に権限が付与されている場合などは警告に留める
      print('GDriveService: 公開権限の設定をスキップ/警告 ($fileId): $e');
    }

    final file = await _api.files.get(fileId, $fields: 'webViewLink') as drive.File;
    return file.webViewLink ?? 'https://drive.google.com/file/d/$fileId/view';
  }

  /// Google Drive 上のファイルをローカルにダウンロードする
  Future<io.File> downloadFile({
    required String fileId,
    required io.File destination,
  }) async {
    final media = await _api.files.get(
      fileId,
      downloadOptions: drive.DownloadOptions.fullMedia,
    ) as drive.Media;

    final sink = destination.openWrite();
    try {
      await media.stream.pipe(sink);
    } finally {
      await sink.close();
    }
    return destination;
  }

  /// Google Drive 上のファイルをゴミ箱へ移動する
  Future<void> trashFile(String fileId) async {
    await _api.files.update(
      drive.File()..trashed = true,
      fileId,
      supportsAllDrives: true,
    );
  }
}
