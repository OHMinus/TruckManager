import 'dart:convert';
import 'dart:typed_data';

import 'package:http/http.dart' as http;

class GDriveService {
  static const String _gasUploadUrl =
      String.fromEnvironment('GAS_DRIVE_UPLOAD_URL', defaultValue: '');
  static const String _oauthId =
      String.fromEnvironment('OAUTH_ID', defaultValue: '');
  static const String _oauthSecret =
      String.fromEnvironment('OAUTH_SECRET', defaultValue: '');
  static const String _refreshToken =
      String.fromEnvironment('G_REFRESH_TOKEN', defaultValue: '');
  static const String _uploadFolderId =
      String.fromEnvironment('GDRIVE_UPLOAD_FOLDER_ID', defaultValue: '');

  String? lastError;

  /// GAS Web App 経由で画像を Google Drive へアップロードする。
  ///
  /// CORS プリフライトを避けるため `text/plain` で Base64 エンコード済み JSON を送信する。
  /// 失敗時は [lastError] にエラー内容を設定する。
  ///
  /// - [gasUrl]: アップロード先の GAS Web App URL。
  /// - [fileName]: 保存するファイル名。
  /// - [bytes]: アップロードする画像のバイト列。
  /// - [mimeType]: 画像の MIME タイプ。
  /// - [folderId]: 保存先 Google Drive フォルダ ID（空文字の場合は GAS 側既定フォルダ）。
  ///
  /// 戻り値: アップロードされたファイルの閲覧 URL。失敗時は `null`。
  Future<String?> _uploadViaGas({
    required String gasUrl,
    required String fileName,
    required Uint8List bytes,
    required String mimeType,
    required String folderId,
  }) async {
    // GAS Web App は OPTIONS プリフライトに対応しないため text/plain で送信する（CORS simple request）
    final response = await http.post(
      Uri.parse(gasUrl),
      headers: {'Content-Type': 'text/plain; charset=utf-8'},
      body: jsonEncode({
        'fileName': fileName,
        'mimeType': mimeType,
        'dataBase64': base64Encode(bytes),
        if (folderId.isNotEmpty) 'folderId': folderId,
      }),
    );

    if (response.statusCode != 200) {
      lastError = 'GAS Drive アップロードエラー (${response.statusCode})';
      print('GAS Drive upload error: ${response.statusCode} - ${response.body}');
      return null;
    }

    final decoded = jsonDecode(response.body) as Map<String, dynamic>;
    if (decoded['error'] != null) {
      lastError = 'GAS Drive エラー: ${decoded['error']}';
      return null;
    }

    final url = (decoded['url'] ?? decoded['webViewLink'])?.toString();
    if (url == null || url.isEmpty) {
      lastError = 'GAS から Google Drive の URL が返されませんでした。';
      return null;
    }
    return url;
  }

  /// リフレッシュトークンを用いて Google OAuth2 のアクセストークンを取得する。
  ///
  /// 認証情報が未設定または取得失敗時は [lastError] を設定して `null` を返す。
  ///
  /// 戻り値: 取得したアクセストークン文字列。失敗時は `null`。
  Future<String?> _fetchAccessToken() async {
    if (_oauthId.isEmpty || _oauthSecret.isEmpty || _refreshToken.isEmpty) {
      lastError = 'Google Drive の認証情報（OAUTH_ID / OAUTH_SECRET / G_REFRESH_TOKEN）が未設定です。';
      return null;
    }

    final response = await http.post(
      Uri.parse('https://oauth2.googleapis.com/token'),
      headers: {'Content-Type': 'application/x-www-form-urlencoded'},
      body: {
        'client_id': _oauthId,
        'client_secret': _oauthSecret,
        'refresh_token': _refreshToken,
        'grant_type': 'refresh_token',
      },
    );

    if (response.statusCode != 200) {
      lastError = 'Google OAuth トークン取得エラー (${response.statusCode})';
      print('GDrive token error: ${response.statusCode} - ${response.body}');
      return null;
    }

    final body = jsonDecode(response.body) as Map<String, dynamic>;
    return body['access_token'] as String?;
  }

  /// 画像バイト列を Google Drive の共有フォルダへアップロードし、閲覧用 URL を返す。
  ///
  /// `GAS_DRIVE_UPLOAD_URL` が設定されている場合は GAS 経由、未設定の場合は
  /// Google Drive REST API v3 で直接アップロードし、リンク共有権限を付与する。
  /// 失敗時は [lastError] にエラー詳細を記録する。
  ///
  /// - [fileName]: Google Drive に保存するファイル名。
  /// - [bytes]: アップロードする画像のバイト列。
  /// - [mimeType]: 画像の MIME タイプ（既定値は `'image/png'`）。
  ///
  /// 戻り値: アップロードされたファイルの `webViewLink` または閲覧 URL。失敗時は `null`。
  Future<String?> uploadImage({
    required String fileName,
    required Uint8List bytes,
    String mimeType = 'image/png',
  }) async {
    lastError = null;
    try {
      final gasUrl = _gasUploadUrl.replaceAll('"', '').trim();
      final folderId = _uploadFolderId.replaceAll('"', '').trim();

      if (gasUrl.isNotEmpty) {
        return await _uploadViaGas(
          gasUrl: gasUrl,
          fileName: fileName,
          bytes: bytes,
          mimeType: mimeType,
          folderId: folderId,
        );
      }

      final accessToken = await _fetchAccessToken();
      if (accessToken == null || accessToken.isEmpty) {
        return null;
      }

      final metadata = <String, dynamic>{
        'name': fileName,
        if (folderId.isNotEmpty) 'parents': [folderId],
      };

      final boundary =
          '----truckmanager_drive_${DateTime.now().millisecondsSinceEpoch}';
      final part1 = utf8.encode(
        '--$boundary\r\n'
        'Content-Type: application/json; charset=UTF-8\r\n\r\n'
        '${jsonEncode(metadata)}\r\n'
        '--$boundary\r\n'
        'Content-Type: $mimeType\r\n\r\n',
      );
      final closing = utf8.encode('\r\n--$boundary--\r\n');

      final payload = BytesBuilder(copy: false)
        ..add(part1)
        ..add(bytes)
        ..add(closing);

      final uploadRes = await http.post(
        Uri.parse(
          'https://www.googleapis.com/upload/drive/v3/files?uploadType=multipart&supportsAllDrives=true&fields=id,webViewLink',
        ),
        headers: {
          'Authorization': 'Bearer $accessToken',
          'Content-Type': 'multipart/related; boundary=$boundary',
        },
        body: payload.toBytes(),
      );

      if (uploadRes.statusCode != 200 && uploadRes.statusCode != 201) {
        lastError = 'Google Drive アップロードエラー (${uploadRes.statusCode})';
        print(
            'GDrive upload error: ${uploadRes.statusCode} - ${uploadRes.body}');
        return null;
      }

      final uploaded = jsonDecode(uploadRes.body) as Map<String, dynamic>;
      final fileId = uploaded['id'] as String?;
      String? webViewLink = uploaded['webViewLink'] as String?;

      if (fileId == null || fileId.isEmpty) {
        lastError = 'Google Drive のファイルIDを取得できませんでした。';
        return null;
      }

      // サーバー側と同様にリンクを知っている全員が閲覧できるように設定
      final permRes = await http.post(
        Uri.parse(
          'https://www.googleapis.com/drive/v3/files/$fileId/permissions?supportsAllDrives=true',
        ),
        headers: {
          'Authorization': 'Bearer $accessToken',
          'Content-Type': 'application/json',
        },
        body: jsonEncode({
          'role': 'reader',
          'type': 'anyone',
        }),
      );

      if (permRes.statusCode != 200 && permRes.statusCode != 201) {
        print(
            'GDrive permission warning: ${permRes.statusCode} - ${permRes.body}');
      }

      if (webViewLink == null || webViewLink.isEmpty) {
        final metaRes = await http.get(
          Uri.parse(
            'https://www.googleapis.com/drive/v3/files/$fileId?supportsAllDrives=true&fields=webViewLink',
          ),
          headers: {'Authorization': 'Bearer $accessToken'},
        );
        if (metaRes.statusCode == 200) {
          final meta = jsonDecode(metaRes.body) as Map<String, dynamic>;
          webViewLink = meta['webViewLink'] as String?;
        }
      }

      return webViewLink ?? 'https://drive.google.com/file/d/$fileId/view';
    } catch (e) {
      lastError = 'Google Drive アップロード中にエラーが発生しました: $e';
      print('GDrive upload exception: $e');
      return null;
    }
  }
}
